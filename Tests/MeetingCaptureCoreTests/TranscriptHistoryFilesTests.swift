import XCTest

@testable import MeetingCaptureCore

/// M10: the kept transcripts are part of a recording for Move to Trash and for new names, and never for retention.
final class TranscriptHistoryFilesTests: NotebookTestCase {

    private func recorder() -> (Notebook.Remover, () -> [String]) {
        var moved: [String] = []
        let remover: Notebook.Remover = { u in
            moved.append(u.lastPathComponent)
            try FileManager.default.removeItem(at: u)
        }
        return (remover, { moved })
    }

    func testThePlanIncludesTheRecordingsOwnKeptTranscripts() throws {
        try makeFullRecording()
        for n in [1, 2, 9] { try touch(recName + ".previous-\(n).txt", contents: Data("old".utf8)) }
        let names = try Notebook.trashPlan(base: base).files.map(\.lastPathComponent)
        for n in [1, 2, 9] { XCTAssertTrue(names.contains(recName + ".previous-\(n).txt"), "\(names)") }
        XCTAssertEqual(names.last, recName + ".mcmeta.json", "sidecar still last")
    }

    func testMovingToTheTrashTakesThemAndLeavesLookAlikes() throws {
        try makeFullRecording()
        try touch(recName + ".previous-1.txt", contents: Data("old".utf8))
        let keep = [
            recName + "_2.previous-1.txt", recName + ".previous-10.txt", recName + ".previous-1.txt.bak",
            recName + ".previous-0.txt", recName + ".previous-.txt", recName + "x.previous-1.txt",
            "meeting_other.previous-1.txt",
        ]
        for name in keep { try touch(name, contents: Data("keep".utf8)) }
        let (remover, moved) = recorder()
        _ = try Notebook.trash(base: base, remover: remover)
        XCTAssertTrue(moved().contains(recName + ".previous-1.txt"))
        XCTAssertFalse(exists(recName + ".previous-1.txt"))
        for name in keep { XCTAssertTrue(exists(name), "\(name) must survive") }
        XCTAssertEqual(moved().last, recName + ".mcmeta.json")
    }

    func testANewRecordingCannotTakeANameWhoseKeptTranscriptIsStillThere() throws {
        try touch("standup.previous-1.txt")
        XCTAssertNotNil(RecordingFiles.conflict(forNewRecordingAt: url("standup")))
        XCTAssertTrue(
            RecordingFiles.conflict(forNewRecordingAt: url("standup"))?.contains("standup.previous-1.txt") ?? false)
        try touch("other.previous-9.txt")
        XCTAssertNotNil(RecordingFiles.conflict(forNewRecordingAt: url("other")))
    }

    func testOnlyTheExactSlotNamesBlockANewName() throws {
        for name in ["talk.previous-10.txt", "talk.previous-0.txt", "talk.previous-1.txt.bak", "talk2.previous-1.txt"] {
            try touch(name)
        }
        XCTAssertNil(RecordingFiles.conflict(forNewRecordingAt: url("talk")))
    }

    func testRetentionNeverDeletesKeptTranscripts() throws {
        try touch("m.m4a")
        try touch("m.txt", contents: Data("t".utf8))
        for n in 1...3 { try touch("m.previous-\(n).txt", contents: Data("t".utf8)) }
        try saveSidecar("m", transcribed(ageDays: 400, files: ["m.m4a"]))
        let deleted = AudioRetention.clean(in: dir, days: 1, now: now).map(\.lastPathComponent)
        XCTAssertEqual(deleted, ["m.m4a"])
        for n in 1...3 { XCTAssertTrue(exists("m.previous-\(n).txt")) }
        XCTAssertTrue(exists("m.txt"))
    }
}
