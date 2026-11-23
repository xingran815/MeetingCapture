import XCTest

@testable import MeetingCaptureCore

/// A transcriber that hears languages from a script, and records every call in order.
final class LanguageTranscriber: SpeechTranscribing {
    var modelID: String? = "fake-model"
    var pinnedLanguages: [String] = []
    /// What each track is heard as, by track name and then by part name; nil is no guess.
    var heard: (_ track: String, _ path: String) -> LanguageGuess? = { _, _ in nil }
    var answer: (_ track: String, _ path: String) throws -> [Transcriber.Segment] = { _, _ in
        [Transcriber.Segment(start: 0.5, end: 1, text: "invented words")]
    }
    private(set) var events: [String] = []
    /// The language each transcribe call was given: "mic:<part>" to the code.
    private(set) var languages: [String: String?] = [:]

    private static func track(_ path: String) -> String { path.contains(".mic.") ? "mic" : "system" }
    private static func part(_ path: String) -> String { path.contains("_part2") ? "2" : "1" }

    func detectLanguage(path: String) async -> LanguageGuess? {
        events.append("detect:\(Self.track(path)):\(Self.part(path))")
        return heard(Self.track(path), path)
    }

    func transcribeSegments(path: String, language: String?) async throws -> [Transcriber.Segment] {
        let track = Self.track(path)
        events.append("transcribe:\(track):\(Self.part(path))")
        languages["\(track):\(Self.part(path))"] = .some(language)
        return try answer(track, path)
    }

    func transcribeSegments(path: String) async throws -> [Transcriber.Segment] {
        XCTFail("the language-less call was used")
        return []
    }
}

private struct SecretError: LocalizedError {
    var errorDescription: String? { "failed on /Volumes/ana/private-notes.txt: the purple giraffe" }
}

/// M10: the pipeline's language handling, with fakes and a short generated recording.
final class LanguagePipelineTests: AudioTestCase {

    private func guess(_ code: String, _ p: Double) -> LanguageGuess { LanguageGuess(code: code, probability: p) }

    private func pipeline(_ transcriber: SpeechTranscribing, log: RunLog? = nil) -> RecordingPipeline {
        var pipeline = RecordingPipeline(transcriber: transcriber, detector: nil)
        // Echo removal would hand the transcriber a cleaned file with another name.
        pipeline.removeEcho = false
        pipeline.log = log
        return pipeline
    }

    private func twoTrackParts(_ count: Int = 1, base: String = "m") throws -> [URL] {
        var parts = [try wav("\(base).wav", seconds: 2, mic: true)]
        if count > 1 { parts.append(try wav("\(base)_part2.wav", seconds: 2, mic: true)) }
        return parts
    }

    private func logFolder() -> URL { url("logs") }

    private func logBytes() throws -> String {
        try String(contentsOf: logFolder().appendingPathComponent(RunLog.fileName), encoding: .utf8)
    }

    private func logRows() throws -> [[String: Any]] {
        try logBytes().split(separator: "\n").map {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    // MARK: Detect first, then transcribe

    func testBothTracksAreDetectedBeforeEitherIsTranscribed() async throws {
        let t = LanguageTranscriber()
        t.heard = { _, _ in self.guess("de", 0.9) }
        _ = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(Set(t.events.prefix(2)), ["detect:mic:1", "detect:system:1"], "\(t.events)")
        XCTAssertEqual(Set(t.events.suffix(2)), ["transcribe:mic:1", "transcribe:system:1"], "\(t.events)")
        XCTAssertEqual(t.events.count, 4)
    }

    func testTheChosenLanguageReachesEachTracksTranscription() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("de", 0.73) : self.guess("en", 0.27) }
        _ = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(t.languages["mic:1"], .some("de"))
        XCTAssertEqual(t.languages["system:1"], .some("de"), "the unsure system track borrowed the mic's language")
    }

    func testTwoSureTracksEachGetTheirOwn() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("de", 0.9) : self.guess("tr", 0.8) }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(t.languages["mic:1"], .some("de"))
        XCTAssertEqual(t.languages["system:1"], .some("tr"))
        XCTAssertTrue(result.notes.filter { $0.contains("language") }.isEmpty, "\(result.notes)")
    }

    func testNothingHeardLeavesTheLanguageToTheTranscriber() async throws {
        let t = LanguageTranscriber()
        _ = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(t.languages["mic:1"], .some(nil))
        XCTAssertEqual(t.languages["system:1"], .some(nil))
    }

    func testAPinSkipsDetectionAndGivesEveryTrackThePinnedLanguage() async throws {
        let t = LanguageTranscriber()
        t.pinnedLanguages = ["tr"]
        t.heard = { _, _ in
            XCTFail("detected despite a pin")
            return nil
        }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertFalse(t.events.contains { $0.hasPrefix("detect") })
        XCTAssertEqual(t.languages["mic:1"], .some("tr"))
        XCTAssertEqual(t.languages["system:1"], .some("tr"))
        XCTAssertTrue(result.notes.filter { $0.contains("language") }.isEmpty, "\(result.notes)")
    }

    func testALanguageSureInOnePartHelpsAnUnsurePartAfterIt() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, path in
            path.contains("_part2") ? (track == "mic" ? self.guess("en", 0.2) : nil) : self.guess("de", 0.9)
        }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts(2))
        XCTAssertEqual(t.languages["mic:2"], .some("de"), "known from part 1")
        XCTAssertEqual(t.languages["system:2"], .some("de"))
        XCTAssertTrue(
            result.notes.contains { $0.hasPrefix("m_part2.wav:") && $0.contains("your mic") }, "\(result.notes)")
    }

    func testEarlierPartsAreNotNeededWhenThisPartIsSure() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, path in
            path.contains("_part2") ? self.guess("tr", 0.9) : self.guess("de", 0.9)
        }
        _ = try await pipeline(t).transcribe(parts: try twoTrackParts(2))
        XCTAssertEqual(t.languages["mic:2"], .some("tr"))
    }

    // MARK: Notes

    func testAnUnsureTrackBorrowingAnotherLanguageGetsANoteWithTheGuess() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("de", 0.73) : self.guess("en", 0.27) }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        let notes = result.notes.filter { $0.contains("wasn't clear") }
        XCTAssertEqual(notes.count, 1, "\(result.notes)")
        let note = try XCTUnwrap(notes.first)
        XCTAssertTrue(note.contains("the other side"), note)
        XCTAssertTrue(note.contains("27%"), note)
        XCTAssertTrue(note.contains("en"), note)
        XCTAssertTrue(note.contains("de"), note)
        XCTAssertTrue(note.contains("transcribe again"), note)
    }

    func testTwoUnsureTracksEachGetANote() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("en", 0.3) : self.guess("de", 0.4) }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(result.notes.filter { $0.contains("wasn't clear") }.count, 2, "\(result.notes)")
        XCTAssertTrue(result.notes.contains { $0.contains("the likeliest") })
    }

    func testNoNoteWhenAnUnsureGuessAgreesWithTheLanguageBorrowed() async throws {
        let t = LanguageTranscriber()
        // The mic is unsure of English; the system is sure of English. The same language, nothing to say.
        t.heard = { track, _ in track == "mic" ? self.guess("en", 0.3) : self.guess("en", 0.9) }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertTrue(result.notes.filter { $0.contains("wasn't clear") }.isEmpty, "\(result.notes)")
        XCTAssertEqual(t.languages["mic:1"], .some("en"))
    }

    // MARK: transcribedWith

    func testTranscribedWithHasTheModelAndEveryLanguageUsedOnceInOrder() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("de", 0.9) : self.guess("en", 0.9) }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts(2))
        let with = try XCTUnwrap(result.transcribedWith)
        XCTAssertEqual(with.model, "fake-model")
        XCTAssertEqual(with.languages, ["de", "en"])
    }

    func testTranscribedWithCountsBothPinnedLanguages() async throws {
        let t = LanguageTranscriber()
        t.pinnedLanguages = ["de", "tr"]
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertEqual(result.transcribedWith?.languages, ["de", "tr"])
        XCTAssertEqual(
            t.languages["mic:1"], .some("de"),
            "the first pinned language goes to the transcriber, which does the second itself")
    }

    func testTranscribedWithLeavesOutATrackThatDoesNotExist() async throws {
        // A recording with no mic sound: only the system track is heard, so only its language counts.
        let part = try wav("m.wav", seconds: 2, mic: false, system: true)
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("en", 0.9) : self.guess("de", 0.9) }
        let result = try await pipeline(t).transcribe(parts: [part])
        XCTAssertEqual(result.transcribedWith?.languages, ["de"])
        XCTAssertFalse(t.events.contains { $0.contains("mic") }, "\(t.events)")
    }

    func testNoModelIdMeansNoRecordOfOne() async throws {
        let t = LanguageTranscriber()
        t.modelID = nil
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertNil(result.transcribedWith)
    }

    // MARK: Repeated lines

    private func seg(_ text: String, _ at: Double = 0) -> Transcriber.Segment {
        Transcriber.Segment(start: at, end: at + 1, text: text)
    }

    func testShortRepeatedLinesAreNotCounted() {
        let lines = (0..<10).map { seg("Yes, okay.", Double($0)) } + (0..<10).map { seg("ok ok", Double($0)) }
        XCTAssertEqual(RecordingPipeline.repeatedLines(lines), 0)
    }

    func testALongLineSaidThreeTimesIsTwoRepeats() {
        let line = "We will ship the release on Friday"
        XCTAssertEqual(RecordingPipeline.repeatedLines([seg(line), seg(line, 1), seg(line, 2)]), 2)
    }

    func testRepeatsIgnoreCasePunctuationAndSpecialTokens() {
        let a = seg("<|en|> We will ship the release on Friday.")
        let b = seg("we will SHIP the release, on friday!", 1)
        XCTAssertEqual(RecordingPipeline.repeatedLines([a, b]), 1)
    }

    func testDifferentLinesAreNotRepeats() {
        XCTAssertEqual(
            RecordingPipeline.repeatedLines([seg("one two three four"), seg("one two three five", 1)]), 0)
    }

    func testChineseWithoutSpacesCountsByLength() {
        let long = "今天我们讨论项目的进度安排"
        // Changed for the deep review's low finding: six characters without spaces are already a sentence.
        let short = "今天我们讨"
        XCTAssertEqual(RecordingPipeline.repeatedLines([seg(long), seg(long, 1), seg(long, 2)]), 2)
        XCTAssertEqual(RecordingPipeline.repeatedLines([seg(short), seg(short, 1)]), 0, "under six characters")
    }

    func testTheNoteComesAtExactlyFourRepeats() async throws {
        let line = "the model keeps saying this exact sentence"
        for (copies, expectNote) in [(4, false), (5, true), (8, true)] {
            let t = LanguageTranscriber()
            t.answer = { track, _ in
                track == "mic"
                    ? (0..<copies).map { self.seg(line, Double($0)) } : [self.seg("something else entirely here")]
            }
            let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
            let notes = result.notes.filter { $0.contains("repeat an earlier line") }
            XCTAssertEqual(!notes.isEmpty, expectNote, "\(copies) copies: \(result.notes)")
            if expectNote {
                XCTAssertTrue(notes[0].contains("\(copies - 1) of your mic's lines"), notes[0])
                XCTAssertTrue(notes[0].hasPrefix("Part 1:"), notes[0])
            }
        }
        XCTAssertEqual(RecordingPipeline.repeatsWorthSaying, 4)
    }

    func testTheOtherSidesRepeatsAreNamedAsTheirs() async throws {
        let line = "the model keeps saying this exact sentence"
        let t = LanguageTranscriber()
        t.answer = { track, _ in track == "system" ? (0..<6).map { self.seg(line, Double($0)) } : [self.seg("hi there")]
        }
        let result = try await pipeline(t).transcribe(parts: try twoTrackParts())
        XCTAssertTrue(result.notes.contains { $0.contains("5 of the other side's lines") }, "\(result.notes)")
    }

    // MARK: The log never holds the words

    func testTheLogHasItsEventsAndNoTranscriptWords() async throws {
        let canary = "the purple giraffe signed contract Zeta-9 on Tuesday"
        let t = LanguageTranscriber()
        t.heard = { track, _ in track == "mic" ? self.guess("de", 0.73) : self.guess("en", 0.27) }
        t.answer = { _, _ in (0..<6).map { self.seg(canary, Double($0)) } }
        let log = RunLog(folder: logFolder())
        let result = try await pipeline(t, log: log).transcribe(parts: try twoTrackParts())
        XCTAssertTrue(result.formatted.contains("giraffe"), "the canary reached the transcript")

        let bytes = try logBytes()
        for leak in ["giraffe", "Zeta", "contract", "Tuesday", dir.path, "invented"] {
            XCTAssertFalse(bytes.contains(leak), "\(leak) in the log:\n\(bytes)")
        }
        let events = try logRows().map { $0["event"] as? String ?? "" }
        for expected in ["part", "language", "track", "speakers"] {
            XCTAssertTrue(events.contains(expected), "\(expected) missing from \(events)")
        }
        let languageRows = try logRows().filter { $0["event"] as? String == "language" }
        XCTAssertEqual(languageRows.count, 2)
        let system = try XCTUnwrap(languageRows.first { $0["track"] as? String == "system" })
        XCTAssertEqual(system["heard"] as? String, "en")
        XCTAssertEqual(system["sure"] as? Double, 0.27)
        XCTAssertEqual(system["used"] as? String, "de")
        XCTAssertEqual(system["why"] as? String, "borrowed")
        let trackRows = try logRows().filter { $0["event"] as? String == "track" }
        XCTAssertEqual(trackRows.count, 2)
        XCTAssertEqual(trackRows.first?["repeated"] as? Int, 5)
        XCTAssertEqual(trackRows.first?["lines"] as? Int, 6)
    }

    func testTheLogNamesARecordingOnlyWhenItHasTheAppsOwnName() async throws {
        let ours = "meeting_20261107_100200"
        let t = LanguageTranscriber()
        let log = RunLog(folder: logFolder())
        _ = try await pipeline(t, log: log).transcribe(parts: [try wav("\(ours).wav", seconds: 2, mic: true)])
        _ = try await pipeline(t, log: log).transcribe(parts: [
            try wav("budget-talk-with-ana.wav", seconds: 2, mic: true)
        ])
        let bytes = try logBytes()
        XCTAssertTrue(bytes.contains(ours))
        XCTAssertFalse(bytes.contains("budget"))
        XCTAssertFalse(bytes.contains("ana"))
        XCTAssertTrue(bytes.contains("\"named\""))
    }

    func testAFailingTrackIsLoggedWithoutTheErrorsMessageAndStillThrows() async throws {
        let t = LanguageTranscriber()
        t.answer = { _, _ in throw SecretError() }
        let log = RunLog(folder: logFolder())
        do {
            _ = try await pipeline(t, log: log).transcribe(parts: try twoTrackParts())
            XCTFail("should throw")
        } catch is SecretError {}
        let bytes = try logBytes()
        XCTAssertTrue(bytes.contains("track.failed"))
        for leak in ["giraffe", "private-notes", "/Volumes", "ana"] {
            XCTAssertFalse(bytes.contains(leak), "\(leak) in:\n\(bytes)")
        }
    }

    func testWithNoLogNothingIsWritten() async throws {
        _ = try await pipeline(LanguageTranscriber(), log: nil).transcribe(parts: try twoTrackParts())
        XCTAssertFalse(exists("logs"))
    }
}
