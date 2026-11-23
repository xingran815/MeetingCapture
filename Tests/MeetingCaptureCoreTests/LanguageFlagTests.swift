import XCTest

@testable import MeetingCaptureCore

/// M10: `--language` with a bad value stops before anything is captured. Runs the built binary in a throwaway home.
final class LanguageFlagTests: XCTestCase {

    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("MeetingCaptureCLI")
    }

    private func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("MeetingCaptureCLI isn't built beside the tests: \(binary.path)")
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("langflag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let p = Process()
        p.executableURL = binary
        p.arguments = arguments
        p.currentDirectoryURL = home
        p.environment = [
            "PATH": "/usr/bin:/bin", "HOME": home.path, "MEETINGCAPTURE_E2E": "1", "MEETINGCAPTURE_HOME": home.path,
            "TMPDIR": home.path + "/",
        ]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let killer = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        // Nothing may have been recorded or written.
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        XCTAssertFalse(leftovers.contains { $0.hasSuffix(".wav") || $0.hasSuffix(".m4a") }, "\(leftovers)")
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testAnUnknownLanguageExitsWithTwoAndAMessage() throws {
        let result = try run(["--language", "klingon"])
        XCTAssertEqual(result.status, 2, result.output)
        XCTAssertTrue(result.output.contains("--language"), result.output)
        XCTAssertTrue(result.output.contains("klingon"), result.output)
    }

    func testThreeLanguagesAndABadSecondOneAreRefusedToo() throws {
        XCTAssertEqual(try run(["--language", "de,tr,fr"]).status, 2)
        XCTAssertEqual(try run(["--language", "de,xx"]).status, 2)
        XCTAssertEqual(try run(["--language", "de,"]).status, 2)
    }

    func testHelpDescribesTwoLanguages() throws {
        let result = try run(["--help"])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("de,tr"), result.output)
    }
}
