import XCTest

@testable import MeetingCaptureCore

/// Finding from the M10 tests: speech that stopped just before the 12 s cut made the next phrase
/// start after its own end, which trapped. Fixed; a regression would crash the whole test process.
final class SpeechPhrasesCutBugTests: XCTestCase {

    func testASentenceEndingJustBeforeTheTwelveSecondCutDoesNotTrap() {
        let rate = 16_000
        let hop = rate / 10
        var samples = [Float](repeating: 0, count: 14 * rate)
        // Loud for hops 0...115, then a tail whose quietest hop (118) is two hops past the last loud one.
        for i in 0..<(116 * hop) { samples[i] = 0.3 * sin(2 * .pi * 440 * Float(i) / Float(rate)) }
        let tail: [Float] = [0.0004, 0.0003, 0, 0.0003]
        for (n, level) in tail.enumerated() {
            for i in 0..<hop { samples[(116 + n) * hop + i] = level }
        }
        let ranges = SpeechPhrases.find(in: samples, rate: rate).map(\.range)
        var last = 0
        for range in ranges {
            XCTAssertGreaterThanOrEqual(range.lowerBound, last)
            last = range.upperBound
        }
        XCTAssertFalse(ranges.isEmpty)
    }
}
