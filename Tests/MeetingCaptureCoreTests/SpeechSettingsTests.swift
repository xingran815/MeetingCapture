import XCTest

@testable import MeetingCaptureCore

/// M10: the language settings, in the config and in the app's settings. Own temp folder, explicit config path.
final class SpeechSettingsTests: AudioTestCase {

    private var configURL: URL { url("config.json") }

    private func config(_ main: String?, _ second: String? = nil) -> Config {
        var c = Config()
        c.whisperLanguage = main
        c.whisperSecondLanguage = second
        c.dailyCLICallCap = 77
        c.aecEnabled = false
        c.defaultDurationMinutes = 90
        return c
    }

    // MARK: Config

    func testTheSecondLanguageRoundTrips() throws {
        try config("de", "tr").save(to: configURL)
        let loaded = Config.load(at: configURL, legacyURL: nil)
        XCTAssertEqual(loaded.whisperLanguage, "de")
        XCTAssertEqual(loaded.whisperSecondLanguage, "tr")
        XCTAssertEqual(loaded.speechPin, SpeechPin("de", second: "tr"))
    }

    func testAnOldConfigWithoutTheKeyStillLoads() throws {
        try Data(#"{"whisperModel":"openai_whisper-small","whisperLanguage":"zh","dailyCLICallCap":55}"#.utf8)
            .write(to: configURL)
        let loaded = Config.load(at: configURL, legacyURL: nil)
        XCTAssertEqual(loaded.whisperLanguage, "zh")
        XCTAssertNil(loaded.whisperSecondLanguage)
        XCTAssertEqual(loaded.dailyCLICallCap, 55)
        XCTAssertEqual(loaded.speechPin, SpeechPin("zh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path + ".corrupt"))
    }

    func testSpeechPinFollowsTheRules() {
        XCTAssertNil(config(nil).speechPin)
        XCTAssertNil(config(nil, "tr").speechPin, "a second language alone is nothing")
        XCTAssertNil(config("xx").speechPin, "a code Whisper doesn't know is no pin")
        XCTAssertEqual(config("de", "xx").speechPin, SpeechPin("de"))
        XCTAssertEqual(config("de", "de").speechPin, SpeechPin("de"))
        XCTAssertEqual(config("DE", "Tr").speechPin, SpeechPin("de", second: "tr"))
    }

    // MARK: AppSettings

    func testAppSettingsCarryBothLanguages() {
        let s = AppSettings(config("de", "tr"))
        XCTAssertEqual(s.whisperLanguage, "de")
        XCTAssertEqual(s.whisperSecondLanguage, "tr")
    }

    func testChangingTheLanguagesKeepsEveryUnrelatedField() throws {
        try config("zh").save(to: configURL)
        let original = AppSettings(Config.load(at: configURL, legacyURL: nil))
        var s = original
        s.whisperLanguage = "de"
        s.whisperSecondLanguage = "tr"
        try s.save(to: configURL, changedFrom: original)
        let saved = Config.load(at: configURL, legacyURL: nil)
        var expected = config("de", "tr")
        expected.whisperModel = saved.whisperModel
        XCTAssertEqual(saved, expected)
        XCTAssertEqual(saved.dailyCLICallCap, 77)
        XCTAssertFalse(saved.aecEnabled)
        XCTAssertEqual(saved.defaultDurationMinutes, 90)
    }

    func testClearingTheLanguagesWorks() throws {
        try config("de", "tr").save(to: configURL)
        let original = AppSettings(Config.load(at: configURL, legacyURL: nil))
        var s = original
        s.whisperLanguage = nil
        s.whisperSecondLanguage = nil
        try s.save(to: configURL, changedFrom: original)
        let saved = Config.load(at: configURL, legacyURL: nil)
        XCTAssertNil(saved.whisperLanguage)
        XCTAssertNil(saved.whisperSecondLanguage)
    }

    func testABadLanguageIsRefusedWhenChangedAndNothingIsSaved() throws {
        try config("de").save(to: configURL)
        let original = AppSettings(Config.load(at: configURL, legacyURL: nil))
        for (main, second) in [("klingon", nil), ("de", "klingon"), ("DE", nil), ("de,tr", nil)] as [(String, String?)]
        {
            var s = original
            s.whisperLanguage = main
            s.whisperSecondLanguage = second
            s.audioRetentionDays = 9
            XCTAssertThrowsError(try s.save(to: configURL, changedFrom: original), "\(main) \(second ?? "-")") {
                XCTAssertEqual($0 as? AppSettings.SettingsError, .badLanguage)
            }
        }
        let after = Config.load(at: configURL, legacyURL: nil)
        XCTAssertEqual(after.whisperLanguage, "de")
        XCTAssertNotEqual(after.audioRetentionDays, 9)
        XCTAssertFalse((AppSettings.SettingsError.badLanguage.errorDescription ?? "").isEmpty)
    }

    func testAnAlreadySavedOddCodeDoesNotBlockSavingAnotherField() throws {
        // The terminal of an older version saved a code as typed.
        try config("xx", "yy").save(to: configURL)
        let original = AppSettings(Config.load(at: configURL, legacyURL: nil))
        var s = original
        s.audioRetentionDays = 12
        XCTAssertNoThrow(try s.save(to: configURL, changedFrom: original))
        let saved = Config.load(at: configURL, legacyURL: nil)
        XCTAssertEqual(saved.audioRetentionDays, 12)
        XCTAssertEqual(saved.whisperLanguage, "xx", "left as it was")
        XCTAssertEqual(saved.whisperSecondLanguage, "yy")
    }

    func testChangingOnlyTheSecondLanguageLeavesAnOddMainAlone() throws {
        try config("xx").save(to: configURL)
        let original = AppSettings(Config.load(at: configURL, legacyURL: nil))
        var s = original
        s.whisperSecondLanguage = "tr"
        XCTAssertNoThrow(try s.save(to: configURL, changedFrom: original))
        XCTAssertEqual(Config.load(at: configURL, legacyURL: nil).whisperSecondLanguage, "tr")
    }

    func testAnUncheckedFullSaveStillRefusesABadCode() throws {
        var s = AppSettings(config("klingon"))
        XCTAssertThrowsError(try s.save(to: configURL)) {
            XCTAssertEqual($0 as? AppSettings.SettingsError, .badLanguage)
        }
        s.whisperLanguage = "de"
        XCTAssertNoThrow(try s.save(to: configURL))
    }

    // MARK: Model catalog

    func testTheLargeV3TurboModelIsListedAndValid() throws {
        let id = "openai_whisper-large-v3-v20240930_626MB"
        let choice = try XCTUnwrap(WhisperModelCatalog.models.first { $0.id == id })
        XCTAssertTrue(WhisperModelCatalog.isValidID(id))
        XCTAssertNotNil(WhisperModelCatalog.choice(for: id))
        XCTAssertTrue(choice.title.contains("Large v3 Turbo"))
        XCTAssertFalse(id.contains(".en"), "a multilingual model, so the language choices apply")
        XCTAssertEqual(Set(WhisperModelCatalog.models.map(\.id)).count, WhisperModelCatalog.models.count)
    }
}
