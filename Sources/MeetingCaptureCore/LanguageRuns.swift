import Foundation

/// Decides which of two languages each stretch of a track is in (M10).
///
/// Whisper can say which language a piece sounds like before it writes a word. Asking that first, and
/// then decoding a clear stretch once, beat decoding everything twice and comparing: a decode in the
/// wrong language is often a fluent translation the model is sure of, or leaves the other language's
/// sentence out. Only unclear stretches are compared. Measured on public conversations (spec 09).
enum LanguageRuns {

    /// A piece whose score is under this may hold both languages, so it's cut up and asked again.
    static let mixedUnder = 5.0
    /// The shortest part of such a piece.
    static let shortestPart = 1.5
    /// What a change of language between two pieces costs, in log odds.
    static let changeCost = 1.0
    /// A piece shorter than this says less about its language, in proportion.
    static let fullWeight = 1.0
    /// Neighbours in one language are decoded together up to this long, over pauses up to `bridge`.
    static let longest = 12.0
    static let bridge = 1.0
    /// A run whose every score is under this is decoded in both languages: it mixes words of both, or
    /// neither stands out, and then what the model is surer of is the better guess.
    static let unsureUnder = 4.0

    struct Piece: Equatable {
        let phrase: SpeechPhrases.Phrase
        /// How much likelier the second language is than the first, as log odds. Nil when the model
        /// couldn't be asked.
        let margin: Double?
    }

    struct Run: Equatable {
        var phrase: SpeechPhrases.Phrase
        /// 0 for the main language, 1 for the second, nil when nothing says which, and then both are tried.
        let language: Int?
        /// The surest score of its pieces, whichever language it speaks for.
        var sureness: Double
        /// Whether one decode, in `language`, is enough.
        var isClear: Bool { language != nil && sureness >= unsureUnder }
    }

    /// The likeliest language for each piece, when changing between neighbours has a price: a short
    /// or unclear piece goes with those around it. Nil for a piece nothing could be said about.
    static func languages(of pieces: [Piece], rate: Int) -> [Int?] {
        guard !pieces.isEmpty, rate > 0 else { return [] }
        var scores = [0.0, 0.0]
        var cameFrom: [[Int]] = []
        for (index, piece) in pieces.enumerated() {
            let seconds = Double(piece.phrase.speechEnd - piece.phrase.range.lowerBound) / Double(rate)
            let finite = piece.margin.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let margin = finite * min(1, max(0, seconds) / fullWeight)
            let own = [-margin / 2, margin / 2]
            guard index > 0 else {
                scores = own
                cameFrom.append([0, 1])
                continue
            }
            let stays = [scores[0] >= scores[1] - changeCost, scores[1] >= scores[0] - changeCost]
            cameFrom.append([stays[0] ? 0 : 1, stays[1] ? 1 : 0])
            scores = [
                max(scores[0], scores[1] - changeCost) + own[0], max(scores[1], scores[0] - changeCost) + own[1],
            ]
        }
        var language = scores[1] > scores[0] ? 1 : 0
        var chosen = [Int?](repeating: nil, count: pieces.count)
        for index in pieces.indices.reversed() {
            chosen[index] = language
            language = cameFrom[index][language]
        }
        // With no answer at all there's nothing for the neighbours to lend.
        return pieces.contains { $0.margin?.isFinite == true } ? chosen : chosen.map { _ in nil }
    }

    /// Neighbours in one language, joined: the model writes better with more to go on.
    static func runs(of pieces: [Piece], rate: Int) -> [Run] {
        let chosen = languages(of: pieces, rate: rate)
        var runs: [Run] = []
        for (piece, language) in zip(pieces, chosen) {
            let phrase = piece.phrase
            let sureness = piece.margin.flatMap { $0.isFinite ? abs($0) : nil } ?? 0
            if let last = runs.last, last.language == language,
                Double(phrase.range.lowerBound - last.phrase.speechEnd) <= bridge * Double(rate),
                Double(phrase.range.upperBound - last.phrase.range.lowerBound) <= longest * Double(rate)
            {
                runs[runs.count - 1].phrase = SpeechPhrases.Phrase(
                    range: last.phrase.range.lowerBound..<phrase.range.upperBound, speechEnd: phrase.speechEnd)
                runs[runs.count - 1].sureness = max(last.sureness, sureness)
            } else {
                runs.append(Run(phrase: phrase, language: language, sureness: sureness))
            }
        }
        return runs
    }

    /// A phrase cut at its quietest places into parts of at least `shortestPart`, or just itself when
    /// it's too short for two. The parts follow each other without a gap and cover the phrase.
    static func parts(of phrase: SpeechPhrases.Phrase, in samples: [Float], rate: Int) -> [SpeechPhrases.Phrase] {
        let step = rate / 20
        guard step > 0, phrase.speechEnd > phrase.range.lowerBound else { return [phrase] }
        let cuts = quietCuts(in: phrase.range.lowerBound..<phrase.speechEnd, samples, rate: rate, step: step)
        let edges = [phrase.range.lowerBound] + cuts + [phrase.range.upperBound]
        return zip(edges, edges.dropFirst()).map { from, to in
            SpeechPhrases.Phrase(range: from..<to, speechEnd: min(to, phrase.speechEnd))
        }
    }

    private static func quietCuts(in range: Range<Int>, _ samples: [Float], rate: Int, step: Int) -> [Int] {
        let least = Int(shortestPart * Double(rate))
        guard range.count >= 2 * least + step else { return [] }
        let middle = (range.lowerBound + range.upperBound) / 2
        var cut = range.lowerBound + least
        var lowest = Float.infinity
        for place in stride(from: cut, through: range.upperBound - least, by: step) {
            let around = max(range.lowerBound, place - step)..<min(range.upperBound, place + step)
            let energy = samples[around].reduce(Float(0)) { $0 + $1 * $1 }
            // Of two equally quiet places, the one nearer the middle.
            let weighted = energy * (1 + 0.5 * Float(abs(place - middle)) / Float(range.count))
            if weighted < lowest {
                lowest = weighted
                cut = place
            }
        }
        return quietCuts(in: range.lowerBound..<cut, samples, rate: rate, step: step) + [cut]
            + quietCuts(in: cut..<range.upperBound, samples, rate: rate, step: step)
    }
}
