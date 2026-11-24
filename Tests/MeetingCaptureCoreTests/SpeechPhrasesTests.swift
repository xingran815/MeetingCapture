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

    func phrases(_ samples: [Float]) -> [SpeechPhrases.Phrase] { SpeechPhrases.find(in: samples, rate: rate) }
    func phraseRanges(_ samples: [Float]) -> [Range<Int>] { phrases(samples).map(\.range) }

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


    /// Noisy layouts: fractional edges, a random noise floor, level jitter every hop, long bursts near
    /// the 12 s cut with fading tails. Checks no trap, order, bounds, no overlap, and that every hop
    /// over the threshold is covered unless its run of loud hops is under 0.3 s.
    func checkNoisyLayouts(_ seeds: ClosedRange<UInt64>, seconds: Double = 45) {
        for seed in seeds {
            var rng = Seeded(state: seed &* 7919 &+ 13)
            let count = Int(seconds * Double(rate))
            let floor = Float.random(in: 0...0.003, using: &rng)
            var audio = (0..<count).map { _ in Float.random(in: -floor...floor, using: &rng) }
            var at = Double.random(in: 0.2...2, using: &rng)
            while at < seconds - 1 {
                let long = Bool.random(using: &rng)
                let length =
                    long ? Double.random(in: 10.5...13.5, using: &rng) : Double.random(in: 0.2...5, using: &rng)
                let amp = Float.random(in: 0.02...0.5, using: &rng)
                let fade = Double.random(in: 0...1.5, using: &rng)
                let from = Int(at * Double(rate))
                let to = min(Int((at + length) * Double(rate)), count)
                var jitter: Float = 1
                for i in from..<max(from, to) {
                    if (i - from) % hop == 0 { jitter = Float.random(in: 0.4...1.6, using: &rng) }
                    let left = Double(to - i) / Double(rate)
                    let envelope = Float(min(1, left / max(fade, 0.001)))
                    audio[i] += amp * jitter * envelope * sin(2 * .pi * 300 * Float(i) / Float(rate))
                }
                at += length + Double.random(in: 0.05...3, using: &rng)
            }
            let ranges = phraseRanges(audio)
            assertWellFormed(ranges, count: count)

            let levels = stride(from: 0, through: count - hop, by: hop).map { start in
                (audio[start..<(start + hop)].reduce(Float(0)) { $0 + $1 * $1 } / Float(hop)).squareRoot()
            }
            let threshold = SpeechPhrases.threshold(for: levels)
            let flags = covered(ranges, count: count)
            var h = 0
            while h < levels.count {
                guard levels[h] > threshold else {
                    h += 1
                    continue
                }
                var end = h
                while end + 1 < levels.count, levels[end + 1] > threshold { end += 1 }
                if end - h + 1 >= 3 {
                    for hopIndex in h...end {
                        let missing = (hopIndex * hop..<(hopIndex + 1) * hop).first { !flags[$0] }
                        XCTAssertNil(missing, "seed \(seed): loud hop \(hopIndex) (run \(h)...\(end)) not covered")
                    }
                }
                h = end + 1
            }

            // Soft stretches of 1 s or more over the soft level, at least 7 hops from any loud hop, are
            // phrases too (M10 deep review M6).
            let soft = SpeechPhrases.softThreshold(for: levels)
            let loudHops = levels.indices.filter { levels[$0] > threshold }
            func awayFromLoud(_ hopIndex: Int) -> Bool { loudHops.allSatisfy { abs($0 - hopIndex) >= 7 } }
            let candidates = levels.indices.filter { levels[$0] > soft && levels[$0] <= threshold && awayFromLoud($0) }
            var group: [Int] = []
            func checkGroup() {
                if group.count >= 10 {
                    for hopIndex in group {
                        let missing = (hopIndex * hop..<(hopIndex + 1) * hop).first { !flags[$0] }
                        XCTAssertNil(
                            missing,
                            "seed \(seed): soft hop \(hopIndex) of \(group.first!)...\(group.last!) not covered")
                    }
                }
                group = []
            }
            for hopIndex in candidates {
                if let last = group.last, hopIndex != last + 1 { checkGroup() }
                group.append(hopIndex)
            }
            checkGroup()
        }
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
            let ranges = phraseRanges(audio)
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
        XCTAssertEqual(phraseRanges([Float](repeating: 0, count: sample(10))), [])
    }

    func testAnEmptyTrackAndOneShorterThanAHopHaveNoPhrases() {
        XCTAssertEqual(phraseRanges([]), [])
        XCTAssertEqual(phraseRanges([Float](repeating: 0.5, count: hop - 1)), [])
        XCTAssertEqual(phraseRanges([0.5]), [])
    }

    func testARateOfZeroIsNotACrash() {
        XCTAssertEqual(SpeechPhrases.find(in: [0.5, 0.5], rate: 0), [])
    }

    func testToneBurstsSeparatedByPausesGiveOneRangeEachWithPadding() {
        let audio = track(8, [Burst(from: 1, to: 2), Burst(from: 4, to: 5)])
        let ranges = phraseRanges(audio)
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
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2 + SpeechPhrases.pause - 0.1, to: 3.5)])
        let ranges = phraseRanges(audio)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(1.5)) && $0.contains(sample(3.4)) } ?? false)
    }

    func testAGapLongerThanThePauseSplits() {
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2 + SpeechPhrases.pause + 0.6, to: 3.9)])
        let ranges = phraseRanges(audio)
        XCTAssertEqual(ranges.count, 2, "\(ranges)")
        assertWellFormed(ranges, count: audio.count)
    }

    func testPaddingNeverOverlapsTheNeighbourWhenTheGapIsJustOverThePause() {
        let audio = track(6, [Burst(from: 1, to: 2), Burst(from: 2 + SpeechPhrases.pause + 0.1, to: 3.8)])
        assertWellFormed(phraseRanges(audio), count: audio.count)
    }

    func testPaddingIsKeptInsideTheTrackAtBothEnds() {
        let audio = track(3, [Burst(from: 0, to: 0.6), Burst(from: 2.4, to: 3)])
        let ranges = phraseRanges(audio)
        assertWellFormed(ranges, count: audio.count)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, audio.count)
    }

    // MARK: Long phrases

    func testALongPhraseIsCutAtTheQuietestPlaceInItsLastThreeSeconds() {
        // 30 s of speech with one soft dip at 10.0 to 10.3 s, inside the last 3 s of the first 12.
        let audio = track(
            30, [Burst(from: 0, to: 10), Burst(from: 10, to: 10.3, amp: 0.05), Burst(from: 10.3, to: 30)])
        let ranges = phraseRanges(audio)
        assertWellFormed(ranges, count: audio.count)
        XCTAssertGreaterThanOrEqual(ranges.count, 3, "\(ranges)")
        // No range runs past the longest phrase, and the first ends at the dip.
        for range in ranges { XCTAssertLessThanOrEqual(range.count, sample(12.5), "\(range)") }
        XCTAssertGreaterThanOrEqual(ranges[0].upperBound, sample(10) - hop)
        XCTAssertLessThanOrEqual(ranges[0].upperBound, sample(10.3) + hop)
    }

    func testACutLeavesNoGapAndNoOverlap() {
        let audio = track(30, [Burst(from: 0, to: 30)])
        let ranges = phraseRanges(audio)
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
        XCTAssertEqual(phraseRanges(audio).count, 1)
    }

    // MARK: Level reading

    func testAContinuousLoudTrackIsNotDropped() {
        // Speech from the first to the last sample: no quiet to read a threshold from.
        let audio = track(20, [Burst(from: 0, to: 20)], noise: 0)
        let flags = covered(phraseRanges(audio), count: audio.count)
        XCTAssertFalse(flags.contains(false), "part of a track that is all speech was left out")
    }

    func testAMostlySilentTrackWithALittleSpeechIsFound() {
        let audio = track(60, [Burst(from: 30, to: 31.5)])
        let ranges = phraseRanges(audio)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(30.2)) && $0.contains(sample(31.4)) } ?? false)
    }

    func testAMostlySilentTrackOfExactZerosWithASentenceIsFound() {
        var audio = [Float](repeating: 0, count: sample(120))
        for i in sample(50)..<sample(52) { audio[i] = 0.1 * sin(2 * .pi * 300 * Float(i) / Float(rate)) }
        XCTAssertEqual(phraseRanges(audio).count, 1)
    }

    func testAQuietSpeakerIsFoundNextToALoudOne() {
        let audio = track(10, [Burst(from: 1, to: 2, amp: 0.5), Burst(from: 6, to: 7, amp: 0.06)])
        XCTAssertEqual(phraseRanges(audio).count, 2)
    }

    func testAClickOfATenthOfASecondIsDroppedAndAWordIsKept() {
        let audio = track(6, [Burst(from: 1, to: 1.1, amp: 0.5), Burst(from: 3, to: 3.4)])
        let ranges = phraseRanges(audio)
        XCTAssertEqual(ranges.count, 1, "\(ranges)")
        XCTAssertTrue(ranges.first.map { $0.contains(sample(3.0)) && $0.contains(sample(3.39)) } ?? false)
        XCTAssertFalse(ranges.contains { $0.contains(sample(1.05)) })
    }

    func testTheShortestWordKeptIsThreeTenthsOfASecond() {
        XCTAssertEqual(phraseRanges(track(4, [Burst(from: 1, to: 1.3)])).count, 1)
        // A loud 0.2 s sound is a word like "ja" and is kept (M10 deep review); a soft one is a click.
        XCTAssertEqual(phraseRanges(track(4, [Burst(from: 1, to: 1.2)])).count, 1)
    }

    // MARK: threshold

    func testThresholdOfNothingIsZeroAndNeverBelowTheFloor() {
        XCTAssertEqual(SpeechPhrases.threshold(for: []), 0)
        XCTAssertEqual(SpeechPhrases.threshold(for: [Float](repeating: 0, count: 50)), 0.0005)
    }

    func testThresholdIsThreeTimesTheQuietButNoMoreThanATenthOfTheLoud() {
        // Changed with the deep review's threshold: the loud level is that of the loudest 3 s (a fifth of
        // a short track), so the loud part here is 30 of 100 hops.
        var levels = [Float](repeating: 0.01, count: 70) + [Float](repeating: 0.5, count: 30)
        XCTAssertEqual(SpeechPhrases.threshold(for: levels), 0.03, accuracy: 1e-6)
        XCTAssertEqual(SpeechPhrases.softThreshold(for: levels), 0.018, accuracy: 1e-6)
        // With no quiet at all the loud cap rules.
        levels = [Float](repeating: 0.4, count: 100)
        XCTAssertEqual(SpeechPhrases.threshold(for: levels), 0.04, accuracy: 1e-6)
        XCTAssertEqual(SpeechPhrases.softThreshold(for: levels), 0.04, accuracy: 1e-6)
    }

    func testEverySampleOfEveryWordIsCoveredOnASeededLayout() {
        checkSeededLayouts(1...1)
    }

    func testNoisyLayoutsAreWellFormedAndKeepEveryLoudRun() {
        checkNoisyLayouts(1...3)
    }
}

/// The same property over more layouts, about 4 s.
final class SpeechPhrasesSlowTests: SpeechPhrasesBase {
    func testEverySampleOfEveryWordIsCoveredOverSeveralSeededLayouts() {
        checkSeededLayouts(1...8)
    }

    func testManyNoisyLayoutsAreWellFormedAndKeepEveryLoudRun() {
        checkNoisyLayouts(1...25)
    }
}

private func assertNear(_ a: Int, _ b: Int, within accuracy: Int, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b)", file: file, line: line)
}

private struct SeededForReview: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

/// The M10 reviews' findings about cutting a track into phrases.
class SpeechPhrasesReviewBase: SpeechPhrasesBase {

    /// Dense talk at amplitude about 0.12 with about a tenth of its hops at `dip`, 20 s of a quieter
    /// speaker at 0.03 in the middle, and optionally one 0.5 s burst of 0.5 near the end.
    func denseTalkWithQuietSpeaker(seconds: Double, dip: Float, burst: Bool, seed: UInt64) -> (
        audio: [Float], quiet: Range<Int>
    ) {
        var rng = SeededForReview(state: seed)
        let hops = Int(seconds * 10)
        var audio = [Float](repeating: 0, count: hops * hop)
        let quietFrom = hops / 2
        let quietTo = quietFrom + 200
        for h in 0..<hops {
            let amp: Float
            if (quietFrom..<quietTo).contains(h) {
                amp = 0.03 * Float.random(in: 0.9...1.1, using: &rng)
            } else if Int.random(in: 0..<10, using: &rng) == 0 {
                amp = dip
            } else {
                amp = 0.12 * Float.random(in: 0.85...1.15, using: &rng)
            }
            for i in 0..<hop {
                let n = h * hop + i
                audio[n] =
                    amp * sin(2 * .pi * 300 * Float(n) / Float(rate)) + Float.random(in: -0.0005...0.0005, using: &rng)
            }
        }
        if burst {
            let at = (hops - 100) * hop
            for i in 0..<(hop * 5) { audio[at + i] = 0.5 * sin(2 * .pi * 500 * Float(i) / Float(rate)) }
        }
        return (audio, (quietFrom * hop)..<(quietTo * hop))
    }

    /// M10 deep re-check P1: a lecturer at 0.25 talking 8 s with a pause of `pause` s, `cycles` times
    /// over 0.01 noise, then a soft asker at 0.022 for 5 s. Pauses are over a tenth of the track, so
    /// the quiet level is the noise, but a quarter of the track is still speech, so the old floor
    /// rule (a tenth of the loud level, 0.0177 here) sat above the asker (about 0.017) and dropped them.
    func checkAskerAfterLecture(cycles: Int, pause: Double) {
        var bursts: [Burst] = []
        var at = 0.0
        for _ in 0..<cycles {
            bursts.append(Burst(from: at, to: at + 8, amp: 0.25))
            at += 8 + pause
        }
        bursts.append(Burst(from: at, to: at + 5, amp: 0.022))
        let audio = track(at + 5, bursts, noise: 0.01, seed: 11)
        let talk = Double(cycles) * 8
        XCTAssertGreaterThan(talk / (at + 5), 0.75, "the layout must stay mostly talk")
        let found = phraseRanges(audio)
        assertWellFormed(found, count: audio.count)
        let flags = covered(found, count: audio.count)
        let asker = sample(at)..<min(sample(at + 5), audio.count)
        let missing = asker.filter { !flags[$0] }.count
        XCTAssertEqual(missing, 0, "pause \(pause) s: \(Double(missing) / Double(rate)) s of the asker's 5 s left out")
    }

    /// M10 deep review Q1: 95 s of a loud speaker (0.3, 6 s of talk and 1.5 s of pause) and then 30 s of a
    /// soft one. Returns the share of the soft speaker's speech samples that fall inside a phrase.
    func softSpeakerShare(intervals: (Double) -> [(from: Double, to: Double, amp: Float)], noise: Float, seed: UInt64)
        -> Double
    {
        var rng = SeededForReview(state: seed)
        let total = 125.0
        var audio = (0..<sample(total)).map { _ in Float.random(in: -noise...noise, using: &rng) }
        var at = 0.0
        while at + 6 <= 95 {
            for i in sample(at)..<sample(at + 6) { audio[i] += 0.3 * sin(2 * .pi * 200 * Float(i) / Float(rate)) }
            at += 7.5
        }
        let words = intervals(95)
        for word in words {
            for i in sample(word.from)..<min(sample(word.to), audio.count) {
                audio[i] += word.amp * sin(2 * .pi * 350 * Float(i) / Float(rate))
            }
        }
        let found = phraseRanges(audio)
        assertWellFormed(found, count: audio.count)
        let flags = covered(found, count: audio.count)
        var inside = 0
        var all = 0
        for word in words {
            for i in sample(word.from)..<min(sample(word.to), audio.count) {
                all += 1
                if flags[i] { inside += 1 }
            }
        }
        return Double(inside) / Double(all)
    }

    func regularWords(word: Double, gap: Double, amp: Float) -> (Double) -> [(from: Double, to: Double, amp: Float)] {
        { start in
            var out: [(from: Double, to: Double, amp: Float)] = []
            var t = start + 1
            while t + word <= start + 30 {
                out.append((t, t + word, amp))
                t += word + gap
            }
            return out
        }
    }

    func syllables(seed: UInt64, amp: Float) -> (Double) -> [(from: Double, to: Double, amp: Float)] {
        { start in
            var rng = SeededForReview(state: seed)
            var out: [(from: Double, to: Double, amp: Float)] = []
            var t = start + 1
            while t < start + 29 {
                for _ in 0..<Int.random(in: 1...3, using: &rng) {
                    let length = Double.random(in: 0.12...0.25, using: &rng)
                    out.append((t, t + length, amp * Float.random(in: 0.6...1.4, using: &rng)))
                    t += length
                }
                t += Double.random(in: 0.15...0.5, using: &rng)
            }
            return out.filter { $0.to < start + 30 }
        }
    }

    func checkQuietSpeakerInDenseTalk(seconds: Double, dips: [Float] = [0.01, 0.02, 0.03]) {
        // M10 deep re-check N2: a floor read from dense talk's dips dropped the quieter speaker.
        for dip in dips {
            var coverage: [Double] = []
            for burst in [false, true] {
                let made = denseTalkWithQuietSpeaker(seconds: seconds, dip: dip, burst: burst, seed: 5)
                let found = phraseRanges(made.audio)
                assertWellFormed(found, count: made.audio.count)
                let flags = covered(found, count: made.audio.count)
                let seconds = Double(made.quiet.filter { flags[$0] }.count) / Double(rate)
                coverage.append(seconds)
                XCTAssertGreaterThanOrEqual(seconds, 18, "dip \(dip), burst \(burst): \(seconds) of 20 s covered")
            }
            XCTAssertEqual(
                coverage[0], coverage[1], accuracy: 1, "dip \(dip): a burst changed the coverage \(coverage)")
        }
    }

    func checkNoiseWithShortSpeech(seconds: Double) {
        // M10 deep review M5: 0.002 noise with 5 s of speech in a long recording found no pause.
        let at = seconds / 2
        let audio = track(seconds, [Burst(from: at, to: at + 5)], noise: 0.002)
        let found = phrases(audio)
        assertWellFormed(found.map(\.range), count: audio.count)
        XCTAssertEqual(found.count, 1, "\(found.map(\.range))")
        let covered = found.reduce(0) { $0 + $1.range.count }
        XCTAssertTrue(
            found.first.map { $0.range.contains(sample(at + 0.2)) && $0.range.contains(sample(at + 4.8)) } ?? false)
        XCTAssertLessThan(covered, sample(7), "only the speech and its margins")
    }
}

final class SpeechPhrasesReviewTests: SpeechPhrasesReviewBase {

    func testM5LightNoiseWithAShortSpeechInALongTrack() {
        checkNoiseWithShortSpeech(seconds: 60)
    }

    func testM6HeavyNoiseWithQuietSpeechFindsEveryPause() {
        // M10 deep review M6: noise 0.006 with speech at 0.05, 4 s of speech and 2 s of pause.
        let bursts = (0..<8).map { Burst(from: Double($0) * 6 + 1, to: Double($0) * 6 + 5, amp: 0.05) }
        let audio = track(52, bursts, noise: 0.006)
        let found = phrases(audio)
        assertWellFormed(found.map(\.range), count: audio.count)
        XCTAssertEqual(found.count, 8, "\(found.map(\.range))")
        for (n, burst) in bursts.enumerated() {
            XCTAssertTrue(
                found.contains {
                    $0.range.contains(sample(burst.from + 0.3)) && $0.range.contains(sample(burst.to - 0.3))
                }, "burst \(n)")
        }
        // The middle of each pause is outside every phrase.
        for n in 0..<7 {
            let pauseMiddle = sample(Double(n) * 6 + 6)
            XCTAssertFalse(found.contains { $0.range.contains(pauseMiddle) }, "pause \(n)")
        }
    }

    func testM6ALoudSoundOfTwoTenthsIsFoundAtEveryGridAlignment() {
        // Speech elsewhere gives the track its loud level; the sound sits in quiet.
        for step in 0..<10 {
            let from = 40 + Double(step) * 0.01
            let audio = track(60, [Burst(from: 20, to: 25), Burst(from: from, to: from + 0.2, amp: 0.5)], noise: 0.002)
            let found = phrases(audio)
            XCTAssertTrue(
                found.contains { $0.range.contains(sample(from + 0.1)) },
                "offset \(step) hundredths: \(found.map(\.range))")
            XCTAssertFalse(found.contains { $0.range.contains(sample(35)) }, "quiet stays out")
        }
    }

    func testM6ASoftSpeakerAfterALoudLecturerIsFound() {
        // The lecturer at 0.25, then a soft speaker at 0.022 over 0.01 noise.
        let audio = track(30, [Burst(from: 0, to: 10, amp: 0.25), Burst(from: 12, to: 16, amp: 0.022)], noise: 0.01)
        let found = phrases(audio)
        XCTAssertTrue(
            found.contains { $0.range.contains(sample(12.5)) && $0.range.contains(sample(15.5)) },
            "\(found.map(\.range))")
        XCTAssertFalse(found.contains { $0.range.contains(sample(25)) }, "the noise after is not speech")
    }

    func testM6ASoftPhraseJustBeforeALoudOneNeverTrimsItsOnset() {
        // The soft speaker is 0.6 s before the lecturer; the lecturer's first and last hops stay inside.
        let audio = track(
            40,
            [
                Burst(from: 5, to: 9, amp: 0.025), Burst(from: 9.6, to: 15, amp: 0.3),
                Burst(from: 20, to: 24, amp: 0.025),
            ],
            noise: 0.01)
        let found = phrases(audio)
        assertWellFormed(found.map(\.range), count: audio.count)
        XCTAssertTrue(
            found.contains { $0.range.contains(sample(9.6)) && $0.range.contains(sample(14.9)) },
            "\(found.map(\.range))")
        XCTAssertTrue(
            found.contains { $0.range.contains(sample(6)) && $0.range.contains(sample(8.5)) }, "soft one found")
        XCTAssertTrue(
            found.contains { $0.range.contains(sample(21)) && $0.range.contains(sample(23.5)) }, "soft one after")
        for pair in zip(found, found.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0.range.upperBound, pair.1.range.lowerBound)
        }
    }

    func testM10ReCheckN2AQuieterSpeakerInDenseTalkIsCoveredWithAndWithoutABurst() {
        checkQuietSpeakerInDenseTalk(seconds: 120, dips: [0.02])
    }

    func testM10ReCheckP1ASoftAskerAfterALongLectureIsCoveredShortVersion() {
        for pause in [1.0, 1.5, 2.0] { checkAskerAfterLecture(cycles: 12, pause: pause) }
    }

    func testM10Q1SoftSpeechInHalfSecondWordsIsAllInsidePhrases() {
        let share = softSpeakerShare(intervals: regularWords(word: 0.5, gap: 0.4, amp: 0.02), noise: 0.01, seed: 1)
        XCTAssertEqual(share, 1.0, accuracy: 1e-9, "\(share)")
    }

    func testM10Q1SoftSpeechInTwoTenthWordsWithShortGapsIsAllInsidePhrases() {
        let share = softSpeakerShare(intervals: regularWords(word: 0.2, gap: 0.3, amp: 0.02), noise: 0.004, seed: 2)
        XCTAssertEqual(share, 1.0, accuracy: 1e-9, "\(share)")
    }

    func testM10Q1RandomSyllablesOfASoftSpeakerAreMostlyInsidePhrases() {
        for seed in UInt64(1)...1 {
            let share = softSpeakerShare(intervals: syllables(seed: seed, amp: 0.02), noise: 0.01, seed: seed)
            XCTAssertGreaterThanOrEqual(share, 0.7, "seed \(seed): \(share)")
        }
    }

    func testM10Q1AClickStaysOutWhileSpeechIsFound() {
        let audio = track(60, [Burst(from: 20, to: 25), Burst(from: 40, to: 40.1, amp: 0.5)], noise: 0.002)
        let found = phraseRanges(audio)
        XCTAssertTrue(found.contains { $0.contains(sample(22)) })
        XCTAssertFalse(found.contains { $0.contains(sample(40.05)) }, "\(found)")
    }

    func testM10Q1APieceIsSplitAtThePauseInsideAStretch() {
        // Gaps over `pause` and under `stretchPause`: judged as one stretch, split into three.
        let gap = SpeechPhrases.pause + 0.1
        XCTAssertLessThan(gap, SpeechPhrases.stretchPause)
        let audio = track(
            8, [Burst(from: 1, to: 2), Burst(from: 2 + gap, to: 3 + gap), Burst(from: 3 + 2 * gap, to: 4 + 2 * gap)],
            noise: 0)
        XCTAssertEqual(phraseRanges(audio).count, 3)
        // Under `pause` stays one piece.
        let small = SpeechPhrases.pause - 0.1
        let close = track(6, [Burst(from: 1, to: 2), Burst(from: 2 + small, to: 3 + small)], noise: 0)
        XCTAssertEqual(phraseRanges(close).count, 1)
    }

    func testM10Q1AForcedCutStillCoversWithoutAGapAcrossShortDips() {
        // 30 s of speech with a 0.1 s dip every 2 s: no pause, so cut at the longest.
        var bursts: [Burst] = []
        var at = 0.0
        while at < 30 {
            bursts.append(Burst(from: at, to: min(at + 1.9, 30)))
            at += 2
        }
        let audio = track(30, bursts, noise: 0)
        let found = phraseRanges(audio)
        assertWellFormed(found, count: audio.count)
        XCTAssertGreaterThanOrEqual(found.count, 2)
        let flags = covered(found, count: audio.count)
        let holes = flags.indices.filter { !flags[$0] && $0 < sample(29.9) }
        XCTAssertTrue(holes.isEmpty, "a hole at \(holes.first.map { Double($0) / Double(rate) } ?? 0) s")
        for pair in zip(found, found.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.1.lowerBound - pair.0.upperBound, sample(SpeechPhrases.pause), "gap at a cut")
        }
    }

    func testM10Q3TheSecondPhraseStartsBeforeItsSpeechForGapsFromPauseUp() {
        for gap in [0.3, 0.4, 0.5] {
            let audio = track(8, [Burst(from: 1, to: 2), Burst(from: 2 + gap, to: 3 + gap)], noise: 0)
            let found = phrases(audio)
            XCTAssertEqual(found.count, 2, "gap \(gap): \(found)")
            guard found.count == 2 else { continue }
            let room = gap >= 0.4 ? 0.15 : 0.1
            XCTAssertLessThanOrEqual(found[1].range.lowerBound, sample(2 + gap) - sample(room) + 1, "gap \(gap) start")
            XCTAssertLessThanOrEqual(found[0].range.upperBound, found[1].range.lowerBound, "gap \(gap) overlap")
            XCTAssertEqual(found[0].speechEnd, sample(2), "gap \(gap): the first keeps its speech end")
            XCTAssertGreaterThanOrEqual(found[0].range.upperBound, found[0].speechEnd)
            assertWellFormed(found.map(\.range), count: audio.count)
        }
    }

    func testM6SteadyNoiseAloneNeverCrashes() {
        for noise: Float in [0.0005, 0.002, 0.01, 0.05] {
            let audio = track(30, [], noise: noise)
            assertWellFormed(phraseRanges(audio), count: audio.count)
        }
    }

    func testM7SpeechEndIsTheLastLoudHopForAPauseAndTheRangeEndForACut() {
        let audio = track(8, [Burst(from: 1, to: 2.04), Burst(from: 5, to: 6)], noise: 0)
        let found = phrases(audio)
        XCTAssertEqual(found.count, 2)
        // The last loud hop of the first is the one holding 2.0 to 2.04; its end is 2.1 s.
        XCTAssertEqual(found[0].speechEnd, sample(2.1), "\(found)")
        XCTAssertEqual(found[0].range.upperBound, sample(2.1) + sample(0.3))
        XCTAssertEqual(found[1].speechEnd, sample(6))

        let long = phrases(track(30, [Burst(from: 0, to: 30)], noise: 0))
        XCTAssertGreaterThanOrEqual(long.count, 3)
        for phrase in long.dropLast() {
            XCTAssertEqual(phrase.speechEnd, phrase.range.upperBound, "a forced cut ends where the speech goes on")
        }
        for phrase in long { XCTAssertLessThanOrEqual(phrase.speechEnd, phrase.range.upperBound) }
    }

    func testM7TheLeadOutIsClampedAtTheEndOfTheFile() {
        let audio = track(3, [Burst(from: 2.5, to: 2.9)], noise: 0)
        let found = phrases(audio)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].range.upperBound, audio.count)
        XCTAssertEqual(found[0].speechEnd, sample(2.9))
        XCTAssertLessThan(found[0].speechEnd, found[0].range.upperBound)
    }

    func testM7SpeechEndNeverPastTheRangeAtTheFileEnd() {
        let audio = track(3, [Burst(from: 2.4, to: 3)], noise: 0)
        for phrase in phrases(audio) { XCTAssertLessThanOrEqual(phrase.speechEnd, phrase.range.upperBound) }
    }
}

final class SpeechPhrasesReviewSlowTests: SpeechPhrasesReviewBase {
    func testM10Q1RandomSyllablesOfASoftSpeakerOverMoreSeeds() {
        for seed in UInt64(2)...10 {
            let share = softSpeakerShare(intervals: syllables(seed: seed, amp: 0.02), noise: 0.01, seed: seed)
            XCTAssertGreaterThanOrEqual(share, 0.7, "seed \(seed): \(share)")
        }
    }

    func testM10ReCheckP1ASoftAskerAfterThirtyLectureCycles() {
        for pause in [1.0, 1.5, 2.0] { checkAskerAfterLecture(cycles: 30, pause: pause) }
    }

    func testM10ReCheckN2AQuieterSpeakerInDenseTalkAllDipsWithAndWithoutABurst() {
        checkQuietSpeakerInDenseTalk(seconds: 120)
    }

    func testM10ReCheckN2QuieterSpeakerIn600SecondsOfDenseTalk() {
        checkQuietSpeakerInDenseTalk(seconds: 600)
    }

    func testM5LightNoiseWithFiveSecondsOfSpeechIn600Seconds() {
        checkNoiseWithShortSpeech(seconds: 600)
    }
}
