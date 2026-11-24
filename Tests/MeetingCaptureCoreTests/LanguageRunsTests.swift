import XCTest

@testable import MeetingCaptureCore

private struct SeededRuns: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

/// M10: deciding which of two languages each piece is in, joining neighbours, and cutting a mixed piece.
/// Written against the constants in `LanguageRuns`, which may still be tuned.
final class LanguageRunsTests: XCTestCase {

    private let rate = 16_000

    private func at(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    /// A piece from `from` to `to` seconds whose speech ends 0.3 s before `to` (the lead-out).
    private func piece(_ from: Double, _ to: Double, _ margin: Double?, speechEnd: Double? = nil) -> LanguageRuns.Piece
    {
        LanguageRuns.Piece(
            phrase: SpeechPhrases.Phrase(range: at(from)..<at(to), speechEnd: at(speechEnd ?? to - 0.3)), margin: margin
        )
    }

    /// A piece of `seconds` of speech, back to back from 0.
    private func pieces(_ spec: [(Double, Double?)]) -> [LanguageRuns.Piece] {
        var at = 0.0
        return spec.map { seconds, margin in
            defer { at += seconds + 0.3 }
            return piece(at, at + seconds + 0.3, margin, speechEnd: at + seconds)
        }
    }

    // MARK: languages

    func testNothingInNothingOut() {
        XCTAssertEqual(LanguageRuns.languages(of: [], rate: rate), [])
        XCTAssertEqual(LanguageRuns.runs(of: [], rate: rate), [])
    }

    func testARateOfZeroOrLessGivesNothing() {
        let some = pieces([(2, 3)])
        XCTAssertEqual(LanguageRuns.languages(of: some, rate: 0), [])
        XCTAssertEqual(LanguageRuns.languages(of: some, rate: -5), [])
        XCTAssertEqual(LanguageRuns.runs(of: some, rate: 0), [])
    }

    func testWhenNothingCouldBeAskedEveryPieceIsNil() {
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, nil), (2, nil), (2, nil)]), rate: rate), [nil, nil, nil])
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, .nan), (2, .infinity), (2, -.infinity)]), rate: rate),
            [nil, nil, nil])
    }

    func testOneClearPieceIsItsOwnLanguage() {
        XCTAssertEqual(LanguageRuns.languages(of: pieces([(2, 3)]), rate: rate), [1])
        XCTAssertEqual(LanguageRuns.languages(of: pieces([(2, -3)]), rate: rate), [0])
    }

    func testAnUnclearPieceFollowsItsNeighboursAndAWeakOneToo() {
        let strong = 4 * LanguageRuns.changeCost
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, strong), (2, nil), (2, strong)]), rate: rate), [1, 1, 1])
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, -strong), (2, nil), (2, -strong)]), rate: rate), [0, 0, 0])
        // Weak against the price of two changes.
        let weak = -LanguageRuns.changeCost * 0.5
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, strong), (2, weak), (2, strong)]), rate: rate), [1, 1, 1])
    }

    func testAClearPieceBetweenOthersStillChangesLanguage() {
        let strong = 4 * LanguageRuns.changeCost
        // Clear enough to pay for the change in and out.
        let clear = -(2 * LanguageRuns.changeCost + 3)
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, strong), (2, clear), (2, strong)]), rate: rate), [1, 0, 1])
    }

    func testAShortPieceWeighsLessThanALongOneWithTheSameMargin() {
        let strong = 4 * LanguageRuns.changeCost
        let against = -(2 * LanguageRuns.changeCost + 1)
        let short = LanguageRuns.fullWeight * 0.1
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, strong), (short, against), (2, strong)]), rate: rate), [1, 1, 1],
            "a piece of \(short) s is outweighed")
        XCTAssertEqual(
            LanguageRuns.languages(
                of: pieces([(2, strong), (LanguageRuns.fullWeight * 2, against), (2, strong)]), rate: rate),
            [1, 0, 1], "a long piece with the same margin is not")
    }

    func testNaNAndInfinityCountAsNothingBesideARealAnswer() {
        let strong = 4 * LanguageRuns.changeCost
        XCTAssertEqual(
            LanguageRuns.languages(of: pieces([(2, strong), (2, .nan), (2, .infinity)]), rate: rate), [1, 1, 1])
    }

    func testTheFirstPieceWithNoAnswerTakesTheNextOnes() {
        let strong = 4 * LanguageRuns.changeCost
        XCTAssertEqual(LanguageRuns.languages(of: pieces([(2, nil), (2, strong)]), rate: rate), [1, 1])
    }

    private func objective(_ chosen: [Int], _ input: [LanguageRuns.Piece]) -> Double {
        var total = 0.0
        for (index, piece) in input.enumerated() {
            let seconds = Double(piece.phrase.speechEnd - piece.phrase.range.lowerBound) / Double(rate)
            let finite = piece.margin.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let margin = finite * min(1, max(0, seconds) / LanguageRuns.fullWeight)
            total += chosen[index] == 1 ? margin / 2 : -margin / 2
            if index > 0, chosen[index] != chosen[index - 1] { total -= LanguageRuns.changeCost }
        }
        return total
    }

    func testTheAnswerIsTheBestOneByBruteForce() {
        var rng = SeededRuns(state: 99)
        for round in 0..<400 {
            let count = Int.random(in: 1...8, using: &rng)
            let input = pieces(
                (0..<count).map { _ in
                    let seconds = Double.random(in: 0.1...3, using: &rng)
                    switch Int.random(in: 0..<10, using: &rng) {
                    case 0: return (seconds, nil)
                    case 1: return (seconds, .nan)
                    default: return (seconds, Double.random(in: -8...8, using: &rng))
                    }
                })
            let answer = LanguageRuns.languages(of: input, rate: rate)
            XCTAssertEqual(answer.count, count)
            guard input.contains(where: { $0.margin?.isFinite == true }) else {
                XCTAssertTrue(answer.allSatisfy { $0 == nil }, "round \(round)")
                continue
            }
            let chosen = answer.map { $0 ?? -1 }
            XCTAssertFalse(chosen.contains(-1), "round \(round): a nil beside a real answer")
            var best = -Double.infinity
            for mask in 0..<(1 << count) {
                best = max(best, objective((0..<count).map { (mask >> $0) & 1 }, input))
            }
            XCTAssertEqual(objective(chosen, input), best, accuracy: 1e-9, "round \(round): \(input.map(\.margin))")
        }
    }

    func testNegatingEveryMarginSwapsEveryLanguage() {
        var rng = SeededRuns(state: 5)
        for round in 0..<200 {
            let spec = (0..<Int.random(in: 1...10, using: &rng)).map { _ in
                (Double.random(in: 0.1...3, using: &rng), Optional(Double.random(in: -8...8, using: &rng)))
            }
            let a = LanguageRuns.languages(of: pieces(spec), rate: rate)
            let b = LanguageRuns.languages(of: pieces(spec.map { ($0.0, $0.1.map { -$0 }) }), rate: rate)
            XCTAssertEqual(a.map { $0.map { 1 - $0 } }, b, "round \(round)")
        }
    }

    // MARK: runs

    func testNeighboursInOneLanguageAreJoinedWithTheirRangeAndTheLastSpeechEnd() {
        let input = [piece(1, 3.3, 5, speechEnd: 3.0), piece(3.5, 6.3, 5, speechEnd: 6.0)]
        let runs = LanguageRuns.runs(of: input, rate: rate)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].language, 1)
        XCTAssertEqual(runs[0].phrase.range, at(1)..<at(6.3))
        XCTAssertEqual(runs[0].phrase.speechEnd, at(6.0))
    }

    func testAPauseUpToTheBridgeJoinsAndOneJustOverDoesNot() {
        let first = piece(1, 3.3, 5, speechEnd: 3.0)
        let joined = piece(3.0 + LanguageRuns.bridge, 4 + LanguageRuns.bridge, 5)
        XCTAssertEqual(LanguageRuns.runs(of: [first, joined], rate: rate).count, 1)
        let apart = piece(3.0 + LanguageRuns.bridge + 0.1, 4 + LanguageRuns.bridge + 0.1, 5)
        XCTAssertEqual(LanguageRuns.runs(of: [first, apart], rate: rate).count, 2)
    }

    func testARunStopsAtTheLongestAndStartsANewOne() {
        let length = LanguageRuns.longest * 0.4
        let input = (0..<3).map { n -> LanguageRuns.Piece in
            let from = Double(n) * (length + 0.1)
            return piece(from, from + length, 5, speechEnd: from + length - 0.05)
        }
        let runs = LanguageRuns.runs(of: input, rate: rate)
        XCTAssertEqual(runs.count, 2, "two fit, the third would be over \(LanguageRuns.longest) s")
        XCTAssertEqual(runs[0].phrase.range, input[0].phrase.range.lowerBound..<input[1].phrase.range.upperBound)
        XCTAssertEqual(runs[1].phrase, input[2].phrase)
        for run in runs {
            XCTAssertLessThanOrEqual(run.phrase.range.count, at(LanguageRuns.longest))
        }
    }

    func testDifferentLanguagesAreNeverJoined() {
        let strong = 4 * LanguageRuns.changeCost
        let runs = LanguageRuns.runs(of: pieces([(2, strong), (2, -strong), (2, strong)]), rate: rate)
        XCTAssertEqual(runs.map(\.language), [1, 0, 1])
    }

    func testPiecesNothingCouldBeAskedAboutAreJoinedWithinTheBridgeAsANilRun() {
        // Changed on purpose (M10 deep review, low): with no answer anywhere they're still joined, so the
        // model gets more to go on. A nil run never joins one with a language, and the bridge and the
        // longest still apply.
        let joined = LanguageRuns.runs(of: pieces([(1, nil), (1, nil), (1, nil)]), rate: rate)
        XCTAssertEqual(joined.count, 1)
        XCTAssertNil(joined[0].language)
        XCTAssertEqual(joined[0].phrase.range, at(0)..<at(3.9))
        let apart = [
            piece(0, 1.3, nil, speechEnd: 1.0), piece(1.0 + LanguageRuns.bridge + 0.1, 3 + LanguageRuns.bridge, nil),
        ]
        XCTAssertEqual(LanguageRuns.runs(of: apart, rate: rate).count, 2)
        let length = LanguageRuns.longest * 0.4
        let long = (0..<3).map { n -> LanguageRuns.Piece in
            let from = Double(n) * (length + 0.1)
            return piece(from, from + length, nil, speechEnd: from + length - 0.05)
        }
        XCTAssertEqual(LanguageRuns.runs(of: long, rate: rate).count, 2)
    }

    func testANilRunAndARunWithALanguageAreNeverJoined() {
        let known = LanguageRuns.Run(
            phrase: SpeechPhrases.Phrase(range: 0..<10, speechEnd: 10), language: 1, sureness: 5)
        let nilRun = LanguageRuns.Run(
            phrase: SpeechPhrases.Phrase(range: 10..<20, speechEnd: 20), language: nil, sureness: 0)
        XCTAssertNotEqual(known.language, nilRun.language)
        // `languages` answers all or none, so the two never meet in one call.
        for spec in [[(1.0, 4.0 as Double?), (1, nil)], [(1.0, nil as Double?), (1, nil)]] {
            let chosen = LanguageRuns.languages(of: pieces(spec), rate: rate)
            XCTAssertTrue(chosen.allSatisfy { $0 == nil } || chosen.allSatisfy { $0 != nil })
        }
    }

    // MARK: sureness and isClear (M10 deep review)

    private func run(_ language: Int?, _ sureness: Double) -> LanguageRuns.Run {
        LanguageRuns.Run(
            phrase: SpeechPhrases.Phrase(range: 0..<10, speechEnd: 10), language: language, sureness: sureness)
    }

    func testARunsSurenessIsTheLargestMagnitudeOfItsJoinedPieces() {
        let input = pieces([(2, 5), (2, 7.5), (2, 6)])
        let runs = LanguageRuns.runs(of: input, rate: rate)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].sureness, 7.5, accuracy: 1e-9)
        // The sign doesn't matter: a clear answer for the main language is as sure.
        let negative = LanguageRuns.runs(of: pieces([(2, -5), (2, -7.5), (2, -6)]), rate: rate)
        XCTAssertEqual(negative[0].sureness, 7.5, accuracy: 1e-9)
        XCTAssertEqual(negative[0].language, 0)
    }

    func testSurenessIgnoresNilNaNAndInfiniteMargins() {
        let input = pieces([(2, 6), (2, nil), (2, .nan), (2, .infinity), (2, -.infinity)])
        let runs = LanguageRuns.runs(of: input, rate: rate)
        XCTAssertEqual(runs.first?.sureness ?? -1, 6, accuracy: 1e-9)
        XCTAssertEqual(runs.count, 1, "the others follow the clear one")
    }

    func testANilRunHasSurenessZero() {
        for spec in [[(2.0, nil as Double?)], [(2.0, .nan as Double?), (2, .infinity)]] {
            for run in LanguageRuns.runs(of: pieces(spec), rate: rate) {
                XCTAssertNil(run.language)
                XCTAssertEqual(run.sureness, 0)
                XCTAssertFalse(run.isClear)
            }
        }
    }

    func testIsClearAtAboveAndBelowTheThreshold() {
        XCTAssertTrue(run(1, LanguageRuns.unsureUnder).isClear, "at the threshold")
        XCTAssertTrue(run(0, LanguageRuns.unsureUnder + 0.01).isClear)
        XCTAssertTrue(run(1, LanguageRuns.unsureUnder * 3).isClear)
        XCTAssertFalse(run(1, LanguageRuns.unsureUnder - 0.01).isClear)
        XCTAssertFalse(run(0, 0).isClear)
    }

    func testIsClearIsNeverTrueWithoutALanguage() {
        for sureness in [0, LanguageRuns.unsureUnder, 100] {
            XCTAssertFalse(run(nil, sureness).isClear, "\(sureness)")
        }
    }

    func testARunWithOneClearAndOneWeakPieceIsClear() {
        let clear = LanguageRuns.unsureUnder + 2
        let runs = LanguageRuns.runs(of: pieces([(2, clear), (2, LanguageRuns.changeCost * 0.2)]), rate: rate)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].sureness, clear, accuracy: 1e-9)
        XCTAssertTrue(runs[0].isClear)
        // Two weak pieces together are not.
        let weak = LanguageRuns.runs(of: pieces([(2, 1.0), (2, 1.5)]), rate: rate)
        XCTAssertEqual(weak.count, 1)
        XCTAssertFalse(weak[0].isClear)
    }

    func testTheLongestIsTheSameAsAPhrasesLongest() {
        XCTAssertEqual(LanguageRuns.longest, SpeechPhrases.longest)
    }

    func testAWeakPieceIsFoldedIntoItsNeighboursRun() {
        let strong = 4 * LanguageRuns.changeCost
        let runs = LanguageRuns.runs(of: pieces([(2, strong), (1, nil), (2, strong)]), rate: rate)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].language, 1)
    }

    func testRunsKeepEveryPieceOnceInOrderOverRandomInput() {
        var rng = SeededRuns(state: 21)
        for round in 0..<200 {
            var from = 0.0
            var input: [LanguageRuns.Piece] = []
            for _ in 0..<Int.random(in: 1...12, using: &rng) {
                let length = Double.random(in: 0.2...9, using: &rng)
                let margin: Double? =
                    Int.random(in: 0..<8, using: &rng) == 0 ? nil : Double.random(in: -8...8, using: &rng)
                input.append(piece(from, from + length + 0.3, margin, speechEnd: from + length))
                from += length + 0.3 + Double.random(in: 0...2, using: &rng)
            }
            let runs = LanguageRuns.runs(of: input, rate: rate)
            var next = 0
            var last = 0
            for run in runs {
                XCTAssertGreaterThanOrEqual(run.phrase.range.lowerBound, last, "round \(round) overlap")
                last = run.phrase.range.upperBound
                let members = input[next...].prefix { $0.phrase.range.upperBound <= run.phrase.range.upperBound }
                XCTAssertFalse(members.isEmpty, "round \(round)")
                XCTAssertEqual(members.first?.phrase.range.lowerBound, run.phrase.range.lowerBound)
                XCTAssertEqual(members.last?.phrase.speechEnd, run.phrase.speechEnd)
                if members.count > 1 { XCTAssertLessThanOrEqual(run.phrase.range.count, at(LanguageRuns.longest)) }
                next += members.count
            }
            XCTAssertEqual(next, input.count, "round \(round): every piece is in a run")
        }
    }

    // MARK: parts

    private func tone(_ seconds: Double, rate: Int, silentFrom: Double? = nil, silentTo: Double? = nil) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { i in
            let t = Double(i) / Double(rate)
            if let a = silentFrom, let b = silentTo, t >= a, t < b { return 0 }
            return 0.3 * sin(2 * .pi * 300 * Float(i) / Float(rate))
        }
    }

    func testAPhraseTooShortForTwoPartsComesBackAsItself() {
        let samples = tone(8, rate: rate)
        let short = SpeechPhrases.Phrase(
            range: at(1)..<at(1 + LanguageRuns.shortestPart * 2 - 0.2),
            speechEnd: at(1 + LanguageRuns.shortestPart * 2 - 0.5))
        XCTAssertEqual(LanguageRuns.parts(of: short, in: samples, rate: rate), [short])
    }

    func testAPhraseWithNoSpeechIsReturnedAsItself() {
        let phrase = SpeechPhrases.Phrase(range: 1000..<5000, speechEnd: 1000)
        XCTAssertEqual(LanguageRuns.parts(of: phrase, in: [Float](repeating: 0, count: 6000), rate: rate), [phrase])
    }

    func testALongPhraseIsCutAtTheQuietPlaceInTheMiddle() {
        let length = LanguageRuns.shortestPart * 4
        let gap = (length / 2 - 0.1, length / 2 + 0.1)
        let samples = tone(length + 1, rate: rate, silentFrom: gap.0, silentTo: gap.1)
        let phrase = SpeechPhrases.Phrase(range: 0..<at(length + 0.3), speechEnd: at(length))
        let parts = LanguageRuns.parts(of: phrase, in: samples, rate: rate)
        assertCovers(parts, phrase)
        XCTAssertGreaterThanOrEqual(parts.count, 2)
        XCTAssertTrue(
            parts.dropLast().contains {
                $0.range.upperBound >= at(gap.0) - rate / 20 && $0.range.upperBound <= at(gap.1) + rate / 20
            },
            "a cut is in the silent gap: \(parts.map(\.range))")
    }

    func testEveryPartHasAtLeastTheShortestPartOfSpeech() {
        let length = LanguageRuns.shortestPart * 7
        let phrase = SpeechPhrases.Phrase(range: 0..<at(length + 0.3), speechEnd: at(length))
        let parts = LanguageRuns.parts(of: phrase, in: tone(length + 1, rate: rate), rate: rate)
        XCTAssertGreaterThan(parts.count, 1)
        assertCovers(parts, phrase)
        for part in parts {
            XCTAssertGreaterThanOrEqual(
                part.speechEnd - part.range.lowerBound, Int(LanguageRuns.shortestPart * Double(rate)))
        }
    }

    func testAllSilentSamplesStillCoverTheWholePhrase() {
        let length = LanguageRuns.shortestPart * 5
        let phrase = SpeechPhrases.Phrase(range: 0..<at(length + 0.3), speechEnd: at(length))
        assertCovers(
            LanguageRuns.parts(of: phrase, in: [Float](repeating: 0, count: at(length + 1)), rate: rate), phrase)
    }

    func testAPhraseWhoseSpeechEndsAtItsEndIsCovered() {
        let length = LanguageRuns.shortestPart * 5
        let phrase = SpeechPhrases.Phrase(range: at(2)..<at(2 + length), speechEnd: at(2 + length))
        let parts = LanguageRuns.parts(of: phrase, in: tone(2 + length, rate: rate), rate: rate)
        assertCovers(parts, phrase)
        XCTAssertTrue(parts.allSatisfy { $0.speechEnd == $0.range.upperBound })
    }

    func testTinyRatesNeverTrapAndReturnThePhrase() {
        for tiny in [0, 1, 5, 19] {
            let phrase = SpeechPhrases.Phrase(range: 0..<100, speechEnd: 90)
            XCTAssertEqual(
                LanguageRuns.parts(of: phrase, in: [Float](repeating: 0.5, count: 120), rate: tiny), [phrase],
                "rate \(tiny)")
        }
        // The smallest rate that has a step at all.
        let phrase = SpeechPhrases.Phrase(range: 0..<400, speechEnd: 380)
        assertCovers(LanguageRuns.parts(of: phrase, in: [Float](repeating: 0.5, count: 420), rate: 20), phrase)
    }

    func testPartsOfRandomPhrasesAlwaysCoverThemExactly() {
        checkRandomParts(rounds: 10, seed: 1234)
    }
}

/// The same property over more phrases.
final class LanguageRunsSlowTests: XCTestCase {
    func testPartsOfManyRandomPhrasesAlwaysCoverThemExactly() {
        checkRandomParts(rounds: 150, seed: 4321)
    }
}

extension XCTestCase {
    func assertCovers(
        _ parts: [SpeechPhrases.Phrase], _ phrase: SpeechPhrases.Phrase, _ note: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(parts.isEmpty, note, file: file, line: line)
        XCTAssertEqual(parts.first?.range.lowerBound, phrase.range.lowerBound, note, file: file, line: line)
        XCTAssertEqual(parts.last?.range.upperBound, phrase.range.upperBound, note, file: file, line: line)
        XCTAssertEqual(
            parts.last?.speechEnd, phrase.speechEnd, "the lead-out stays with the last part. \(note)", file: file,
            line: line)
        for (a, b) in zip(parts, parts.dropFirst()) {
            XCTAssertEqual(a.range.upperBound, b.range.lowerBound, "gap or overlap. \(note)", file: file, line: line)
            XCTAssertEqual(
                a.speechEnd, a.range.upperBound, "only the last part has a lead-out. \(note)", file: file, line: line)
        }
        for part in parts {
            XCTAssertFalse(part.range.isEmpty, note, file: file, line: line)
            XCTAssertLessThanOrEqual(part.speechEnd, part.range.upperBound, note, file: file, line: line)
        }
    }

    func checkRandomParts(rounds: Int, seed: UInt64) {
        var rng = SeededRuns(state: seed)
        for round in 0..<rounds {
            let rate = [20, 100, 1000, 8000, 16_000].randomElement(using: &rng)!
            let lower = Int.random(in: 0...(rate * 2), using: &rng)
            let speech = Int.random(in: 1...(rate * 40), using: &rng)
            let lead = Bool.random(using: &rng) ? 0 : Int.random(in: 0...(rate / 2), using: &rng)
            let phrase = SpeechPhrases.Phrase(range: lower..<(lower + speech + lead), speechEnd: lower + speech)
            let samples = (0..<(lower + speech + lead + 10)).map { _ in Float.random(in: -0.3...0.3, using: &rng) }
            let parts = LanguageRuns.parts(of: phrase, in: samples, rate: rate)
            assertCovers(parts, phrase, "round \(round) rate \(rate)")
            if parts.count > 1 {
                for part in parts {
                    XCTAssertGreaterThanOrEqual(
                        part.speechEnd - part.range.lowerBound, Int(LanguageRuns.shortestPart * Double(rate)),
                        "round \(round)")
                }
            }
        }
    }
}
