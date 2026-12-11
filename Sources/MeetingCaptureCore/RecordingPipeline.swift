import Foundation
import SpeakerKit
import WhisperKit

// The one path from recorded files to a labelled transcript and small audio:
// transcribe and detect speakers from the WAV, encode M4A, verify it, delete the WAV.
// The WAV is the source because that guarantees no quality loss.

protocol SpeechTranscribing: AnyObject {
    /// Such as `openai_whisper-small`, for the record.
    var modelID: String? { get }
    /// The languages the user chose, which every track then uses.
    var pinnedLanguages: [String] { get }
    func detectLanguage(path: String) async -> LanguageGuess?
    /// `language` is the one chosen for this track; nil leaves it to the transcriber.
    func transcribeSegments(path: String, language: String?) async throws -> [Transcriber.Segment]
    func transcribeSegments(path: String) async throws -> [Transcriber.Segment]
}

extension SpeechTranscribing {
    var modelID: String? { nil }
    var pinnedLanguages: [String] { [] }
    func detectLanguage(path: String) async -> LanguageGuess? { nil }
    func transcribeSegments(path: String, language: String?) async throws -> [Transcriber.Segment] {
        try await transcribeSegments(path: path)
    }
}

protocol SpeakerDetecting: AnyObject {
    func detectTurns(path: String) async throws -> [SpeakerTurn]
}

@available(macOS 14.0, *)
extension Transcriber: SpeechTranscribing {
    var modelID: String? { modelName }
    var pinnedLanguages: [String] { isMultilingual ? pin?.codes ?? [] : ["en"] }
    func detectLanguage(path: String) async -> LanguageGuess? { await detectLanguage(wavPath: path) }
    func transcribeSegments(path: String, language: String?) async throws -> [Segment] {
        try await transcribe(wavPath: path, in: language).segments
    }
    func transcribeSegments(path: String) async throws -> [Segment] {
        try await transcribe(wavPath: path).segments
    }
}

/// SpeakerKit's model downloads on first use, like Whisper's.
@available(macOS 14.0, *)
final class SpeakerKitDetector: SpeakerDetecting {
    private var kit: SpeakerKit?
    /// SpeakerKit's default of 0.6 split one synthetic voice into 3 speakers. On mixes of
    /// known voices, 0.7 and below still split it, 0.8 and 0.9 got every mix right, and 1.0
    /// merged two real voices, so this errs away from merging. Only tested on synthetic
    /// voices (`scripts/echo-lab/diar_mix.py`), so unsure for real people.
    static let defaultClusterThreshold: Float = 0.8
    var clusterThreshold = SpeakerKitDetector.defaultClusterThreshold

    func detectTurns(path: String) async throws -> [SpeakerTurn] {
        if kit == nil {
            print("🗣  Loading speaker detection… (first run downloads about 11 MB)")
            kit = try await SpeakerKit(PyannoteConfig(verbose: false))
        }
        let audio = try AudioProcessor.loadAudioAsFloatArray(fromPath: path)
        let options = PyannoteDiarizationOptions(clusterDistanceThreshold: clusterThreshold)
        let result = try await kit!.diarize(audioArray: audio, options: options)
        return result.segments.compactMap { segment in
            guard let id = segment.speaker.speakerId else { return nil }
            return SpeakerTurn(start: Double(segment.startTime), end: Double(segment.endTime), speaker: id)
        }
    }
}

/// The steps after a call, in order. `writingReport` belongs to the summary, after these.
public enum ProcessingStage: String, CaseIterable, Sendable {
    case removingEcho, transcribing, labellingSpeakers, savingAudio, writingReport

    public var title: String {
        switch self {
        case .removingEcho: return "Removing echo from your mic"
        case .transcribing: return "Transcribing"
        case .labellingSpeakers: return "Labelling speakers"
        case .savingAudio: return "Saving audio as M4A"
        case .writingReport: return "Writing the report"
        }
    }
}

struct RecordingPipeline {

    struct Transcript {
        let segments: [LabelledSegment]
        /// Things the user should know, such as speaker detection failing.
        var notes: [String]
        /// A track sounded like only noise, so its lines may be invented and only the
        /// audio can settle it. Finding from the deep-review re-check, D-54 and D-56.
        var hasDoubtfulTrack = false
        /// Each part as recorded but with the mic's echo gone (cleaned mic + system), if asked for.
        var cleanedAudio: [URL] = []
        /// Start times of mic lines left out as leftover echo, across the whole recording.
        var leftOutLines: [String] = []
        /// Each cleaned part's mic before and after echo removal, if the debug copies were asked for.
        var echoDebugAudio: [URL] = []
        /// The model and languages it came from, for the sidecar.
        var transcribedWith: RecordingSidecar.TranscribedWith?
        var formatted: String { SpeakerLabels.format(segments) }
    }

    let transcriber: SpeechTranscribing
    let detector: SpeakerDetecting?
    /// Off for `--no-aec` and the AEC setting.
    var removeEcho = true
    /// Keeps each part's mic before and after echo removal (`<part>_mic_before.wav`,
    /// `<part>_mic_after.wav`) so the two can be compared by ear. Only with `keepingCleanedAudio`,
    /// so only a new recording's files are written, and only where echo was removed (M8).
    var keepEchoDebugAudio = false
    /// Told as each stage starts, with the part number (1-based) and the part count.
    /// The app shows it; the terminal leaves it nil.
    var onStage: ((ProcessingStage, Int, Int) -> Void)? = nil
    /// Where this run's details go, for looking into a bad transcript later. Nil logs nothing.
    var log: RunLog? = nil

    /// Transcribes every part of a recording. A part with a silent track skips it,
    /// which is how a recording with the mic off ends up with no `You` label.
    ///
    /// Each part's times are offset by the real length of the parts before it.
    ///
    /// Speakers are detected separately in each part, so whoever talks first in part
    /// 2 would also be `Speaker 1`, with no link to part 1. Finding from the deep
    /// review: showing that as one speaker states a guess as fact, and a rename would
    /// then merge different people. So later parts carry their own labels, such as
    /// `Speaker 1 (part 2)`, and renaming two to one name is how they're joined.
    ///
    /// The mic goes through `EchoRemover` first, working on copies, so the raw part is
    /// never changed. If that fails, the raw mic is transcribed instead and a note says so.
    func transcribe(parts: [URL], keepingCleanedAudio: Bool = false) async throws -> Transcript {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        var all: [LabelledSegment] = []
        var notes: [String] = []
        var offset = 0.0
        var detectedSpeakers = false
        var hasDoubtfulTrack = false
        var cleanedAudio: [URL] = []
        var leftOutLines: [String] = []
        var pendingClean: [(mic: URL, system: URL, to: URL)] = []
        var pendingDebug: [(from: URL, to: URL)] = []
        var echoDebugAudio: [URL] = []
        // Languages heard for sure in earlier parts, for a part that can't tell.
        var known = SpeechLanguage.Earlier()
        var languagesUsed: [String] = []
        for (index, part) in parts.enumerated() {
            // A crashed WAV reads as empty until its header is repaired. Nothing else
            // about the file changes, and a healthy one isn't touched.
            _ = try? WAVRepair.repairHeader(at: part)
            let tracks = try AudioTracks.split(part, into: work)
            if tracks.mic == nil, tracks.system == nil {
                notes.append(
                    "\(part.lastPathComponent): no sound on either track. If that's unexpected, "
                        + "check the Screen Recording and Microphone permissions.")
            }
            var mic: [LabelledSegment] = []
            var system: [LabelledSegment] = []
            for track in tracks.soundsLikeNoise {
                hasDoubtfulTrack = true
                notes.append(
                    "\(part.lastPathComponent): the \(track) track sounded like only quiet, steady noise, so any "
                        + "lines from it may be invented. This recording's audio won't be deleted automatically, "
                        + "so you can check them against it.")
            }
            // The mic as it'll be transcribed, and what echo removal knows about it.
            var micSource = tracks.mic
            var evidence: EchoEvidence?
            var echo = "off"
            let echoStart = Date()
            if let url = tracks.mic {
                if removeEcho, let system = tracks.system {
                    onStage?(.removingEcho, index + 1, parts.count)
                    do {
                        let cleaned = work.appendingPathComponent(UUID().uuidString + ".wav")
                        if let result = try EchoRemover.clean(mic: url, system: system, to: cleaned) {
                            micSource = result.cleaned
                            echo = "removed"
                            evidence = result.evidence
                            if result.lagMoved {
                                notes.append(
                                    "\(part.lastPathComponent): the delay between the tracks moved during this part, "
                                        + "so some of the other side's voice may remain under You.")
                            }
                        } else {
                            echo = "none_found"
                            // A noise track has its own note, and wouldn't show an echo anyway.
                            if tracks.soundsLikeNoise.isEmpty {
                                notes.append(
                                    "\(part.lastPathComponent): no echo could be measured between the tracks, "
                                        + "so the mic was used as recorded, and its lines may include the other side.")
                            }
                        }
                    } catch {
                        echo = "failed"
                        log?.write("echo.failed", RunLog.fields(for: error))
                        notes.append(
                            "\(part.lastPathComponent): echo removal failed, so the raw mic was transcribed, "
                                + "and its lines may include the other side: \(error.localizedDescription)")
                    }
                }
            }
            log?.write(
                "part",
                [
                    "recording": RunLog.recording(
                        part.deletingLastPathComponent().appendingPathComponent(
                            RecordingFiles.baseName(of: part.deletingPathExtension().lastPathComponent))),
                    "model": .token(transcriber.modelID ?? "none"),
                    "part": .int(index + 1), "parts": .int(parts.count), "echo": .token(echo),
                    "echo_seconds": .seconds(Date().timeIntervalSince(echoStart)),
                    "audio_seconds": .seconds(RecordingFiles.duration(ofAudioAt: part.path) ?? -1),
                    // A listed extension only: any other is part of a name the user typed.
                    "source": .token(
                        RecordingFiles.audioExtensions.contains(part.pathExtension.lowercased())
                            ? part.pathExtension.lowercased() : "other"),
                    "noise_tracks": .int(tracks.soundsLikeNoise.count),
                ])

            // Both tracks are heard before either is transcribed, so a sure one can help the other.
            if micSource != nil || tracks.system != nil { onStage?(.transcribing, index + 1, parts.count) }
            let languages = await chooseLanguages(
                mic: micSource, system: tracks.system, noise: tracks.soundsLikeNoise, known: &known)
            notes += languages.notes.map { "\(part.lastPathComponent): \($0)" }
            for (url, code) in [(micSource, languages.mic.code), (tracks.system, languages.system.code)] {
                let pinned = transcriber.pinnedLanguages
                for code in pinned.isEmpty ? [code].compactMap({ $0 }) : pinned
                where url != nil && !languagesUsed.contains(code) { languagesUsed.append(code) }
            }
            if let url = tracks.mic, let source = micSource {
                mic = SpeakerLabels.labelMic(
                    try await transcribe(source, track: "mic", in: languages.mic, part: index + 1, notes: &notes))
                if let evidence {
                    let dropped = mic.filter { evidence.looksLikeEcho(start: $0.start, end: $0.end) }
                    let kept = mic.filter { !evidence.looksLikeEcho(start: $0.start, end: $0.end) }
                    leftOutLines += dropped.map { Self.clock($0.start + offset) }
                    if !dropped.isEmpty {
                        // Times only: a note can reach a log, and a line's words must not.
                        let times = dropped.map { Self.clock($0.start) }
                        notes.append(
                            "\(part.lastPathComponent): left out \(dropped.count) mic line(s) at "
                                + "\(times.joined(separator: ", ")) that were only "
                                + "leftover echo, judged by timing and level, not by their words.")
                    }
                    mic = kept
                }
                if keepingCleanedAudio, source != url, let system = tracks.system {
                    pendingClean.append((source, system, Self.cleanedURL(for: part)))
                    if keepEchoDebugAudio {
                        let urls = Self.echoDebugURLs(for: part)
                        pendingDebug += [(url, urls.before), (source, urls.after)]
                    }
                }
            }
            if let url = tracks.system {
                onStage?(.transcribing, index + 1, parts.count)
                let segments = try await transcribe(
                    url, track: "system", in: languages.system, part: index + 1, notes: &notes)
                var turns: [SpeakerTurn] = []
                if let detector {
                    onStage?(.labellingSpeakers, index + 1, parts.count)
                    do {
                        turns = try await detector.detectTurns(path: url.path)
                    } catch {
                        log?.write("speakers.failed", RunLog.fields(for: error))
                        notes.append(
                            "Speaker detection failed, so the other side is labelled Others: \(error.localizedDescription)"
                        )
                    }
                }
                log?.write(
                    "speakers",
                    [
                        "part": .int(index + 1), "turns": .int(turns.count),
                        "speakers": .int(Set(turns.map(\.speaker)).count),
                    ])
                system = SpeakerLabels.label(segments, turns: turns)
                detectedSpeakers = detectedSpeakers || !turns.isEmpty
                if index > 0 {
                    system = system.map { SpeakerLabels.markPart($0, number: index + 1) }
                }
            }
            let merged = SpeakerLabels.merge(mic: mic, system: system)
            all += merged.map {
                LabelledSegment(start: $0.start + offset, end: $0.end + offset, speaker: $0.speaker, text: $0.text)
            }
            offset += RecordingFiles.duration(ofAudioAt: part.path) ?? merged.map(\.end).max() ?? 0
        }
        // The file to listen to: the recording's two channels, with the mic's echo gone,
        // the way the call sounded minus the echo. The user asked for it (M3.2). Only now: if a later
        // part throws, a file written earlier would be listed nowhere, and retention would
        // never remove it. From the M3.2 deep review.
        for clean in pendingClean {
            // Never over a file that may be something else of the user's.
            guard !FileManager.default.fileExists(atPath: clean.to.path),
                !FileManager.default.fileExists(
                    atPath: clean.to.deletingPathExtension().appendingPathExtension("m4a").path)
            else { continue }
            // Written in the temporary folder and moved in whole: a mix that fails partway, on a
            // full disk say, then leaves nothing half-written that retention could never remove.
            // From the M3.2 post-listen review.
            let scratch = work.appendingPathComponent(UUID().uuidString + ".wav")
            do {
                try EchoRemover.mix(mic: clean.mic, system: clean.system, to: scratch)
                try FileManager.default.moveItem(at: scratch, to: clean.to)
                cleanedAudio.append(clean.to)
            } catch {
                // Only a file this run made: the name was free a moment ago.
                try? FileManager.default.removeItem(at: clean.to)
            }
        }
        // The debug pair, after every part went through, for the same reason as above. Copies
        // of this run's own temporary files, so the raw part is never touched, moved in whole
        // and never over a file that's already there. A name already taken may be an earlier
        // run's copy that never got listed (a crash before the sidecar was saved); it isn't
        // claimed, because it could be anyone's, so the note says it's left as it is.
        for debug in pendingDebug {
            guard !FileManager.default.fileExists(atPath: debug.to.path) else {
                notes.append(
                    "\(debug.to.lastPathComponent) was already there, so it was left as it is; "
                        + "it isn't removed with this recording.")
                continue
            }
            let scratch = work.appendingPathComponent(UUID().uuidString + ".wav")
            do {
                try FileManager.default.copyItem(at: debug.from, to: scratch)
                try FileManager.default.moveItem(at: scratch, to: debug.to)
                echoDebugAudio.append(debug.to)
            } catch {
                // Only this run's scratch copy: a move that fails never wrote the target.
                try? FileManager.default.removeItem(at: scratch)
                notes.append("Couldn't keep \(debug.to.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if parts.count > 1 && detectedSpeakers {
            notes.append(
                "This recording has \(parts.count) parts, and speakers are detected separately in each. "
                    + "Speaker 1 (part 2) may be the same person as Speaker 1. Give them one name to join them.")
        }
        return Transcript(
            segments: all, notes: notes, hasDoubtfulTrack: hasDoubtfulTrack, cleanedAudio: cleanedAudio,
            leftOutLines: leftOutLines, echoDebugAudio: echoDebugAudio,
            transcribedWith: transcriber.modelID.map {
                RecordingSidecar.TranscribedWith(model: $0, languages: languagesUsed, at: Date())
            })
    }

    /// The language for each track of one part (M10). A pin skips detection.
    private func chooseLanguages(
        mic: URL?, system: URL?, noise: [String], known: inout SpeechLanguage.Earlier
    ) async -> (mic: SpeechLanguage.Choice, system: SpeechLanguage.Choice, notes: [String]) {
        if let pinned = transcriber.pinnedLanguages.first {
            let choice = SpeechLanguage.Choice(code: pinned, source: .pinned)
            return (choice, choice, [])
        }
        var heardMic: LanguageGuess?
        var heardSystem: LanguageGuess?
        if let mic { heardMic = await transcriber.detectLanguage(path: mic.path) }
        if let system { heardSystem = await transcriber.detectLanguage(path: system.path) }
        // What noise was heard as says nothing about the call, so it isn't lent to anyone.
        let micIsNoise = noise.contains(AudioTracks.micName)
        let systemIsNoise = noise.contains(AudioTracks.systemName)
        let usableMic = micIsNoise ? nil : heardMic
        let usableSystem = systemIsNoise ? nil : heardSystem
        var choice = SpeechLanguage.choose(mic: usableMic, system: usableSystem, earlier: known)
        known.add(mic: usableMic, system: usableSystem)
        if choice.mic.source == .none, let heardMic { choice.mic = .init(code: heardMic.code, source: .unsure) }
        if choice.system.source == .none, let heardSystem {
            choice.system = .init(code: heardSystem.code, source: .unsure)
        }
        var notes: [String] = []
        for (track, name, url, heard, chosen, isNoise) in [
            ("mic", "your mic", mic, heardMic, choice.mic, micIsNoise),
            ("system", "the other side", system, heardSystem, choice.system, systemIsNoise),
        ] where url != nil {
            log?.write(
                "language",
                [
                    "track": .token(track), "heard": .token(heard?.code ?? "none"),
                    "sure": .share(heard?.probability ?? 0), "used": .token(chosen.code ?? "auto"),
                    "why": .token(chosen.source.rawValue),
                ])
            // Nothing to say when a track borrowed the language it guessed anyway.
            guard let used = chosen.code, chosen.source == .borrowed || chosen.source == .unsure,
                chosen.source == .unsure || heard?.code != used
            else { continue }
            let percent = Int(((heard?.probability ?? 0) * 100).rounded())
            let guess = heard.map { "best guess \($0.code), \(percent)% sure" } ?? "no guess"
            let reason =
                chosen.source == .borrowed ? "\(used), as elsewhere in this recording" : "\(used), the likeliest"
            let why = isNoise ? "can't be told, because it sounds like noise" : "wasn't clear (\(guess))"
            notes.append(
                "the language of \(name) \(why), so it was transcribed as \(reason). "
                    + "If that's wrong, transcribe again in the right language.")
        }
        return (choice.mic, choice.system, notes)
    }

    private func transcribe(
        _ url: URL, track: String, in language: SpeechLanguage.Choice, part: Int, notes: inout [String]
    ) async throws -> [Transcriber.Segment] {
        let start = Date()
        let segments: [Transcriber.Segment]
        do {
            segments = try await transcriber.transcribeSegments(path: url.path, language: language.code)
        } catch {
            log?.write("track.failed", RunLog.fields(for: error).merging(["track": .token(track)]) { a, _ in a })
            throw error
        }
        let repeats = Self.repeatedLines(segments)
        log?.write(
            "track",
            [
                "part": .int(part), "track": .token(track),
                "language": .token(
                    transcriber.pinnedLanguages.isEmpty
                        ? language.code ?? "auto" : transcriber.pinnedLanguages.joined(separator: "-")),
                "why": .token(language.source.rawValue), "lines": .int(segments.count),
                "repeated": .int(repeats), "took_seconds": .seconds(Date().timeIntervalSince(start)),
            ])
        if repeats >= Self.repeatsWorthSaying {
            let name = track == "mic" ? "your mic's" : "the other side's"
            notes.append(
                "Part \(part): \(repeats) of \(name) lines repeat an earlier line word for word, which is often the "
                    + "speech model looping rather than someone saying it again. Check them against the audio.")
        }
        return segments
    }

    /// Fewer than this can be real: a teacher or a chorus repeats itself.
    static let repeatsWorthSaying = 4

    /// Lines of four words or more that are the same as an earlier one of this track.
    static func repeatedLines(_ segments: [Transcriber.Segment]) -> Int {
        var seen: Set<String> = []
        var repeats = 0
        for segment in segments {
            let words = Transcriber.cleanSegmentText(segment.text).lowercased().split { !$0.isLetter && !$0.isNumber }
            // Without spaces a line is one word, and six Chinese characters are already a sentence.
            let joined = words.joined()
            guard words.count >= 4 || joined.count >= 12 || joined.count >= 6 && hasNoSpaces(joined) else { continue }
            if !seen.insert(words.joined(separator: " ")).inserted { repeats += 1 }
        }
        return repeats
    }

    /// Chinese, Japanese, Thai, Lao, Burmese or Khmer, which don't put spaces between words.
    private static func hasNoSpaces(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x9FFF: return true
            default: return false
            }
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole < 3600
            ? String(format: "%d:%02d", whole / 60, whole % 60)
            : String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    /// Where the listening copy goes: the recording with the mic's echo removed.
    /// `meeting.wav` gives `meeting_clean.wav`, and `meeting_part2.wav` gives
    /// `meeting_part2_clean.wav`. Neither reads as a part of the recording.
    static func cleanedURL(for part: URL) -> URL {
        part.deletingLastPathComponent()
            .appendingPathComponent(part.deletingPathExtension().lastPathComponent + "_clean")
            .appendingPathExtension("wav")
    }

    /// The echo debug pair for a part: `meeting.wav` gives `meeting_mic_before.wav` and
    /// `meeting_mic_after.wav`. Mono, at the recording's rate, never compressed.
    static func echoDebugURLs(for part: URL) -> (before: URL, after: URL) {
        let dir = part.deletingLastPathComponent()
        let stem = part.deletingPathExtension().lastPathComponent
        return (
            dir.appendingPathComponent(stem + "_mic_before").appendingPathExtension("wav"),
            dir.appendingPathComponent(stem + "_mic_after").appendingPathExtension("wav")
        )
    }

    /// Encodes each WAV to M4A, keeping any WAV whose M4A can't be proven good.
    /// Returns one line for each WAV that was kept, and the audio files that remain.
    static func archive(parts: [URL], encoder: AudioEncoding = AACEncoder()) -> (kept: [String], files: [URL]) {
        var kept: [String] = []
        var files: [URL] = []
        for part in parts {
            guard part.pathExtension.lowercased() == "wav" else {
                files.append(part)
                continue
            }
            switch AudioArchive.archive(wav: part, encoder: encoder) {
            case .archived(let m4a):
                files.append(m4a)
            case .keptWAV(let reason):
                kept.append("Kept \(part.lastPathComponent): \(reason).")
                files.append(part)
            }
        }
        return (kept, files)
    }

    /// Writes a re-run's transcript to `<base>.txt`, keeping the one it replaces, and updates what
    /// the sidecar says about it. Returns the kept copy, if there was one to keep.
    ///
    /// A run that found no words doesn't replace one that did: it throws, and nothing changes.
    ///
    /// Nothing about the audio changes, so `transcribedAt`, which retention counts from, stays.
    @discardableResult
    static func replaceTranscript(base: URL, with transcript: Transcript) throws -> URL? {
        let text = transcript.formatted + "\n"
        if TranscriptHistory.isBlank(text), TranscriptHistory.hasWords(base: base) {
            throw TranscriptHistory.NoWords()
        }
        let kept = try TranscriptHistory.keep(base: base, replacedBy: text)
        try text.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        let sidecarURL = RecordingSidecar.url(forBase: base)
        if var sidecar = RecordingSidecar.load(at: sidecarURL), sidecar.state == .processed {
            sidecar.transcribedWith = transcript.transcribedWith
            sidecar.leftOutLines = transcript.leftOutLines
            // The transcript is already saved; this is only a record of it.
            try? sidecar.save(to: sidecarURL)
        }
        return kept
    }

    /// Finishes a new recording. If transcription fails, the WAVs stay and the
    /// sidecar still says `recording`, so the next launch offers it again.
    ///
    /// Only a transcript with words in it sets `transcribedAt`, which is what lets
    /// retention delete the audio later (finding from the deep review). A capture
    /// with no transcript keeps its audio until the user deals with it.
    static func finish(
        parts: [URL], base: URL, pipeline: RecordingPipeline?, encoder: AudioEncoding = AACEncoder(),
        now: Date = Date(),
        onStage: ((ProcessingStage, Int, Int) -> Void)? = nil
    ) async throws -> Transcript? {
        var transcript: Transcript?
        if let pipeline {
            let result = try await pipeline.transcribe(parts: parts, keepingCleanedAudio: true)
            // A retry after a failure can find an earlier transcript here.
            try TranscriptHistory.keep(base: base, replacedBy: result.formatted + "\n")
            try (result.formatted + "\n").write(
                to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
            transcript = result
        }
        onStage?(.savingAudio, 1, 1)
        let archived = archive(parts: parts, encoder: encoder)
        let sidecarURL = RecordingSidecar.url(forBase: base)
        var sidecar = RecordingSidecar.load(at: sidecarURL) ?? RecordingSidecar(createdAt: now, state: .recording)
        sidecar.state = .processed
        sidecar.pid = nil
        // The cleaned mic is extra, made from the raw part, which is archived on its own
        // above. So a problem here can't cost the recording, or block retention's proof.
        let cleaned = archive(parts: transcript?.cleanedAudio ?? [], encoder: encoder)
        // The debug pair stays WAV, to compare without a codec in between, and is listed so
        // retention and the Trash take it with the rest.
        sidecar.audioFiles = (archived.files + cleaned.files + (transcript?.echoDebugAudio ?? [])).map(
            \.lastPathComponent)
        // Lasts past the terminal. Retention isn't held for these, as it is for a doubtful
        // track: most calls have some, so it would never run (D-73).
        sidecar.leftOutLines = transcript?.leftOutLines
        sidecar.transcribedWith = transcript?.transcribedWith
        // A WAV that couldn't be archived may hold audio the transcript never reached,
        // such as after a stale header, so it mustn't become eligible for deletion. The
        // same goes for a doubtful track, because only the audio can settle its lines.
        if archived.kept.isEmpty, let transcript, !transcript.hasDoubtfulTrack,
            !transcript.formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            sidecar.transcribedAt = now
        }
        try sidecar.save(to: sidecarURL)
        // With a transcript these go in its notes, so the app shows them too; the terminal
        // prints notes. From the M5 review.
        let kept = archived.kept + cleaned.kept
        if transcript != nil {
            transcript?.notes += kept
        } else {
            for line in kept { print("⚠  \(line)") }
        }
        return transcript
    }
}
