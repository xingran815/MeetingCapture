import XCTest

@testable import MeetingCaptureCore

/// A small seeded generator, so a layout that fails can be made again.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

/// M10: cutting a track at its pauses. All audio here is synthesized at 16 kHz.
class SpeechPhrasesBase: XCTestCase {

    let rate = 16_000
    var hop: Int { rate / 10 }

    struct Burst {
        var from: Double
        var to: Double
        var amp: Float = 0.3
    }

    /// A 440 Hz tone for each burst over `noise` (uniform, seeded), `seconds` long.
    func track(_ seconds: Double, _ bursts: [Burst], noise: Float = 0.001, seed: UInt64 = 7) -> [Float] {
        var rng = Seeded(state: seed)
        var out = (0..<Int(seconds * Double(rate))).map { _ in Float.random(in: -noise...noise, using: &rng) }
        for burst in bursts {
            let start = Int(burst.from * Double(rate))
            let end = min(Int(burst.to * Double(rate)), out.count)
            for i in start..<end { out[i] += burst.amp * sin(2 * .pi * 440 * Float(i) / Float(rate)) }
        }
        return out
    }

    func sample(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    /// Ordered, not overlapping, in bounds, never empty.
    func assertWellFormed(_ ranges: [Range<Int>], count: Int, file: StaticString = #filePath, line: UInt = #line) {
        var last = 0
        for range in ranges {
            XCTAssertFalse(range.isEmpty, "empty range", file: file, line: line)
            XCTAssertGreaterThanOrEqual(
                range.lowerBound, last, "overlap or disorder: \(ranges)", file: file, line: line)
            XCTAssertLessThanOrEqual(range.upperBound, count, "out of bounds", file: file, line: line)
            XCTAssertGreaterThanOrEqual(range.lowerBound, 0, file: file, line: line)
            last = range.upperBound
        }
    }

    func covered(_ ranges: [Range<Int>], count: Int) -> [Bool] {
        var flags = [Bool](repeating: false, count: count)
        for range in ranges { for i in range { flags[i] = true } }
        return flags
    }


    func checkSeededLayouts(_ seeds: ClosedRange<UInt64>) {
        for seed in seeds {
            var rng = Seeded(state: seed &* 977)
            var bursts: [Burst] = []
            // Whole tenths of a second and a silent floor; SpeechPhrasesCutBugTests covers a tail that is not.
            func tenths(_ low: Int, _ high: Int) -> Double { Double(Int.random(in: low...high, using: &rng)) / 10 }
            var at = tenths(3, 20)
            while at < 70 {
                let length = tenths(5, 140)
                bursts.append(Burst(from: at, to: at + length, amp: Float.random(in: 0.1...0.5, using: &rng)))
                at += length + tenths(3, 60)
            }
            let seconds = (bursts.last?.to ?? 10) + 3
            let audio = track(seconds, bursts, noise: 0, seed: seed)
            let ranges = SpeechPhrases.find(in: audio, rate: rate)
            assertWellFormed(ranges, count: audio.count)
            let flags = covered(ranges, count: audio.count)
            for range in ranges { XCTAssertLessThanOrEqual(range.count, sample(12.5), "seed \(seed): \(range)") }
            for (n, burst) in bursts.enumerated() {
                // Not the outer tenth of a second, where a partly filled level window may sit under the threshold.
                let from = Int((burst.from + 0.1) * Double(rate))
                let to = min(Int((burst.to - 0.1) * Double(rate)), audio.count)
                guard from < to else { continue }
                let missing = (from..<to).first { !flags[$0] }
                XCTAssertNil(
                    missing,
                    "seed \(seed), burst \(n) (\(burst.from)–\(burst.to) s): sample \(missing ?? 0) not covered")
            }
        }
    }
}

final class SpeechPhrasesTests: SpeechPhrasesBase {

    // MARK: Basics

    func testSilenceHasNoPhrases() {
        XCTAssertEqual(SpeechPhrases.find(in: [Float](repeating: 0, count: sample(10)), rate: rate), [])
    }

    func testAnEmptyTrackAndOneShorterThanAHopHaveNoPhrases() {
        XCTAssertEqual(SpeechPhrases.find(in: [], rate: rate), [])
        XCTAssertEqual(SpeechPhrases.find(in: [Float](repeating: 0.5, count: hop - 1), rate: rate), [])
        XCTAssertEqual(SpeechPhrases.find(in: [0.5], rate: rate), [])
    }

    func testARateOfZeroIsNotACrash() {
        XCTAssertEqual(SpeechPhrases.find(in: [0.5, 0.5], rate: 0), [])
    }

    func testToneBurstsSeparatedByPausesGiveOneRangeEachWithPadding() {
        let audio = track(8, [Burst(from: 1, to: 2), Burst(from: 4, to: 5)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        XCTAssertEqual(ranges.count, 2, "\(ranges)")
        assertWellFormed(ranges, count: audio.count)
        guard ranges.count == 2 else { return }
        // 0.2 s before and 0.3 s after, give or take a hop at the edges.
        assertNear(ranges[0].lowerBound, sample(1) - sample(0.2), within: hop)
        assertNear(ranges[0].upperBound, sample(2) + sample(0.3), within: hop)
        assertNear(ranges[1].lowerBound, sample(4) - sample(0.2), within: hop)
        assertNear(ranges[1].upperBound, sample(5) + sample(0.3), within: hop)
        XCTAssertLessThan(ranges[0].lowerBound, sample(1))
        XCTAssertGreaterThan(ranges[0].upperBound, sample(2))
    }

    func testAGapShorterThanThePauseDoesNotSplit() {
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2.5, to: 3.5)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(1.5)) && $0.contains(sample(3.4)) } ?? false)
    }

    func testAGapLongerThanThePauseSplits() {
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2.9, to: 3.9)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        XCTAssertEqual(ranges.count, 2, "\(ranges)")
        assertWellFormed(ranges, count: audio.count)
    }

    func testPaddingNeverOverlapsTheNeighbourWhenTheGapIsJustOverThePause() {
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2.8, to: 3.8)])
        assertWellFormed(SpeechPhrases.find(in: audio, rate: rate), count: audio.count)
    }

    func testPaddingIsKeptInsideTheTrackAtBothEnds() {
        let audio = track(3, [Burst(from: 0, to: 0.6), Burst(from: 2.4, to: 3)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        assertWellFormed(ranges, count: audio.count)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, audio.count)
    }

    // MARK: Long phrases

    func testALongPhraseIsCutAtTheQuietestPlaceInItsLastThreeSeconds() {
        // 30 s of speech with one soft dip at 10.0 to 10.3 s, inside the last 3 s of the first 12.
        let audio = track(
            30, [Burst(from: 0, to: 10), Burst(from: 10, to: 10.3, amp: 0.05), Burst(from: 10.3, to: 30)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        assertWellFormed(ranges, count: audio.count)
        XCTAssertGreaterThanOrEqual(ranges.count, 3, "\(ranges)")
        // No range runs past the longest phrase, and the first ends at the dip.
        for range in ranges { XCTAssertLessThanOrEqual(range.count, sample(12.5), "\(range)") }
        XCTAssertGreaterThanOrEqual(ranges[0].upperBound, sample(10) - hop)
        XCTAssertLessThanOrEqual(ranges[0].upperBound, sample(10.3) + hop)
    }

    func testACutLeavesNoGapAndNoOverlap() {
        let audio = track(30, [Burst(from: 0, to: 30)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        assertWellFormed(ranges, count: audio.count)
        XCTAssertGreaterThanOrEqual(ranges.count, 3)
        for pair in zip(ranges, ranges.dropFirst()) {
            XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound, "a gap or overlap at the cut")
        }
        // The first cut is in the last three seconds of the first twelve.
        XCTAssertGreaterThanOrEqual(ranges[0].upperBound, sample(9) - hop)
        XCTAssertLessThanOrEqual(ranges[0].upperBound, sample(12) + hop)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, audio.count)
    }

    func testAPhraseJustUnderTheLongestIsNotCut() {
        let audio = track(14, [Burst(from: 1, to: 12)])
        XCTAssertEqual(SpeechPhrases.find(in: audio, rate: rate).count, 1)
    }

    // MARK: Level reading

    func testAContinuousLoudTrackIsNotDropped() {
        // Speech from the first to the last sample: no quiet to read a threshold from.
        let audio = track(20, [Burst(from: 0, to: 20)], noise: 0)
        let flags = covered(SpeechPhrases.find(in: audio, rate: rate), count: audio.count)
        XCTAssertFalse(flags.contains(false), "part of a track that is all speech was left out")
    }

    func testAMostlySilentTrackWithALittleSpeechIsFound() {
        let audio = track(60, [Burst(from: 30, to: 31.5)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(30.2)) && $0.contains(sample(31.4)) } ?? false)
    }

    func testAMostlySilentTrackOfExactZerosWithASentenceIsFound() {
        var audio = [Float](repeating: 0, count: sample(120))
        for i in sample(50)..<sample(52) { audio[i] = 0.1 * sin(2 * .pi * 300 * Float(i) / Float(rate)) }
        XCTAssertEqual(SpeechPhrases.find(in: audio, rate: rate).count, 1)
    }

    func testAQuietSpeakerIsFoundNextToALoudOne() {
        let audio = track(10, [Burst(from: 1, to: 2, amp: 0.5), Burst(from: 6, to: 7, amp: 0.06)])
        XCTAssertEqual(SpeechPhrases.find(in: audio, rate: rate).count, 2)
    }

    func testAClickOfATenthOfASecondIsDroppedAndAWordIsKept() {
        let audio = track(6, [Burst(from: 1, to: 1.1, amp: 0.5), Burst(from: 3, to: 3.4)])
        let ranges = SpeechPhrases.find(in: audio, rate: rate)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(3.0)) && $0.contains(sample(3.39)) } ?? false)
        XCTAssertFalse(ranges.contains { $0.contains(sample(1.05)) })
    }

    func testTheShortestWordKeptIsThreeTenthsOfASecond() {
        XCTAssertEqual(SpeechPhrases.find(in: track(4, [Burst(from: 1, to: 1.3)]), rate: rate).count, 1)
        XCTAssertEqual(SpeechPhrases.find(in: track(4, [Burst(from: 1, to: 1.2)]), rate: rate).count, 0)
    }

    // MARK: threshold

    func testThresholdOfNothingIsZeroAndNeverBelowTheFloor() {
        XCTAssertEqual(SpeechPhrases.threshold(for: []), 0)
        XCTAssertEqual(SpeechPhrases.threshold(for: [Float](repeating: 0, count: 50)), 0.0005)
    }

    func testThresholdIsThreeTimesTheQuietButNoMoreThanATenthOfTheLoud() {
        var levels = [Float](repeating: 0.01, count: 90) + [Float](repeating: 0.5, count: 10)
        XCTAssertEqual(SpeechPhrases.threshold(for: levels), 0.03, accuracy: 1e-6)
        // With no quiet at all the loud cap rules.
        levels = [Float](repeating: 0.4, count: 100)
        XCTAssertEqual(SpeechPhrases.threshold(for: levels), 0.04, accuracy: 1e-6)
    }

    func testEverySampleOfEveryWordIsCoveredOnASeededLayout() {
        checkSeededLayouts(1...1)
    }
}

/// The same property over more layouts, about 4 s.
final class SpeechPhrasesSlowTests: SpeechPhrasesBase {
    func testEverySampleOfEveryWordIsCoveredOverSeveralSeededLayouts() {
        checkSeededLayouts(1...8)
    }
}

private func assertNear(_ a: Int, _ b: Int, within accuracy: Int, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b)", file: file, line: line)
}
