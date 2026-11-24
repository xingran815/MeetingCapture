import Foundation

/// Cuts a track at its pauses, so each phrase can be given the language that fits it (M10).
///
/// Whisper takes one language for 30 s at a time and bends or translates everything else into it.
/// A phrase between two pauses is mostly in one language, so it's the unit to choose for.
enum SpeechPhrases {

    /// Level is read every 0.1 s.
    static let hop = 0.1
    /// A pause this long ends a phrase. Short, because two people swap languages quickly, and
    /// `LanguageRuns` joins what belongs together again.
    static let pause = 0.3
    /// Whether something is speech is judged on stretches without a pause this long. A soft speaker's
    /// single words are each too short to tell from noise (M10 deep review Q1).
    static let stretchPause = 0.7
    /// A phrase without a pause is cut at this length, at the quietest place in its last seconds.
    static let longest = 12.0
    private static let searchBack = 3.0
    /// Shorter than this is a click, unless it's loud: "ja" and "evet" can be 0.2 s.
    private static let shortestHops = 3
    private static let shortestLoudHops = 2
    private static let loudFactor: Float = 3
    /// A soft stretch has to last longer, or noise passes for it.
    private static let shortestSoftHops = 6
    /// Left around a loud phrase when looking for soft ones, so their edges can't overlap.
    private static let roomHops = 5
    /// Kept around a phrase, because a word starts and ends more quietly than it sounds.
    private static let leadIn = 0.2
    private static let leadOut = 0.3

    struct Phrase: Equatable {
        /// The samples to transcribe, with a little room around the speech.
        let range: Range<Int>
        /// Where the speech in them ends.
        let speechEnd: Int
    }

    /// The phrases, in order and not overlapping. Empty when the track is silent.
    static func find(in samples: [Float], rate: Int) -> [Phrase] {
        let step = Int(hop * Double(rate))
        guard step > 0, samples.count >= step else { return [] }
        let levels = stride(from: 0, through: samples.count - step, by: step).map { start in
            (samples[start..<(start + step)].reduce(Float(0)) { $0 + $1 * $1 } / Float(step)).squareRoot()
        }
        let threshold = threshold(for: levels)
        let soft = softThreshold(for: levels)
        var found = cuts(in: levels, 0..<levels.count, over: threshold).filter { piece in
            // The end of a cut phrase may be short, but it's the tail of real speech.
            let isLoud = piece.range.contains { levels[$0] > threshold * loudFactor }
            return piece.cutStart || piece.range.count >= (isLoud ? shortestLoudHops : shortestHops)
        }
        // A soft speaker beside a loud one, in the gaps. One threshold can't do both: low enough for
        // this, it joins the loud phrases through the noise between them, and words are lost.
        var softFound: [Stretch] = []
        if soft < threshold {
            let edges = [0] + found.flatMap { [$0.range.lowerBound, $0.range.upperBound] } + [levels.count]
            for index in stride(from: 0, to: edges.count, by: 2) {
                let from = edges[index] + (index == 0 ? 0 : roomHops)
                let to = edges[index + 1] - (index + 2 == edges.count ? 0 : roomHops)
                guard from < to else { continue }
                softFound += cuts(in: levels, from..<to, over: soft).filter {
                    $0.cutStart || $0.range.count >= shortestSoftHops
                }
            }
        }
        found =
            found.flatMap { split($0, levels, over: threshold) } + softFound.flatMap { split($0, levels, over: soft) }
        found.sort { $0.range.lowerBound < $1.range.lowerBound }

        // A phrase's start gets its room first: what's short there is the first word of a new language.
        let starts = found.enumerated().map { index, piece in
            let wanted = piece.range.lowerBound * step - (piece.cutStart ? 0 : Int(leadIn * Double(rate)))
            return max(wanted, index == 0 ? 0 : found[index - 1].range.upperBound * step)
        }
        return found.indices.map { index in
            let speechEnd = found[index].range.upperBound * step
            let wanted = speechEnd + (found[index].cutEnd ? 0 : Int(leadOut * Double(rate)))
            let upper = min(wanted, index + 1 < starts.count ? starts[index + 1] : samples.count)
            return Phrase(range: starts[index]..<upper, speechEnd: min(speechEnd, upper))
        }
    }

    /// In hops, and whether each end is a forced cut rather than a pause.
    private typealias Stretch = (range: Range<Int>, cutStart: Bool, cutEnd: Bool)

    /// A stretch at its short pauses.
    private static func split(_ stretch: Stretch, _ levels: [Float], over threshold: Float) -> [Stretch] {
        let pauseHops = Int((pause / hop).rounded())
        var pieces: [Range<Int>] = []
        for index in stretch.range where levels[index] > threshold {
            if let last = pieces.last, index - last.upperBound < pauseHops {
                pieces[pieces.count - 1] = last.lowerBound..<(index + 1)
            } else {
                pieces.append(index..<(index + 1))
            }
        }
        guard let first = pieces.first, let last = pieces.last else { return [stretch] }
        // A forced cut can leave a quiet edge, which belongs to the phrase.
        if stretch.cutStart { pieces[0] = stretch.range.lowerBound..<first.upperBound }
        if stretch.cutEnd {
            pieces[pieces.count - 1] =
                pieces[pieces.count - 1].lowerBound..<max(last.upperBound, stretch.range.upperBound)
        }
        return pieces.enumerated().map { index, range in
            (range, index == 0 && stretch.cutStart, index == pieces.count - 1 && stretch.cutEnd)
        }
    }

    /// Stretches over a level.
    private static func cuts(in levels: [Float], _ hops: Range<Int>, over threshold: Float) -> [Stretch] {
        let pauseHops = Int((stretchPause / hop).rounded())
        let longestHops = Int((longest / hop).rounded())
        let searchHops = Int((searchBack / hop).rounded())
        var found: [Stretch] = []
        var start: Int?
        var lastLoud = 0
        var startIsCut = false
        for index in hops {
            if levels[index] > threshold {
                if start == nil {
                    start = index
                    startIsCut = false
                }
                lastLoud = index
            }
            guard let begin = start else { continue }
            if index - lastLoud >= pauseHops {
                found.append((begin..<(lastLoud + 1), startIsCut, false))
                start = nil
            } else if index + 1 - begin >= longestHops {
                let search = (index + 1 - searchHops)..<(index + 1)
                let cut = search.min { levels[$0] < levels[$1] } ?? index + 1
                if cut > lastLoud {
                    // The speech is already over, so this is a pause that isn't long enough yet.
                    // Starting the next phrase in it would end that phrase before it begins.
                    found.append((begin..<(lastLoud + 1), startIsCut, false))
                    start = nil
                    continue
                }
                found.append((begin..<cut, startIsCut, true))
                start = cut
                startIsCut = true
            }
        }
        if let begin = start, lastLoud + 1 > begin { found.append((begin..<(lastLoud + 1), startIsCut, false)) }
        return found
    }

    /// Where a phrase is cut: three times the quiet level, so steady noise isn't speech, but no more
    /// than a tenth of the loud one.
    ///
    /// Tried on one call and invented noise. Too low only costs time and lets noise through as phrases.
    static func threshold(for levels: [Float]) -> Float {
        guard let span = span(of: levels) else { return 0 }
        return max(softThreshold(for: levels), min(span.quiet * 3, span.loud * 0.1))
    }

    /// Under this nothing is looked for: not quite twice the noise floor, if the track has one. In
    /// dense talk the quiet tenth may be speech too, and then it's at most a tenth of the loud level,
    /// because a threshold read from speech would drop a softer speaker.
    static func softThreshold(for levels: [Float]) -> Float {
        guard let span = span(of: levels) else { return 0 }
        return max(0.0005, span.hasFloor ? span.quiet * 1.8 : min(span.quiet * 1.8, span.loud * 0.1))
    }

    private struct Span {
        let quiet: Float
        let loud: Float
        let hasFloor: Bool
    }

    private static func span(of levels: [Float]) -> Span? {
        guard !levels.isEmpty else { return nil }
        let sorted = levels.sorted()
        func share(_ share: Int) -> Float { sorted[min(sorted.count - 1, sorted.count * share / 100)] }
        let quiet = share(10)
        // The loudest hundredth, which one bump can't set. A track with less speech than that shows
        // it only in its third-loudest 0.1 s, which a click is too short for.
        let peak = sorted[sorted.count - min(3, max(1, sorted.count / 5))]
        let loud = share(99) > quiet * 3 ? min(peak, share(99)) : peak
        // Noise stays near one level, so much of the track lies just above the quiet tenth. Speech varies.
        return Span(quiet: quiet, loud: loud, hasFloor: quiet < loud * 0.15 && share(25) < quiet * 1.5)
    }
}
