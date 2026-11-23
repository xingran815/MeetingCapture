import XCTest

@testable import MeetingCaptureCore

/// M10: a re-run keeps the transcript it replaces, and records what it was made with.
final class TranscriptHistoryTests: AudioTestCase {

    private var base: URL { url("m") }

    private func text(_ name: String) throws -> String { try String(contentsOf: url(name), encoding: .utf8) }

    private func write(_ name: String, _ content: String) throws {
        try content.write(to: url(name), atomically: true, encoding: .utf8)
    }

    private func transcript(
        _ line: String, with: RecordingSidecar.TranscribedWith? = nil, leftOut: [String] = []
    ) -> RecordingPipeline.Transcript {
        RecordingPipeline.Transcript(
            segments: [LabelledSegment(start: 1, end: 2, speaker: "You", text: line)], notes: [], leftOutLines: leftOut,
            transcribedWith: with)
    }

    // MARK: keep

    func testTheEarlierTextIsKeptInTheFirstFreeSlot() throws {
        try write("m.txt", "first version\n")
        let kept = try TranscriptHistory.keep(base: base, replacedBy: "second version\n")
        XCTAssertEqual(kept?.lastPathComponent, "m.previous-1.txt")
        XCTAssertEqual(try text("m.previous-1.txt"), "first version\n")
        XCTAssertEqual(try text("m.txt"), "first version\n", "keep itself doesn't replace")

        try write("m.txt", "second version\n")
        let again = try TranscriptHistory.keep(base: base, replacedBy: "third version\n")
        XCTAssertEqual(again?.lastPathComponent, "m.previous-2.txt")
        XCTAssertEqual(try text("m.previous-1.txt"), "first version\n")
        XCTAssertEqual(try text("m.previous-2.txt"), "second version\n")
    }

    func testAGapInTheSlotsIsFilledFirst() throws {
        try write("m.txt", "now\n")
        try write("m.previous-1.txt", "one\n")
        try write("m.previous-3.txt", "three\n")
        XCTAssertEqual(
            try TranscriptHistory.keep(base: base, replacedBy: "new\n")?.lastPathComponent, "m.previous-2.txt")
    }

    func testTheSameTextAnEmptyOneOrNoneKeepsNothing() throws {
        XCTAssertNil(try TranscriptHistory.keep(base: base, replacedBy: "x\n"), "no transcript yet")
        try write("m.txt", "same\n")
        XCTAssertNil(try TranscriptHistory.keep(base: base, replacedBy: "same\n"))
        try write("m.txt", "")
        XCTAssertNil(try TranscriptHistory.keep(base: base, replacedBy: "new\n"))
        XCTAssertFalse(exists("m.previous-1.txt"))
    }

    func testWhenAllNineAreTakenTheNinthIsReplacedAndTheFirstEightStay() throws {
        for n in 1...9 { try write("m.previous-\(n).txt", "slot \(n)\n") }
        try write("m.txt", "latest\n")
        let kept = try TranscriptHistory.keep(base: base, replacedBy: "newer\n")
        XCTAssertEqual(kept?.lastPathComponent, "m.previous-9.txt")
        XCTAssertEqual(try text("m.previous-9.txt"), "latest\n")
        for n in 1...8 { XCTAssertEqual(try text("m.previous-\(n).txt"), "slot \(n)\n", "slot \(n)") }
        XCTAssertFalse(exists("m.previous-10.txt"))
    }

    func testADanglingLinkInASlotIsNotFollowed() throws {
        let target = url("elsewhere.txt")
        try FileManager.default.createSymbolicLink(at: url("m.previous-1.txt"), withDestinationURL: target)
        try write("m.txt", "old\n")
        let kept = try TranscriptHistory.keep(base: base, replacedBy: "new\n")
        XCTAssertEqual(kept?.lastPathComponent, "m.previous-2.txt", "the link's slot counts as taken")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "nothing was written through the link")
        XCTAssertEqual(try text("m.previous-2.txt"), "old\n")
    }

    func testALinkToARealFileIsNotWrittenThroughEither() throws {
        try write("precious.txt", "mine\n")
        try FileManager.default.createSymbolicLink(at: url("m.previous-1.txt"), withDestinationURL: url("precious.txt"))
        try write("m.txt", "old\n")
        _ = try TranscriptHistory.keep(base: base, replacedBy: "new\n")
        XCTAssertEqual(try text("precious.txt"), "mine\n")
    }

    func testNineSlotNamesAreFixed() {
        XCTAssertEqual(TranscriptHistory.suffixes.count, 9)
        XCTAssertEqual(TranscriptHistory.suffixes.first, ".previous-1.txt")
        XCTAssertEqual(TranscriptHistory.suffixes.last, ".previous-9.txt")
    }

    // MARK: replaceTranscript

    func testReplaceKeepsTheOldTextAndWritesTheNew() throws {
        try write("m.txt", "[00:00:01] You: old words\n")
        let kept = try RecordingPipeline.replaceTranscript(base: base, with: transcript("new words"))
        XCTAssertEqual(kept?.lastPathComponent, "m.previous-1.txt")
        XCTAssertEqual(try text("m.previous-1.txt"), "[00:00:01] You: old words\n")
        XCTAssertTrue(try text("m.txt").contains("new words"))
        XCTAssertTrue(try text("m.txt").hasSuffix("\n"))
    }

    func testTheSameTranscriptAgainKeepsNothing() throws {
        let t = transcript("same")
        _ = try RecordingPipeline.replaceTranscript(base: base, with: t)
        XCTAssertNil(try RecordingPipeline.replaceTranscript(base: base, with: t))
        XCTAssertFalse(exists("m.previous-1.txt"))
    }

    func testIfKeepingFailsTheTranscriptIsNotOverwritten() throws {
        // Slots one to eight are files and the ninth is a folder with something in it, so the copy can't be made.
        for n in 1...8 { try write("m.previous-\(n).txt", "slot \(n)\n") }
        try FileManager.default.createDirectory(at: url("m.previous-9.txt"), withIntermediateDirectories: true)
        try touch("m.previous-9.txt/inside", contents: Data("x".utf8))
        try write("m.txt", "the only copy\n")
        XCTAssertThrowsError(try RecordingPipeline.replaceTranscript(base: base, with: transcript("replacement")))
        XCTAssertEqual(try text("m.txt"), "the only copy\n")
        for n in 1...8 { XCTAssertEqual(try text("m.previous-\(n).txt"), "slot \(n)\n") }
    }

    // MARK: sidecar

    private let with = RecordingSidecar.TranscribedWith(
        model: "openai_whisper-small", languages: ["de", "tr"], at: Date(timeIntervalSince1970: 2_000_000_100))

    func testTheSidecarGetsTheNewRecordAndKeepsWhenTheAudioWasTranscribed() throws {
        let when = now.addingTimeInterval(-5 * 86_400)
        var sidecar = RecordingSidecar(createdAt: when, state: .processed, transcribedAt: when, audioFiles: ["m.m4a"])
        sidecar.leftOutLines = ["00:01:00"]
        sidecar.transcribedWith = RecordingSidecar.TranscribedWith(model: "old-model", languages: ["en"], at: when)
        try saveSidecar("m", sidecar)
        try write("m.txt", "old\n")

        try RecordingPipeline.replaceTranscript(base: base, with: transcript("new", with: with, leftOut: ["00:02:00"]))

        let saved = try XCTUnwrap(loadSidecar("m"))
        XCTAssertEqual(saved.transcribedWith, with)
        XCTAssertEqual(saved.leftOutLines, ["00:02:00"])
        XCTAssertEqual(saved.transcribedAt, when, "retention counts from the first transcript, not the re-run")
        XCTAssertEqual(saved.audioFiles, ["m.m4a"])
        XCTAssertEqual(saved.state, .processed)
        XCTAssertEqual(saved.createdAt, when)
    }

    func testASidecarStillInTheRecordingStateIsNotTouched() throws {
        let sidecar = RecordingSidecar(createdAt: now, state: .recording, pid: 4242)
        try saveSidecar("m", sidecar)
        let before = try Data(contentsOf: RecordingSidecar.url(forBase: base))
        try write("m.txt", "old\n")
        try RecordingPipeline.replaceTranscript(base: base, with: transcript("new", with: with, leftOut: ["00:02:00"]))
        XCTAssertEqual(try Data(contentsOf: RecordingSidecar.url(forBase: base)), before)
    }

    func testNoSidecarMeansNoneIsMade() throws {
        try RecordingPipeline.replaceTranscript(base: base, with: transcript("new", with: with))
        XCTAssertFalse(exists("m.mcmeta.json"))
    }

    func testAnOldSidecarWithoutTheNewKeyStillDecodes() throws {
        try saveSidecar("m", transcribed(ageDays: 3, files: ["m.m4a"]))
        let path = RecordingSidecar.url(forBase: base)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        object.removeValue(forKey: "transcribedWith")
        try JSONSerialization.data(withJSONObject: object).write(to: path)
        let loaded = try XCTUnwrap(loadSidecar("m"))
        XCTAssertNil(loaded.transcribedWith)
        XCTAssertEqual(loaded.audioFiles, ["m.m4a"])
    }

    func testTheRecordRoundTrips() throws {
        var sidecar = transcribed(ageDays: 1, files: ["m.m4a"])
        sidecar.transcribedWith = with
        try saveSidecar("m", sidecar)
        XCTAssertEqual(loadSidecar("m")?.transcribedWith, with)
    }

    // MARK: finish

    func testFinishAfterAFailedTryKeepsTheEarlierTranscript() async throws {
        try write("m.txt", "[00:00:01] Others: from the first try\n")
        let part = try wav("m.wav", seconds: 2, system: true)
        let transcriber = LanguageTranscriber()
        transcriber.answer = { _, _ in [Transcriber.Segment(start: 0.5, end: 1, text: "second try words")] }
        var pipeline = RecordingPipeline(transcriber: transcriber, detector: nil)
        pipeline.removeEcho = false
        _ = try await RecordingPipeline.finish(
            parts: [part], base: base, pipeline: pipeline, encoder: AACEncoder(), now: now)
        XCTAssertEqual(try text("m.previous-1.txt"), "[00:00:01] Others: from the first try\n")
        XCTAssertTrue(try text("m.txt").contains("second try words"))
    }

    func testFinishRecordsTheModelInTheSidecar() async throws {
        let part = try wav("m.wav", seconds: 2, system: true)
        let transcriber = LanguageTranscriber()
        transcriber.heard = { _, _ in LanguageGuess(code: "de", probability: 0.9) }
        var pipeline = RecordingPipeline(transcriber: transcriber, detector: nil)
        pipeline.removeEcho = false
        _ = try await RecordingPipeline.finish(
            parts: [part], base: base, pipeline: pipeline, encoder: AACEncoder(), now: now)
        let saved = try XCTUnwrap(loadSidecar("m"))
        XCTAssertEqual(saved.transcribedWith?.model, "fake-model")
        XCTAssertEqual(saved.transcribedWith?.languages, ["de"])
        XCTAssertEqual(saved.transcribedAt, now)
    }

    func testFinishWithNoFirstTranscriptKeepsNothing() async throws {
        let part = try wav("m.wav", seconds: 2, system: true)
        var pipeline = RecordingPipeline(transcriber: ScriptedTranscriber(text: "hello"), detector: nil)
        pipeline.removeEcho = false
        _ = try await RecordingPipeline.finish(
            parts: [part], base: base, pipeline: pipeline, encoder: AACEncoder(), now: now)
        XCTAssertFalse(exists("m.previous-1.txt"))
        XCTAssertNil(loadSidecar("m")?.transcribedWith, "a transcriber with no model id leaves no record")
    }
}
