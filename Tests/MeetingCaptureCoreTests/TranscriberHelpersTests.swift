import XCTest

@testable import MeetingCaptureCore

/// M10: the pure helpers inside Transcriber. No model is loaded.
final class TranscriberHelpersTests: XCTestCase {

    /// Zeros with loud stretches: (range, amplitude).
    private func samples(_ count: Int, bursts: [(Range<Int>, Float)]) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for (range, amp) in bursts { for i in range { out[i] = amp } }
        return out
    }

    // MARK: loudestWindows

    func testLoudestWindowsAreLoudestFirstAndDoNotOverlap() {
        let audio = samples(1000, bursts: [(100..<200, 1), (600..<700, 0.5)])
        let windows = Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3)
        XCTAssertEqual(windows, [100..<200, 600..<700])
        for (i, a) in windows.enumerated() { for b in windows[(i + 1)...] { XCTAssertFalse(a.overlaps(b)) } }
    }

    func testAQuietWindowUnderATenthOfTheLoudestEnergyIsLeftOut() {
        // 0.1 amplitude over the same length has 1/100 of the energy.
        let audio = samples(1000, bursts: [(100..<200, 1), (700..<800, 0.1)])
        XCTAssertEqual(Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3), [100..<200])
    }

    func testAWindowAtJustOverATenthIsKept() {
        // amplitude 0.4 gives 0.16 of the energy.
        let audio = samples(1000, bursts: [(100..<200, 1), (700..<800, 0.4)])
        XCTAssertEqual(Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3).count, 2)
    }

    func testOneLongLoudStretchGivesWindowsThatStillDoNotOverlap() {
        let audio = samples(1000, bursts: [(100..<400, 1)])
        let windows = Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3)
        XCTAssertEqual(windows.count, 3)
        for (i, a) in windows.enumerated() { for b in windows[(i + 1)...] { XCTAssertFalse(a.overlaps(b)) } }
        XCTAssertEqual(Set(windows), [100..<200, 200..<300, 300..<400])
    }

    func testCountCapsTheWindows() {
        let audio = samples(2000, bursts: [(100..<200, 1), (600..<700, 1), (1100..<1200, 1)])
        XCTAssertEqual(Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 2).count, 2)
    }

    func testAudioShorterThanAWindowGivesAllOfItOnce() {
        let audio = samples(50, bursts: [(0..<50, 0.5)])
        XCTAssertEqual(Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3), [0..<50])
    }

    func testAllSilenceGivesTheStartOnly() {
        let audio = [Float](repeating: 0, count: 1000)
        XCTAssertEqual(Transcriber.loudestWindows(in: audio, length: 100, step: 10, count: 3), [0..<100])
    }

    func testNoAudioGivesNoWindows() {
        XCTAssertEqual(Transcriber.loudestWindows(in: [], length: 100, step: 10, count: 3), [])
    }

    func testLoudestWindowFirstWinsATie() {
        let audio = samples(1000, bursts: [(100..<200, 1), (600..<700, 1)])
        XCTAssertEqual(Transcriber.loudestWindow(in: audio, length: 100, step: 10), 100..<200)
    }

    // MARK: clip

    func testClipDropsWhatStartsAtOrAfterTheEndAndClampsTheRest() {
        let kept = Transcriber.Segment(
            start: 4, end: 6, text: "kept",
            words: [
                Transcriber.Word(start: 4.0, end: 4.5, text: "a"), Transcriber.Word(start: 4.5, end: 5.5, text: "b"),
                Transcriber.Word(start: 5.2, end: 5.8, text: "c"),
            ])
        let atEnd = Transcriber.Segment(start: 5, end: 7, text: "starts at the end")
        let after = Transcriber.Segment(start: 6, end: 7, text: "after")
        let early = Transcriber.Segment(start: 0, end: 2, text: "early")
        let clipped = Transcriber.clip([early, kept, atEnd, after], to: 5)
        XCTAssertEqual(clipped.map(\.text), ["early", "kept"])
        XCTAssertEqual(clipped[0].end, 2, "what already ends before is untouched")
        XCTAssertEqual(clipped[1].start, 4)
        XCTAssertEqual(clipped[1].end, 5)
        XCTAssertEqual(clipped[1].words.map(\.start), [4.0, 4.5, 5.0])
        XCTAssertEqual(clipped[1].words.map(\.end), [4.5, 5.0, 5.0])
    }

    func testClipOfNothingIsNothing() {
        XCTAssertEqual(Transcriber.clip([], to: 5).count, 0)
    }

    // MARK: guard and text

    func testTheRepeatGuardIsWhispersOwn() {
        XCTAssertEqual(Transcriber.repeatGuard, 2.4)
    }

    func testSpecialTokensAreStrippedFromText() {
        XCTAssertEqual(Transcriber.cleanSegmentText("<|startoftranscript|><|en|> hello <|3.20|>"), "hello")
    }

    // MARK: clip time (M10 deep review Q2)

    private func phrase(_ from: Double, _ to: Double, speech: Double, rate: Int = 16_000) -> SpeechPhrases.Phrase {
        SpeechPhrases.Phrase(
            range: Int(from * Double(rate))..<Int(to * Double(rate)), speechEnd: Int(speech * Double(rate)))
    }

    func testM10Q2APhraseOverTwoSecondsClipsItsLeadOutPlusHalfASecond() {
        XCTAssertEqual(Transcriber.clipTime(for: phrase(1, 4.3, speech: 4.0), rate: 16_000), 0.8, accuracy: 1e-5)
        XCTAssertEqual(Transcriber.clipTime(for: phrase(0, 3, speech: 3), rate: 16_000), 0.5, accuracy: 1e-5)
    }

    func testM10Q2AShorterPhraseClipsExactlyItsLeadOutAndLessThanItsLength() {
        for (to, speech) in [(1.5, 1.2), (2.0, 1.7), (0.8, 0.5), (1.0, 1.0)] {
            let p = phrase(0, to, speech: speech)
            let clip = Transcriber.clipTime(for: p, rate: 16_000)
            XCTAssertEqual(clip, Float(to - speech), accuracy: 1e-5, "\(to)")
            XCTAssertLessThan(clip, Float(to), "less than its own length")
        }
    }

    func testM10Q2APartWithNoLeadOutOverTwoSecondsClipsHalfASecond() {
        XCTAssertEqual(Transcriber.clipTime(for: phrase(2, 6, speech: 6), rate: 16_000), 0.5, accuracy: 1e-5)
    }

    func testM10Q2ARateOfZeroClipsNothing() {
        XCTAssertEqual(Transcriber.clipTime(for: phrase(0, 5, speech: 4), rate: 0), 0)
        XCTAssertEqual(Transcriber.clipTime(for: phrase(0, 5, speech: 4), rate: -1), 0)
    }
}
