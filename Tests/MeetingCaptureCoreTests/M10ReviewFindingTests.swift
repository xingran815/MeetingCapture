import XCTest

@testable import MeetingCaptureCore

/// Findings of the M10 deep and security reviews, each named in its test.
final class M10TranscriberReviewTests: XCTestCase {

    private func candidate(_ text: String, _ logprobs: [Double]) -> Transcriber.Candidate {
        Transcriber.Candidate(
            segments: text.isEmpty ? [] : [Transcriber.Segment(start: 0, end: 1, text: text)], logprobs: logprobs)
    }

    private func text(_ c: Transcriber.Candidate?) -> String? { c?.segments.first?.text }

    // MARK: Deep H1

    func testAnEmptyOrMarkerDecodeNeverBeatsSpokenWords() {
        // M10 deep review H1: an empty decode scored best of all, and a marker could win on a high score.
        let words = candidate("Guten Tag zusammen", [-2.0, -2.5, -1.5])
        XCTAssertEqual(text(Transcriber.best(of: [candidate("", []), words])), "Guten Tag zusammen")
        XCTAssertEqual(text(Transcriber.best(of: [words, candidate("", [])])), "Guten Tag zusammen")
        for marker in ["[Speaking German]", "*Klickern*", "(Musik)", "♪ la la ♪"] {
            let sure = candidate(marker, [-0.01, -0.01])
            XCTAssertEqual(text(Transcriber.best(of: [sure, words])), "Guten Tag zusammen", marker)
            XCTAssertEqual(text(Transcriber.best(of: [words, sure])), "Guten Tag zusammen", marker)
        }
    }

    func testANaNScoreNeverWinsEvenFirst() {
        let nan = candidate("with nan score", [.nan, -0.1])
        let real = candidate("real score", [-3])
        XCTAssertEqual(text(Transcriber.best(of: [nan, real])), "real score")
        XCTAssertEqual(text(Transcriber.best(of: [real, nan])), "real score")
        let none = candidate("no logprobs but text", [])
        XCTAssertEqual(text(Transcriber.best(of: [none, real])), "real score")
    }

    func testTheScoreIsAMeanSoThreeTokensAndTwelveCompeteFairly() {
        let three = candidate("three tokens here", [-0.5, -0.5, -0.5])
        let twelve = candidate("twelve tokens here", Array(repeating: -0.3, count: 12))
        XCTAssertEqual(text(Transcriber.best(of: [three, twelve])), "twelve tokens here")
        let sureThree = candidate("sure three", [-0.1, -0.1, -0.1])
        XCTAssertEqual(text(Transcriber.best(of: [sureThree, twelve])), "sure three")
    }

    func testTheFirstWinsATie() {
        let a = candidate("first", [-1, -1])
        let b = candidate("second", [-1, -1])
        XCTAssertEqual(text(Transcriber.best(of: [a, b])), "first")
        XCTAssertEqual(text(Transcriber.best(of: [b, a])), "second")
    }

    func testWithOnlyMarkersTheBestMarkerIsKeptAndAllEmptyIsNil() {
        let low = candidate("[Music]", [-2])
        let high = candidate("[Applause]", [-0.2])
        XCTAssertEqual(text(Transcriber.best(of: [low, high])), "[Applause]")
        XCTAssertEqual(text(Transcriber.best(of: [candidate("", []), low])), "[Music]")
        XCTAssertNil(Transcriber.best(of: [candidate("", []), candidate("", [])]))
        XCTAssertNil(Transcriber.best(of: []))
        XCTAssertNil(Transcriber.best(of: [candidate("   ", [-1])]))
    }

    func testMarkersAreOnlyWhatIsLeftOfNoLetterOrDigit() {
        for marker in ["[Speaking German]", "*Klickern*", "(Musik)", "[a] [b]", "...", "♪ ♪", "[noise] (x)"] {
            XCTAssertTrue(Transcriber.isMarker(marker), marker)
        }
        for words in ["3. [noise]", "hello [noise] world", "word (aside) more", "[a] and b", "7", "Ja"] {
            XCTAssertFalse(Transcriber.isMarker(words), words)
        }
    }

    func testM10ReCheckFullWidthBracketsAreMarkers() {
        for marker in ["（音楽）", "【拍手】", "［Musik］", "（a）【b】［c］", "[Music] （x）"] {
            XCTAssertTrue(Transcriber.isMarker(marker), marker)
        }
        for words in ["（注）本文", "【見出し】内容です", "［1］ text"] { XCTAssertFalse(Transcriber.isMarker(words), words) }
    }

    func testM10ReCheckACandidateClippedToNothingCannotWin() {
        // Segments gone but logprobs left: it has no text, so a worse candidate with words beats it.
        let clipped = Transcriber.Candidate(segments: [], logprobs: [-0.01, -0.01])
        let words = candidate("Guten Tag", [-3])
        XCTAssertEqual(text(Transcriber.best(of: [clipped, words])), "Guten Tag")
        XCTAssertNil(Transcriber.best(of: [clipped]))
        let blank = candidate("   ", [-0.01])
        XCTAssertEqual(text(Transcriber.best(of: [blank, words])), "Guten Tag")
    }

    func testM10ReCheckN1AnEnglishOnlyModelIgnoresCantonese() {
        let yue = SpeechPin("yue")
        XCTAssertNil(yue.unknown(to: "openai_whisper-small.en"))
        XCTAssertNil(yue.unknown(to: "openai_whisper-base.en"))
        XCTAssertEqual(yue.unknown(to: "openai_whisper-small"), "yue")
        XCTAssertEqual(yue.unknown(to: "openai_whisper-medium"), "yue")
    }

    // MARK: Deep M1

    func testM1CantoneseIsUnknownToSmallAndMediumAndKnownToLargeV3() {
        let yue = SpeechPin("yue")
        XCTAssertEqual(yue.unknown(to: "openai_whisper-small"), "yue")
        XCTAssertEqual(yue.unknown(to: "openai_whisper-medium"), "yue")
        XCTAssertNil(yue.unknown(to: "openai_whisper-large-v3-v20240930_626MB"))
        XCTAssertNil(yue.unknown(to: "openai_whisper-large-v3"))
        XCTAssertEqual(SpeechPin("de", second: "yue").unknown(to: "openai_whisper-small"), "yue")
        XCTAssertNil(SpeechPin("de", second: "tr").unknown(to: "openai_whisper-small"))
    }

    func testM1LoadThrowsUnknownLanguageBeforeAnyModelWork() async {
        let transcriber = Transcriber(
            model: "openai_whisper-small", pin: SpeechPin("de", second: "yue"),
            modelFolder: "/Volumes/not-a-real-folder")
        do {
            try await transcriber.load()
            XCTFail("should throw")
        } catch let error as SpeechPin.UnknownLanguage {
            XCTAssertTrue(error.localizedDescription.contains("yue"))
            XCTAssertTrue(error.localizedDescription.contains("openai_whisper-small"))
        } catch {
            XCTFail("another error, so the model was touched first: \(error)")
        }
    }
}

/// Findings that need a recording folder.
final class M10ReviewFindingTests: AudioTestCase {

    private var base: URL { url("m") }

    private func write(_ name: String, _ content: String) throws {
        try content.write(to: url(name), atomically: true, encoding: .utf8)
    }

    private func guess(_ code: String, _ p: Double) -> LanguageGuess { LanguageGuess(code: code, probability: p) }

    private func pipeline(_ t: SpeechTranscribing, log: RunLog? = nil) -> RecordingPipeline {
        var p = RecordingPipeline(transcriber: t, detector: nil)
        p.removeEcho = false
        p.log = log
        return p
    }

    private func transcript(_ line: String?) -> RecordingPipeline.Transcript {
        RecordingPipeline.Transcript(
            segments: line.map { [LabelledSegment(start: 1, end: 2, speaker: "You", text: $0)] } ?? [], notes: [])
    }

    /// Steady quiet noise the way AudioTracks calls it: under 0.005 and flat, for at least 5 s.
    private func hiss(_ i: Int) -> Float {
        var x = UInt32(truncatingIfNeeded: i) &* 2_654_435_761 &+ 12345
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        return 0.008 * (Float(x % 2001) - 1000) / 1000
    }

    // MARK: Deep M2

    func testM2AnEmptyRerunThrowsAndChangesNothing() throws {
        try write("m.txt", "[00:00:01] You: the only words\n")
        try write("m.previous-1.txt", "older\n")
        var sidecar = transcribed(ageDays: 3, files: ["m.m4a"])
        sidecar.transcribedWith = .init(model: "old", languages: ["en"], at: now)
        try saveSidecar("m", sidecar)
        let before = try Data(contentsOf: RecordingSidecar.url(forBase: base))
        let names = try self.names()
        XCTAssertThrowsError(try RecordingPipeline.replaceTranscript(base: base, with: transcript(nil))) {
            XCTAssertTrue($0 is TranscriptHistory.NoWords)
            XCTAssertFalse($0.localizedDescription.isEmpty)
        }
        XCTAssertEqual(try String(contentsOf: url("m.txt"), encoding: .utf8), "[00:00:01] You: the only words\n")
        XCTAssertEqual(try self.names(), names, "no slot taken, nothing added")
        XCTAssertEqual(try Data(contentsOf: RecordingSidecar.url(forBase: base)), before)
    }

    func testM2AnOldTranscriptOfOnlyWhitespaceUsesNoSlot() throws {
        try write("m.txt", "  \n\t\n")
        XCTAssertNil(try TranscriptHistory.keep(base: base, replacedBy: "new words\n"))
        XCTAssertFalse(exists("m.previous-1.txt"))
        // And an empty re-run over a blank one is allowed: there are no words to lose.
        XCTAssertNoThrow(try RecordingPipeline.replaceTranscript(base: base, with: transcript(nil)))
    }

    // MARK: Deep M3 and M4 (pipeline)

    func testM3EachTrackKeepsItsOwnLanguageInALaterPartWhereBothAreUnsure() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, path in
            path.contains("_part2")
                ? (track == "mic" ? self.guess("de", 0.45) : self.guess("tr", 0.45))
                : (track == "mic" ? self.guess("de", 0.9) : self.guess("tr", 0.9))
        }
        let parts = [try wav("m.wav", seconds: 2, mic: true), try wav("m_part2.wav", seconds: 2, mic: true)]
        _ = try await pipeline(t).transcribe(parts: parts)
        XCTAssertEqual(t.languages["mic:2"], .some("de"))
        XCTAssertEqual(t.languages["system:2"], .some("tr"))
    }

    func testM3AnUnsureGuessThatEqualsALendersStandsWithoutANote() async throws {
        let t = LanguageTranscriber()
        t.heard = { track, path in
            if path.contains("_part2") { return track == "mic" ? self.guess("en", 0.3) : self.guess("tr", 0.9) }
            return track == "mic" ? self.guess("en", 0.8) : self.guess("tr", 0.9)
        }
        let parts = [try wav("m.wav", seconds: 2, mic: true), try wav("m_part2.wav", seconds: 2, mic: true)]
        let result = try await pipeline(t).transcribe(parts: parts)
        XCTAssertEqual(t.languages["mic:2"], .some("en"))
        XCTAssertTrue(result.notes.filter { $0.contains("wasn't clear") }.isEmpty, "\(result.notes)")
    }

    func testM4ANoiseMicsLanguageIsNotLentToTheSystemNorCarriedToLaterParts() async throws {
        let noisy = url("m.wav")
        try TestAudio.writeWAV(at: noisy, seconds: 8, mic: hiss, system: TestAudio.systemTone)
        let later = try wav("m_part2.wav", seconds: 2, mic: true)
        let t = LanguageTranscriber()
        t.heard = { track, path in
            if path.contains("_part2") { return nil }
            return track == "mic" ? self.guess("de", 0.9) : self.guess("en", 0.3)
        }
        let result = try await pipeline(t).transcribe(parts: [noisy, later])
        XCTAssertTrue(result.hasDoubtfulTrack, "the mic was taken for noise: \(result.notes)")
        XCTAssertEqual(t.languages["system:1"], .some("en"), "not German from the noise")
        XCTAssertEqual(t.languages["mic:2"], .some(nil), "German from noise isn't carried to part 2")
        XCTAssertEqual(t.languages["system:2"], .some(nil))
    }

    func testM10ReCheckM4ANoiseSystemTracksLanguageIsNotLentToTheMicNorCarried() async throws {
        let noisy = url("m.wav")
        try TestAudio.writeWAV(at: noisy, seconds: 8, mic: TestAudio.micTone, system: hiss)
        let later = try wav("m_part2.wav", seconds: 2, mic: true)
        let t = LanguageTranscriber()
        t.heard = { track, path in
            if path.contains("_part2") { return nil }
            return track == "system" ? self.guess("de", 0.9) : self.guess("en", 0.3)
        }
        let result = try await pipeline(t).transcribe(parts: [noisy, later])
        XCTAssertTrue(result.hasDoubtfulTrack, "\(result.notes)")
        XCTAssertEqual(t.languages["mic:1"], .some("en"), "not German from the noise")
        XCTAssertEqual(t.languages["mic:2"], .some(nil), "German from noise isn't carried to part 2")
        XCTAssertEqual(t.languages["system:2"], .some(nil))
        let side = try XCTUnwrap(
            result.notes.first { $0.contains("the language of the other side") }, "\(result.notes)")
        XCTAssertTrue(side.contains("sounds like noise"), side)
        XCTAssertFalse(side.contains("best guess"), side)
    }

    func testM4ALoneNoiseTrackStillGetsItsOwnGuessMarkedUnsure() async throws {
        let part = url("m.wav")
        try TestAudio.writeWAV(at: part, seconds: 8, mic: hiss, system: nil)
        let t = LanguageTranscriber()
        t.heard = { _, _ in self.guess("en", 0.8) }
        let result = try await pipeline(t).transcribe(parts: [part])
        XCTAssertEqual(t.languages["mic:1"], .some("en"))
        XCTAssertTrue(
            result.notes.contains { $0.contains("sounds like noise") && $0.contains("your mic") }, "\(result.notes)")
    }

    // MARK: Lows

    func testLowCJKSevenCharacterLineRepeatedTenTimesIsCounted() {
        let seg = { (text: String, at: Double) in Transcriber.Segment(start: at, end: at + 1, text: text) }
        XCTAssertEqual(RecordingPipeline.repeatedLines((0..<10).map { seg("今天我们讨论项", Double($0)) }), 9)
        XCTAssertEqual(RecordingPipeline.repeatedLines((0..<10).map { seg("今天我们讨", Double($0)) }), 0, "five characters")
        XCTAssertEqual(
            RecordingPipeline.repeatedLines((0..<10).map { seg("abcdefg", Double($0)) }), 0, "seven Latin letters")
        XCTAssertEqual(RecordingPipeline.repeatedLines((0..<10).map { seg("こんにちは皆さん", Double($0)) }), 9)
    }

    func testLowKeptCopyHasTheSourcesMode() throws {
        for mode in [0o600, 0o644] {
            for name in try names() where name.hasPrefix("m.") { try FileManager.default.removeItem(at: url(name)) }
            try write("m.txt", "private words\n")
            chmod(url("m.txt").path, mode_t(mode))
            let kept = try XCTUnwrap(try TranscriptHistory.keep(base: base, replacedBy: "new\n"))
            let attributes = try FileManager.default.attributesOfItem(atPath: kept.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
        }
    }

    func testLowNoTemporaryFileIsLeftAfterSuccessOrFailure() throws {
        try write("m.txt", "old\n")
        try TranscriptHistory.keep(base: base, replacedBy: "new\n")
        let left = try names()
        XCTAssertFalse(left.contains { $0.hasSuffix(".tmp") }, "\(left)")

        for n in 1...8 { try write("m.previous-\(n).txt", "slot \(n)\n") }
        try FileManager.default.createDirectory(at: url("m.previous-9.txt"), withIntermediateDirectories: true)
        try touch("m.previous-9.txt/inside", contents: Data("x".utf8))
        XCTAssertThrowsError(try TranscriptHistory.keep(base: base, replacedBy: "newer\n"))
        let leftAgain = try names()
        XCTAssertFalse(leftAgain.contains { $0.hasSuffix(".tmp") }, "\(leftAgain)")
        XCTAssertEqual(try String(contentsOf: url("m.txt"), encoding: .utf8), "old\n")
    }

    func testLowSlotsFilledFromSeveralThreadsAtOnceLoseNothing() throws {
        try write("m.txt", "the old transcript\n")
        let lock = NSLock()
        var kept: [String] = []
        var failures = 0
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                if let slot = try TranscriptHistory.keep(base: base, replacedBy: "different\n") {
                    lock.withLock { kept.append(slot.lastPathComponent) }
                }
            } catch { lock.withLock { failures += 1 } }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(Set(kept).count, 8, "each took a slot of its own: \(kept)")
        for n in 1...8 {
            XCTAssertEqual(try String(contentsOf: url("m.previous-\(n).txt"), encoding: .utf8), "the old transcript\n")
        }
        XCTAssertFalse(try names().contains { $0.hasSuffix(".tmp") })
    }

    func testLowTheLogNamesOnlyWavAndM4aAsSource() async throws {
        let part = url("m.caf")
        do { try TestAudio.writeWAV(at: part, seconds: 2, mic: TestAudio.micTone, system: TestAudio.systemTone) } catch
        {
            throw XCTSkip("can't make a CAF here: \(error)")
        }
        let log = RunLog(folder: url("logs"))
        _ = try await pipeline(LanguageTranscriber(), log: log).transcribe(parts: [part])
        let rows = try String(contentsOf: url("logs/" + RunLog.fileName), encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        let partRow = try XCTUnwrap(rows.first { $0["event"] as? String == "part" })
        XCTAssertEqual(partRow["source"] as? String, "other")
        let wavLog = RunLog(folder: url("logs2"))
        _ = try await pipeline(LanguageTranscriber(), log: wavLog).transcribe(parts: [
            try wav("w.wav", seconds: 2, mic: true)
        ])
        let text = try String(contentsOf: url("logs2/" + RunLog.fileName), encoding: .utf8)
        XCTAssertTrue(text.contains("\"source\":\"wav\""), text)
    }

    func testM10ReCheckA230CharacterBaseNameStillKeepsItsTranscript() throws {
        let long = String(repeating: "a", count: 230)
        let longBase = url(long)
        try write(long + ".txt", "[00:00:01] You: old\n")
        let kept = try XCTUnwrap(try TranscriptHistory.keep(base: longBase, replacedBy: "new\n"))
        XCTAssertEqual(kept.lastPathComponent, long + ".previous-1.txt")
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "[00:00:01] You: old\n")
        let left = try names()
        XCTAssertFalse(left.contains { $0.hasSuffix(".tmp") }, "\(left)")
    }

    func testSecurityANewRecordingNamedLikeAKeptTranscriptIsRefused() {
        // M10 security review: `x.previous-1`'s transcript would be `x`'s kept one.
        for name in ["x.previous-1", "X.Previous-3", "talk.previous-9", "my.talk.previous-2"] {
            XCTAssertNotNil(RecordingFiles.conflict(forNewRecordingAt: url(name)), name)
        }
        for name in ["x.previous-10", "x.previous-1x", "x.previous-0", "xprevious-1", "previous-1x", "x.previous"] {
            XCTAssertNil(RecordingFiles.conflict(forNewRecordingAt: url(name)), name)
        }
    }
}

final class M10TrashReviewTests: NotebookTestCase {

    func testM8AKeptTranscriptWithAReportOfItsOwnIsLeftWithANote() throws {
        // M10 deep review M8: a report written from an earlier transcript made it a recording in the library.
        for owner in [".mcmeta.json", ".report.json"] {
            for n in try names() where n.hasPrefix(recName) { try? FileManager.default.removeItem(at: url(n)) }
            try makeFullRecording()
            try touch(recName + ".previous-1.txt", contents: Data("old one".utf8))
            try touch(recName + ".previous-2.txt", contents: Data("old two".utf8))
            try touch(recName + ".previous-1" + owner, contents: Data("{}".utf8))
            let plan = try Notebook.trashPlan(base: base)
            let moved = plan.files.map(\.lastPathComponent)
            XCTAssertFalse(moved.contains(recName + ".previous-1.txt"), "\(owner): \(moved)")
            XCTAssertTrue(moved.contains(recName + ".previous-2.txt"), owner)
            XCTAssertTrue(
                plan.notes.contains { $0.contains("previous-1.txt") && $0.contains("report of its own") },
                "\(plan.notes)")
        }
    }

    func testM8TheKeptTranscriptsRecordingTakesItsOwnTranscript() throws {
        let own = recName + ".previous-1"
        try touch(own + ".txt", contents: Data("words".utf8))
        try touch(own + ".report.json", contents: Data("{}".utf8))
        let moved = try Notebook.trashPlan(base: url(own)).files.map(\.lastPathComponent)
        XCTAssertTrue(moved.contains(own + ".txt"), "\(moved)")
        XCTAssertFalse(moved.contains { $0.hasPrefix(recName + ".previous-2") })
    }

    func testM8WithoutAReportOfItsOwnTheKeptTranscriptStillGoes() throws {
        try makeFullRecording()
        try touch(recName + ".previous-1.txt", contents: Data("old".utf8))
        let plan = try Notebook.trashPlan(base: base)
        XCTAssertTrue(plan.files.map(\.lastPathComponent).contains(recName + ".previous-1.txt"))
        XCTAssertFalse(plan.notes.contains { $0.contains("report of its own") })
    }
}
