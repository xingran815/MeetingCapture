import CoreML
import Foundation
import WhisperKit

// Thin WhisperKit wrapper.
//
// First run for a given model: downloads CoreML weights from Hugging Face
// (argmaxinc/whisperkit-coreml) into WhisperKit's default cache, then
// compiles them. Subsequent runs load from cache.
//
// Output: combined text + per-segment timestamps. We keep structured
// segments around so the eventual LLM-summary step can slice by time.
@available(macOS 14.0, *)
final class Transcriber {

    let modelName: String
    /// The languages the user chose, or nil to detect. `.en` models ignore it.
    let pin: SpeechPin?
    let modelFolder: String?
    private var pipe: WhisperKit?
    private let phraseProgress = PhraseProgress()

    /// `modelFolder` loads an already-downloaded model and skips the download.
    init(model: String, pin: SpeechPin? = nil, modelFolder: String? = nil) {
        self.modelName = model
        self.pin = pin
        self.modelFolder = modelFolder
    }

    /// How far the current file's transcription is, 0…1, as WhisperKit reports it. Phrase by
    /// phrase it would start over each time, so then it's the phrases done.
    var fractionCompleted: Double { phraseProgress.value ?? pipe?.progress.fractionCompleted ?? 0 }

    var isMultilingual: Bool { !WhisperModelCatalog.isEnglishOnly(modelName) }

    private static let notLoaded = NSError(
        domain: "Transcriber", code: -1,
        userInfo: [NSLocalizedDescriptionKey: "Transcriber.load() was not called"])

    func load() async throws {
        if let code = pin?.unknown(to: modelName) { throw SpeechPin.UnknownLanguage(code: code, model: modelName) }
        let t0 = Date()
        print("🧠  Loading model \(modelName)… (first run may download ~ hundreds of MB)")
        let config = WhisperKitConfig(
            model: modelName,
            modelFolder: modelFolder,
            verbose: false,
            logLevel: .error,
            download: modelFolder == nil
        )
        pipe = try await WhisperKit(config)
        let dt = Date().timeIntervalSince(t0)
        print(String(format: "   ready in %.1fs", dt))
    }

    struct Word: Equatable {
        let start: Double
        let end: Double
        let text: String
    }

    struct Segment {
        let start: Double
        let end: Double
        let text: String
        /// Empty if the model gave no word timings.
        var words: [Word] = []
    }

    func transcribe(
        wavPath: String, in chosen: String? = nil
    ) async throws -> (text: String, segments: [Segment]) {
        guard let pipe else { throw Self.notLoaded }

        let t0 = Date()
        print("📝  Transcribing \(wavPath)…")

        if isMultilingual, let pin, pin.second != nil,
            let segments = try await transcribeByPhrase(wavPath: wavPath, languages: pin.codes, with: pipe)
        {
            print(String(format: "   done in %.1fs (%d segments)", Date().timeIntervalSince(t0), segments.count))
            return (segments.map(\.text).joined(separator: " "), segments)
        }

        // The pin wins, then the language the caller chose for this track (`detectLanguage`, run
        // before this). Detection inside the call is the last resort: with VAD chunking it
        // dropped the first chunk's content.
        let resolvedLanguage = pin?.main ?? chosen

        if isMultilingual {
            print("   language: \(resolvedLanguage ?? "auto-detect (in-line)")")
        }

        let options = decodingOptions(language: isMultilingual ? resolvedLanguage : nil)
        let results = try await pipe.transcribe(audioPath: wavPath, decodeOptions: options)
        let dt = Date().timeIntervalSince(t0)

        let text = results.map(\.text).joined(separator: " ")
        let segments = results.flatMap(\.segments).map { Self.segment($0) }

        print(String(format: "   done in %.1fs (%d segments)", dt, segments.count))

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            print("⚠  Transcription produced no text. Try --language <code> to pin, or check audio with `afinfo`.")
        }

        return (text, segments)
    }

    /// One decoding setup for every model, with WhisperKit's VAD chunking off.
    ///
    /// - VAD chunking silently lost speech after silence on `.en` models: a short
    ///   sentence after 6, 60 or 120 s of silence came back empty. Mixed recordings
    ///   rarely hit that, but a separated track is mostly silence. On Chinese with
    ///   the multilingual model, VAD returned zero segments.
    /// - The two log-probability thresholds are tuned on English and reject valid CJK,
    ///   Turkish, Arabic, Thai, Hindi and Vietnamese output, so they're off.
    /// - The compression ratio threshold is on again (D-110). It's the repeat guard: text that
    ///   packs better than 2.4 to 1 is a loop, and is decoded again a little warmer. It was off with
    ///   the others, and then one stuck phrase filled whole windows. On short spoken Chinese,
    ///   Japanese, Turkish, Korean, Thai and Hindi it changed nothing except where the
    ///   output had looped.
    ///
    /// Measured on 30 min of real English speech with `.en`: 3,179 words with VAD,
    /// 3,148 with VAD off and all three thresholds off. An earlier 22 s dropout at a 30 s window
    /// boundary was the reason for VAD. It isn't proven gone.
    ///
    /// `usePrefillPrompt: true` ensures the language token reaches the decoder.
    private func decodingOptions(language: String?) -> DecodingOptions {
        DecodingOptions(
            task: .transcribe,
            language: language,
            usePrefillPrompt: true,
            detectLanguage: isMultilingual && language == nil,
            wordTimestamps: true,
            compressionRatioThreshold: Self.repeatGuard,
            logProbThreshold: nil,
            firstTokenLogProbThreshold: nil,
            chunkingStrategy: ChunkingStrategy.none
        )
    }

    /// Whisper's own default.
    static let repeatGuard: Float = 2.4

    private static func segment(_ s: TranscriptionSegment, offset: Double = 0) -> Segment {
        Segment(
            start: Double(s.start) + offset, end: Double(s.end) + offset, text: s.text,
            words: (s.words ?? []).map {
                Word(start: Double($0.start) + offset, end: Double($0.end) + offset, text: $0.word)
            })
    }

    // MARK: Two languages

    /// Asks which of the two languages each phrase is in, then decodes neighbours in one language
    /// together (`LanguageRuns`), and in both languages only if it isn't clear which. Nil when no
    /// phrase stands out, and then the whole track is transcribed in the main language.
    private func transcribeByPhrase(
        wavPath: String, languages: [String], with pipe: WhisperKit
    ) async throws -> [Segment]? {
        let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavPath)
        let rate = WhisperKit.sampleRate
        let phrases = SpeechPhrases.find(in: samples, rate: rate)
        guard !phrases.isEmpty else { return nil }
        phraseProgress.set(0)
        defer { phraseProgress.stop() }

        var pieces: [LanguageRuns.Piece] = []
        for (index, phrase) in phrases.enumerated() {
            try Task.checkCancellation()
            let margin = try await languageMargin(Array(samples[phrase.range]), languages, with: pipe)
            let parts =
                margin.map { abs($0) < LanguageRuns.mixedUnder } == true
                ? LanguageRuns.parts(of: phrase, in: samples, rate: rate) : [phrase]
            if parts.count == 1 {
                pieces.append(LanguageRuns.Piece(phrase: phrase, margin: margin))
            } else {
                for part in parts {
                    try Task.checkCancellation()
                    let heard = Array(samples[part.range.lowerBound..<part.speechEnd])
                    pieces.append(
                        LanguageRuns.Piece(
                            phrase: part, margin: try await languageMargin(heard, languages, with: pipe)))
                }
            }
            phraseProgress.set(Double(index + 1) / Double(phrases.count) / 2)
        }

        let runs = LanguageRuns.runs(of: pieces, rate: rate)
        print("   languages: \(languages.joined(separator: " and ")), \(pieces.count) phrases, \(runs.count) runs")
        var segments: [Segment] = []
        for (index, run) in runs.enumerated() {
            try Task.checkCancellation()
            var candidates: [Candidate] = []
            let order = run.language == 1 ? languages.reversed() : languages
            for language in order {
                candidates.append(try await decode(run.phrase, of: samples, in: language, with: pipe))
                // The other language is tried only when it isn't clear which, or nothing came back.
                if run.isClear, candidates.contains(where: Self.hasWords) { break }
            }
            if let best = Self.best(of: candidates) { segments += best.segments }
            phraseProgress.set(0.5 + Double(index + 1) / Double(runs.count) / 2)
        }
        return segments
    }

    /// How much at the end isn't decoded as a window of its own. WhisperKit's default is 1 s, and a
    /// phrase can be shorter. What's after the speech would come back as an invented line, and so would
    /// the sliver Whisper leaves before its last timestamp when it answers in several segments.
    static func clipTime(for phrase: SpeechPhrases.Phrase, rate: Int) -> Float {
        guard rate > 0 else { return 0 }
        let leadOut = Double(phrase.range.upperBound - phrase.speechEnd) / Double(rate)
        let seconds = Double(phrase.range.count) / Double(rate)
        return Float(seconds > 2 ? leadOut + 0.5 : leadOut)
    }

    private func decode(
        _ phrase: SpeechPhrases.Phrase, of samples: [Float], in language: String, with pipe: WhisperKit
    ) async throws -> Candidate {
        let firstSpecial = pipe.tokenizer?.specialTokens.specialTokenBegin ?? 50257
        let offset = Double(phrase.range.lowerBound) / Double(WhisperKit.sampleRate)
        let end = Double(phrase.range.upperBound) / Double(WhisperKit.sampleRate)
        var options = decodingOptions(language: language)
        options.windowClipTime = Self.clipTime(for: phrase, rate: WhisperKit.sampleRate)
        let decoded = try await pipe.transcribe(
            audioArray: Array(samples[phrase.range]), decodeOptions: options
        ).flatMap(\.segments)
        return Candidate(
            segments: Self.clip(decoded.map { Self.segment($0, offset: offset) }, to: end),
            logprobs: decoded.flatMap { segment in
                zip(segment.tokens, segment.tokenLogProbs).compactMap { token, probability in
                    token < firstSpecial ? probability[token].map(Double.init) : nil
                }
            })
    }

    /// How much likelier the second language is than the first for this audio, as log odds: Whisper's
    /// own language step, read for these two only. Nil if it couldn't be asked.
    private func languageMargin(
        _ audio: [Float], _ languages: [String], with pipe: WhisperKit
    ) async throws -> Double? {
        guard let tokenizer = pipe.tokenizer, languages.count == 2 else { return nil }
        let ids = languages.compactMap { tokenizer.convertTokenToId("<|\($0)|>") }
        guard ids.count == 2 else { return nil }
        let window = pipe.featureExtractor.windowSamples ?? Constants.defaultWindowSamples
        do {
            let inputs = try pipe.textDecoder.prepareDecoderInputs(
                withPrompt: [tokenizer.specialTokens.startOfTranscriptToken])
            guard let padded = pipe.audioProcessor.padOrTrim(fromArray: audio, startAt: 0, toLength: window),
                let mel = try await pipe.featureExtractor.logMelSpectrogram(fromAudio: padded),
                let encoded = try await pipe.audioEncoder.encodeFeatures(mel)
            else { return nil }
            let sampler = LanguageSampler(ids: ids)
            _ = try await pipe.textDecoder.detectLanguage(
                from: encoded, using: inputs, sampler: sampler, options: DecodingOptions(), temperature: 0)
            return sampler.margin
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    /// One phrase as one language heard it.
    struct Candidate {
        let segments: [Segment]
        /// Of the words' tokens only. WhisperKit's `avgLogprob` counts the prompt and the end as
        /// certain, so it favours short answers and scores an empty one best of all (M10 deep review).
        let logprobs: [Double]
    }

    /// The candidate the model is surest of. One with words beats one with only a marker such as
    /// `[Speaking German]`, however sure, and an empty one never counts. The first wins a tie.
    static func best(of candidates: [Candidate]) -> Candidate? {
        func score(_ candidate: Candidate) -> Double {
            let mean = candidate.logprobs.reduce(0, +) / Double(candidate.logprobs.count)
            return mean.isFinite ? mean : -.infinity
        }
        let filled = candidates.filter { !Self.text($0).isEmpty }
        let spoken = filled.filter(hasWords)
        var best: Candidate?
        for candidate in spoken.isEmpty ? filled : spoken where best.map({ score(candidate) > score($0) }) ?? true {
            best = candidate
        }
        return best
    }

    private static func hasWords(_ candidate: Candidate) -> Bool {
        !isMarker(text(candidate))
    }

    private static func text(_ candidate: Candidate) -> String {
        candidate.segments.map { cleanSegmentText($0.text) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Only bracketed, starred or musical remarks, or no letter or digit at all.
    static func isMarker(_ text: String) -> Bool {
        let rest = text.replacingOccurrences(
            of: #"\[[^\]]*\]|\([^)]*\)|\*[^*]*\*|♪[^♪]*♪?|（[^）]*）|【[^】]*】|［[^］]*］"#, with: "",
            options: .regularExpression)
        return !rest.contains { $0.isLetter || $0.isNumber }
    }

    /// Whisper hears a phrase padded to 30 s, and sometimes writes something in the padding.
    /// What starts after `end` was never spoken there.
    static func clip(_ segments: [Segment], to end: Double) -> [Segment] {
        segments.filter { $0.start < end }.map { segment in
            Segment(
                start: segment.start, end: min(segment.end, end), text: segment.text,
                words: segment.words.map {
                    Word(start: min($0.start, end), end: min($0.end, end), text: $0.text)
                })
        }
    }

    /// What language a file is in, and how sure that is. Nil for an English-only model, or if
    /// detection failed, and then the decoder detects in-line.
    ///
    /// Finding from the deep review: WhisperKit listens to the first 30 s only, and
    /// on a mic track that's often just room noise, which came back as Welsh and took
    /// the English speech after it with it. So this listens where the track is loudest,
    /// in up to three places, because one window can be mostly another language.
    func detectLanguage(wavPath: String) async -> LanguageGuess? {
        guard isMultilingual, let pipe else { return nil }
        do {
            let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavPath)
            var guesses: [LanguageGuess] = []
            for window in Self.loudestWindows(
                in: samples, length: Self.detectionWindow, step: WhisperKit.sampleRate, count: 3)
            {
                let heard = try await pipe.detectLangauge(audioArray: Array(samples[window]))
                // WhisperKit calls it a probability, but it's the log of one.
                guard let log = heard.langProbs[heard.language] else { continue }
                guesses.append(LanguageGuess(code: heard.language, probability: min(1, Double(exp(log)))))
            }
            let guess = SpeechLanguage.combine(guesses)
            if let guess {
                print(String(format: "🌐  Detected language: %@ (%.0f%%)", guess.code, guess.probability * 100))
            }
            return guess
        } catch {
            return nil
        }
    }

    /// What Whisper hears at once: 30 s at its 16 kHz.
    private static let detectionWindow = 30 * WhisperKit.sampleRate

    /// The window with the most energy, moving `step` samples at a time. The first
    /// wins a tie, so all-silent audio gives the start.
    static func loudestWindow(in samples: [Float], length: Int, step: Int) -> Range<Int> {
        guard samples.count > length, step > 0 else { return 0..<min(length, samples.count) }
        var running: Float = 0
        for sample in samples[0..<length] { running += sample * sample }
        var best = running
        var bestStart = 0
        var start = 0
        while start + step + length <= samples.count {
            for sample in samples[start..<(start + step)] { running -= sample * sample }
            for sample in samples[(start + length)..<(start + length + step)] { running += sample * sample }
            start += step
            if running > best {
                best = running
                bestStart = start
            }
        }
        return bestStart..<(bestStart + length)
    }

    /// Up to `count` windows, loudest first, that don't overlap. A window under a tenth of the
    /// loudest one's energy is left out: it's mostly silence, and silence has no language.
    static func loudestWindows(in samples: [Float], length: Int, step: Int, count: Int) -> [Range<Int>] {
        let first = loudestWindow(in: samples, length: length, step: step)
        guard !first.isEmpty else { return [] }
        func energy(_ range: Range<Int>) -> Float { sumOfSquares(samples[range]) }
        let floor = energy(first) / 10
        var chosen = [first]
        var rest = samples
        while chosen.count < count {
            // Only the newest window: the earlier ones are already zero.
            if let range = chosen.last { rest.replaceSubrange(range, with: repeatElement(0, count: range.count)) }
            let next = loudestWindow(in: rest, length: length, step: step)
            guard next.count == length, !chosen.contains(where: { $0.overlaps(next) }), energy(next) > floor else {
                break
            }
            chosen.append(next)
        }
        return chosen
    }

    /// Strip Whisper special tokens (`<|startoftranscript|>`, `<|12.34|>`, …) from segment text.
    static func cleanSegmentText(_ s: String) -> String {
        let stripped = s.replacingOccurrences(
            of: #"<\|[^|]*\|>"#,
            with: "",
            options: .regularExpression
        )
        return stripped.trimmingCharacters(in: .whitespaces)
    }
}

/// The energy of a stretch of samples, as the phrase and window finders compare it.
func sumOfSquares(_ samples: ArraySlice<Float>) -> Float { samples.reduce(Float(0)) { $0 + $1 * $1 } }

/// Phrases done, read from the thread that shows progress. Nil when not going by phrase.
private final class PhraseProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var fraction: Double?

    var value: Double? { lock.withLock { fraction } }
    func set(_ value: Double) { lock.withLock { fraction = value } }
    func stop() { lock.withLock { fraction = nil } }
}

/// Reads two languages' scores from Whisper's language step. WhisperKit's own sampler keeps only
/// the winner of all hundred.
private final class LanguageSampler: TokenSampling {
    private let ids: [Int]
    private(set) var margin: Double?

    init(ids: [Int]) { self.ids = ids }

    func update(tokens: [Int], logits: MLMultiArray, logProbs: [Float]) -> SamplingResult {
        let scores = ids.map { logits[[0, 0, NSNumber(value: $0)]].doubleValue }
        margin = scores[1] - scores[0]
        return SamplingResult(
            tokens: tokens + [scores[1] > scores[0] ? ids[1] : ids[0]], logProbs: logProbs + [0], completed: true)
    }

    func finalize(tokens: [Int], logProbs: [Float]) -> SamplingResult {
        SamplingResult(tokens: tokens, logProbs: logProbs, completed: true)
    }
}
