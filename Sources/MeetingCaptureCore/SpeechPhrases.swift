import Foundation

/// Cuts a track at its pauses, so each phrase can be transcribed in the language that fits it (M10).
///
/// Whisper takes one language for 30 s at a time and bends or translates everything else into it.
/// A phrase between two pauses is mostly in one language, so it's the unit to choose for.
enum SpeechPhrases {

    /// Level is read every 0.1 s.
    static let hop = 0.1
    /// A pause this long ends a phrase.
    static let pause = 0.7
    /// A phrase without a pause is cut at this length, at the quietest place in its last seconds.
    static let longest = 12.0
    private static let searchBack = 3.0
    /// Shorter than this is a click, not a word.
    private static let shortest = 0.3
    /// Kept around a phrase, because a word starts and ends more quietly than it sounds.
    private static let leadIn = 0.2
    private static let leadOut = 0.3

    /// Sample ranges holding speech, in order and not overlapping. Empty when the track is silent.
    static func find(in samples: [Float], rate: Int) -> [Range<Int>] {
        let step = Int(hop * Double(rate))
        guard step > 0, samples.count >= step else { return [] }
        let levels = stride(from: 0, through: samples.count - step, by: step).map { start in
            (samples[start..<(start + step)].reduce(Float(0)) { $0 + $1 * $1 } / Float(step)).squareRoot()
        }
        let threshold = threshold(for: levels)
        let pauseHops = Int((pause / hop).rounded())
        let longestHops = Int((longest / hop).rounded())
        let searchHops = Int((searchBack / hop).rounded())

        // In hops: the range, and whether each end is a forced cut rather than a pause.
        var found: [(range: Range<Int>, cutStart: Bool, cutEnd: Bool)] = []
        var start: Int?
        var lastLoud = 0
        var startIsCut = false
        for (index, level) in levels.enumerated() {
            if level > threshold {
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

        var phrases: [Range<Int>] = []
        for (range, cutStart, cutEnd) in found {
            // The end of a cut phrase may be short, but it's the tail of real speech.
            guard cutStart || Double(range.count) * hop >= shortest - 1e-9 else { continue }
            let from = range.lowerBound * step - (cutStart ? 0 : Int(leadIn * Double(rate)))
            let to = range.upperBound * step + (cutEnd ? 0 : Int(leadOut * Double(rate)))
            let lower = max(from, phrases.last?.upperBound ?? 0)
            let upper = min(to, samples.count)
            if lower < upper { phrases.append(lower..<upper) }
        }
        return phrases
    }

    /// Three times the quiet level, but never more than a tenth of the loud one: a track that's
    /// nearly all speech has no quiet, and a threshold read from its speech would drop words.
    /// Not proven on every room; too low only costs time, so it errs that way.
    static func threshold(for levels: [Float]) -> Float {
        guard !levels.isEmpty else { return 0 }
        let sorted = levels.sorted()
        let quiet = sorted[sorted.count / 10]
        // The loudest hundredth, so a mic that's mostly silent still shows its speech.
        let loud = sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
        return max(0.0005, min(quiet * 3, loud * 0.1))
    }
}
