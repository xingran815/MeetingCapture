import XCTest

@testable import MeetingCaptureCore

/// A failure whose message holds a path and a sentence, which the log must never copy.
private struct LeakyError: LocalizedError {
    var errorDescription: String? { "could not open /Volumes/ana/secret-plans.txt because the purple giraffe said so" }
}

/// M10: the run log. Every folder here is the test's own temp folder; never the real log.
final class RunLogTests: XCTestCase {

    private var dir: URL!
    private var folder: URL { dir.appendingPathComponent("logs") }
    private let fixedNow = Date(timeIntervalSince1970: 2_000_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("runlog-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // A test may have made the folder unwritable.
        for item in [folder, dir] { chmod(item!.path, 0o700) }
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeLog(limit: Int = RunLog.defaultLimit) -> RunLog {
        RunLog(folder: folder, limit: limit, clock: { [fixedNow] in fixedNow })
    }

    private func lines(_ url: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n", omittingEmptySubsequences: true).map {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any], "not JSON: \($0)")
        }
    }

    private func tokenText(_ value: RunLog.Value) -> String? {
        if case .token(let text) = value { return text }
        return nil
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: Lines and modes

    func testOneJSONLinePerWriteWithTimeAndEvent() throws {
        let log = makeLog()
        log.write("job.start", ["part": .int(2), "ok": .flag(true), "model": .token("openai_whisper-small")])
        log.write("job.end", ["took": .seconds(1.26), "sure": .share(0.734)])
        let text = try String(contentsOf: log.file, encoding: .utf8)
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 2)
        XCTAssertTrue(text.hasSuffix("\n"))
        let rows = try lines(log.file)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["event"] as? String, "job.start")
        XCTAssertEqual(rows[0]["part"] as? Int, 2)
        XCTAssertEqual(rows[0]["ok"] as? Bool, true)
        XCTAssertEqual(rows[0]["model"] as? String, "openai_whisper-small")
        XCTAssertEqual(rows[1]["took"] as? Double, 1.3)
        XCTAssertEqual(rows[1]["sure"] as? Double, 0.73)
        XCTAssertEqual(rows[0]["at"] as? String, ISO8601DateFormatter().string(from: fixedNow))
    }

    func testFileIs0600AndFolderIs0700() throws {
        let log = makeLog()
        log.write("x")
        XCTAssertEqual(try mode(log.file), 0o600)
        XCTAssertEqual(try mode(folder), 0o700)
    }

    // MARK: Tokens: free text can't get in

    func testTokenKeepsPlainWordsAndTurnsAnythingElseIntoOther() {
        for plain in ["openai_whisper-small", "de", "a.b_c-9", String(repeating: "a", count: 64)] {
            XCTAssertEqual(RunLog.token(plain), plain)
        }
        for odd in [
            "has space", "a/b", "/Volumes/ana/x", "Größe", "日本語", "", String(repeating: "a", count: 65), "line\nbreak",
            "tab\there", "quote\"d", "semi;colon", "é",
        ] {
            XCTAssertEqual(RunLog.token(odd), "other", odd)
        }
    }

    func testATextValueWithWordsIsWrittenAsOtherInTheFileItself() throws {
        let log = makeLog()
        log.write("a sentence with spaces", ["model": .token("the quick brown fox"), "why": .token("/tmp/a")])
        let bytes = try String(contentsOf: log.file, encoding: .utf8)
        XCTAssertFalse(bytes.contains("quick"))
        XCTAssertFalse(bytes.contains("sentence"))
        XCTAssertFalse(bytes.contains("/tmp"))
        let row = try XCTUnwrap(lines(log.file).first)
        XCTAssertEqual(row["model"] as? String, "other")
        XCTAssertEqual(row["event"] as? String, "other")
    }

    func testRecordingNameIsLoggedOnlyForTheAppsOwnNames() {
        for ours in ["meeting_20261107_100200", "20261107_100200"] {
            XCTAssertEqual(tokenText(RunLog.recording(URL(fileURLWithPath: "/x/\(ours)"))), ours)
        }
        for theirs in [
            "standup", "meeting_20261107_1002", "meeting_20261107_100200_extra", "Ana_20261107_100200",
            "meeting_2026110_100200", "meeting_20261107_100200x", "xmeeting_20261107_100200", "",
        ] {
            XCTAssertEqual(tokenText(RunLog.recording(URL(fileURLWithPath: "/x/\(theirs)"))), "named", theirs)
        }
    }

    // MARK: Errors never carry their message

    func testErrorFieldsHoldTypeDomainAndCodeNotTheMessage() throws {
        let fields = RunLog.fields(for: LeakyError())
        XCTAssertEqual(tokenText(try XCTUnwrap(fields["error"])), "LeakyError")
        XCTAssertNotNil(fields["domain"])
        XCTAssertNotNil(fields["code"])
        let log = makeLog()
        log.write("failed", fields)
        let ns = NSError(
            domain: "my domain with spaces", code: 7,
            userInfo: [NSLocalizedDescriptionKey: "reading /Volumes/ana/secret-plans.txt failed, purple giraffe"])
        log.write("failed2", RunLog.fields(for: ns))
        let bytes = try String(contentsOf: log.file, encoding: .utf8)
        for leak in ["secret", "giraffe", "/Volumes", "purple", "ana", "could not open", "reading"] {
            XCTAssertFalse(bytes.contains(leak), "\(leak) in:\n\(bytes)")
        }
        let rows = try lines(log.file)
        XCTAssertEqual(rows[1]["domain"] as? String, "other")
        XCTAssertEqual(rows[1]["code"] as? Int, 7)
    }

    // MARK: Numbers

    func testNaNAndInfinityDoNotCostTheLine() throws {
        let log = makeLog()
        log.write(
            "numbers",
            [
                "a": .seconds(.nan), "b": .seconds(.infinity), "c": .share(-.infinity), "d": .share(.nan),
                "e": .seconds(2.04),
            ])
        log.write("after")
        let rows = try lines(log.file)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["a"] as? Double, -1)
        XCTAssertEqual(rows[0]["b"] as? Double, -1)
        XCTAssertEqual(rows[0]["c"] as? Double, -1)
        XCTAssertEqual(rows[0]["d"] as? Double, -1)
        XCTAssertEqual(rows[0]["e"] as? Double, 2.0)
    }

    // MARK: Rotation

    func testPastTheLimitTheFileBecomesTheOldOneAndANewOneContinues() throws {
        let log = makeLog(limit: 400)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("OLDER GENERATION\n".utf8).write(to: folder.appendingPathComponent(RunLog.oldFileName))
        let older = folder.appendingPathComponent(RunLog.oldFileName)
        func rotated() -> Bool { (try? String(contentsOf: older, encoding: .utf8))?.contains("OLDER") == false }
        var written = 0
        while !rotated() && written < 100 {
            log.write("fill", ["n": .int(written)])
            written += 1
        }
        XCTAssertTrue(rotated(), "never rotated")
        let old = folder.appendingPathComponent(RunLog.oldFileName)
        let oldRows = try lines(old)
        XCTAssertEqual(oldRows.count, written, "the rotated file holds every line so far")
        XCTAssertFalse(try String(contentsOf: old, encoding: .utf8).contains("OLDER"), "the one before is replaced")
        XCTAssertGreaterThan(try Data(contentsOf: old).count, 400)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.file.path), "turned over, not yet recreated")

        log.write("continues")
        let fresh = try lines(log.file)
        XCTAssertEqual(fresh.count, 1)
        XCTAssertEqual(fresh.first?["event"] as? String, "continues")
        XCTAssertEqual(try mode(log.file), 0o600)
    }

    func testBelowTheLimitNothingRotates() throws {
        let log = makeLog()
        for n in 0..<20 { log.write("fill", ["n": .int(n)]) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RunLog.oldFileName).path))
        XCTAssertEqual(try lines(log.file).count, 20)
    }

    // MARK: Hostile or broken places

    func testItWontWriteThroughALinkInPlaceOfTheFile() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("elsewhere.txt")
        try Data("untouched".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent(RunLog.fileName), withDestinationURL: target)
        makeLog().write("x", ["a": .int(1)])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "untouched")
    }

    func testADanglingLinkIsNotFollowedEither() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("not-made.txt")
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent(RunLog.fileName), withDestinationURL: target)
        makeLog().write("x")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testAnUnwritableFolderNeverThrowsOrCrashes() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chmod(folder.path, 0o500)
        makeLog().write("x", ["a": .int(1)])
        chmod(folder.path, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RunLog.fileName).path))
    }

    func testAFolderThatIsAFileNeverThrows() throws {
        try Data("a file".utf8).write(to: folder)
        makeLog().write("x")
        XCTAssertEqual(try String(contentsOf: folder, encoding: .utf8), "a file")
    }

    func testStandardIsNilInsideATestProcess() {
        XCTAssertNil(RunLog.standard)
    }

    func testDefaultFolderIsUnderTheHomeNotAnythingElse() {
        XCTAssertTrue(RunLog.defaultFolder.path.hasSuffix("Library/Logs/MeetingCapture"))
    }

    // MARK: Concurrency

    func testConcurrentWritersNeverInterleaveALine() throws {
        let log = makeLog()
        let writers = 8
        let each = 60
        DispatchQueue.concurrentPerform(iterations: writers) { writer in
            // Two independent RunLog values, as the app and the terminal would have.
            let mine = RunLog(folder: folder, clock: { Date(timeIntervalSince1970: 2_000_000_000) })
            for n in 0..<each {
                mine.write(
                    "event", ["writer": .int(writer), "n": .int(n), "pad": .token(String(repeating: "x", count: 60))])
            }
        }
        let rows = try lines(log.file)
        XCTAssertEqual(rows.count, writers * each)
        let pairs = Set(rows.map { "\($0["writer"] as? Int ?? -1)-\($0["n"] as? Int ?? -1)" })
        XCTAssertEqual(pairs.count, writers * each, "every write is there once")
    }
}
