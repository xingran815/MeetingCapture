import XCTest

@testable import MeetingCaptureCore

/// M10 deep review finding: the two-language time text said "up to six times as long", but
/// Large v3 Turbo measured 4.4 to 6.5 times. One constant now serves both front ends.
final class TwoLanguageTimeTextTests: XCTestCase {

    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }

    func testDeepReviewTwoLanguageTimeTextIsMeasuredAndSharedByBothFrontEnds() throws {
        // The figure named must cover the measured 6.5 times: seven or more.
        let words = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
            "nine": 9, "ten": 10,
        ]
        let named = SpeechPin.twoLanguageTime.split(separator: " ").compactMap { words[String($0)] }
        XCTAssertEqual(named.count, 1, "the text should name exactly one figure: \(SpeechPin.twoLanguageTime)")
        XCTAssertGreaterThanOrEqual(named.first ?? 0, 7)

        // Neither front end carries its own literal; both use the constant.
        for path in ["Sources/MeetingCaptureCore/Shell.swift", "Sources/MeetingCaptureDesktop/SettingsViews.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("\\(SpeechPin.twoLanguageTime)"), "\(path) must use the shared constant")
            XCTAssertFalse(text.contains("times as long"), "\(path) has its own literal time text")
        }
    }
}
