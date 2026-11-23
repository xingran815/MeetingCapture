import XCTest

@testable import MeetingCaptureCore

/// M10: which language each track is transcribed in, and the pin the user can set.
final class SpeechLanguageTests: XCTestCase {

    private func guess(_ code: String, _ p: Double) -> LanguageGuess { LanguageGuess(code: code, probability: p) }

    // MARK: choose

    func testTheRealFailureShapeSystemBorrowsTheMicsSureLanguage() {
        // German heard as English at 0.27 on the system track; the mic was sure of German at 0.73.
        let result = SpeechLanguage.choose(mic: guess("de", 0.73), system: guess("en", 0.27))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "de", source: .heard))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "de", source: .borrowed))
    }

    func testTheMicBorrowsFromTheSystemToo() {
        let result = SpeechLanguage.choose(mic: guess("en", 0.2), system: guess("tr", 0.9))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "tr", source: .borrowed))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "tr", source: .heard))
    }

    func testTwoSureTracksKeepTheirOwnLanguages() {
        let result = SpeechLanguage.choose(mic: guess("de", 0.9), system: guess("en", 0.8))
        XCTAssertEqual(result.mic.code, "de")
        XCTAssertEqual(result.system.code, "en")
        XCTAssertEqual(result.mic.source, .heard)
        XCTAssertEqual(result.system.source, .heard)
    }

    func testBothUnsureBothTakeTheLikelierGuess() {
        let result = SpeechLanguage.choose(mic: guess("en", 0.3), system: guess("de", 0.4))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "de", source: .unsure))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "de", source: .unsure))
    }

    func testOneTrackMissingAndTheOtherUnsureStillUsesTheGuess() {
        let result = SpeechLanguage.choose(mic: nil, system: guess("fr", 0.3))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "fr", source: .unsure))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "fr", source: .unsure))
    }

    func testAnUnsureTrackBorrowsItsOwnEarlierLanguageThenTheOthersEarlierOne() {
        // Changed for M10 deep review M3: `known` (one list, latest last) became `Earlier`, one per track.
        let result = SpeechLanguage.choose(
            mic: guess("en", 0.2), system: nil,
            earlier: SpeechLanguage.Earlier(mic: guess("fr", 0.8), system: guess("de", 0.9)))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "fr", source: .borrowed))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "de", source: .borrowed))
        let onlyOther = SpeechLanguage.choose(
            mic: guess("en", 0.2), system: nil, earlier: SpeechLanguage.Earlier(mic: nil, system: guess("de", 0.9)))
        XCTAssertEqual(onlyOther.mic, SpeechLanguage.Choice(code: "de", source: .borrowed))
    }

    func testASureTrackInThisPartIsLentBeforeTheOthersEarlierLanguage() {
        let result = SpeechLanguage.choose(
            mic: guess("en", 0.2), system: guess("tr", 0.8),
            earlier: SpeechLanguage.Earlier(mic: nil, system: guess("de", 0.9)))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "tr", source: .borrowed))
    }

    func testM3OwnEarlierLanguageComesBeforeTheOtherTracksSureOne() {
        // M10 deep review M3: a mic sure of German earlier doesn't turn Turkish because the system is sure of it now.
        let result = SpeechLanguage.choose(
            mic: guess("en", 0.2), system: guess("tr", 0.8),
            earlier: SpeechLanguage.Earlier(mic: guess("de", 0.9), system: nil))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "de", source: .borrowed))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: "tr", source: .heard))
    }

    func testM3AnUnsureGuessThatMatchesALenderStandsOverAnotherLender() {
        let result = SpeechLanguage.choose(
            mic: guess("en", 0.3), system: guess("tr", 0.9),
            earlier: SpeechLanguage.Earlier(mic: guess("en", 0.8), system: nil))
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: "en", source: .borrowed))
    }

    func testM3EarlierRemembersTheLatestSureGuessPerTrackOnly() {
        var earlier = SpeechLanguage.Earlier()
        earlier.add(mic: guess("de", 0.9), system: guess("tr", 0.9))
        earlier.add(mic: guess("en", 0.45), system: guess("fr", 0.5))
        XCTAssertEqual(earlier.mic, guess("de", 0.9), "an unsure guess doesn't replace it")
        XCTAssertEqual(earlier.system, guess("fr", 0.5))
    }

    func testNothingHeardLeavesItToWhisper() {
        let result = SpeechLanguage.choose(mic: nil, system: nil)
        XCTAssertEqual(result.mic, SpeechLanguage.Choice(code: nil, source: .none))
        XCTAssertEqual(result.system, SpeechLanguage.Choice(code: nil, source: .none))
    }

    func testATieBetweenTwoUnsureGuessesIsDecidedTheSameWayEveryTime() {
        let results = (0..<20).map { _ in SpeechLanguage.choose(mic: guess("en", 0.3), system: guess("de", 0.3)) }
        XCTAssertEqual(Set(results.map { $0.mic.code ?? "" }).count, 1)
        XCTAssertEqual(results[0].mic.code, results[0].system.code, "both tracks agree on the pick")
    }

    func testExactlyHalfIsSureAndJustUnderIsNot() {
        XCTAssertEqual(SpeechLanguage.confident, 0.5)
        let atHalf = SpeechLanguage.choose(mic: guess("de", 0.5), system: guess("en", 0.1))
        XCTAssertEqual(atHalf.mic.source, .heard)
        XCTAssertEqual(atHalf.system, SpeechLanguage.Choice(code: "de", source: .borrowed))
        let under = SpeechLanguage.choose(mic: guess("de", 0.4999), system: guess("en", 0.1))
        XCTAssertEqual(under.mic, SpeechLanguage.Choice(code: "de", source: .unsure))
        XCTAssertEqual(under.system, SpeechLanguage.Choice(code: "de", source: .unsure))
    }

    // MARK: combine

    func testCombineOfNothingIsNil() {
        XCTAssertNil(SpeechLanguage.combine([]))
    }

    func testCombinePicksTheLanguageWithMostTotalProbabilityAndAveragesOverAllWindows() throws {
        let result = try XCTUnwrap(SpeechLanguage.combine([guess("de", 0.8), guess("en", 0.3), guess("de", 0.6)]))
        XCTAssertEqual(result.code, "de")
        XCTAssertEqual(result.probability, 1.4 / 3, accuracy: 1e-9)
    }

    func testOneWindowOfAnotherLanguageDoesNotWinOnVotesAlone() throws {
        // Two weak German windows lose to one strong English one by total probability.
        let result = try XCTUnwrap(SpeechLanguage.combine([guess("de", 0.2), guess("de", 0.2), guess("en", 0.9)]))
        XCTAssertEqual(result.code, "en")
    }

    func testCombineTiesGoToTheEarlierCodeWhateverTheOrder() throws {
        let a = try XCTUnwrap(SpeechLanguage.combine([guess("en", 0.5), guess("de", 0.5)]))
        let b = try XCTUnwrap(SpeechLanguage.combine([guess("de", 0.5), guess("en", 0.5)]))
        XCTAssertEqual(a.code, "de")
        XCTAssertEqual(b.code, "de")
    }

    // MARK: valid

    func testValidAcceptsKnownCodesAnyCaseAndTrimsSpaces() {
        XCTAssertEqual(SpeechLanguage.valid("de"), "de")
        XCTAssertEqual(SpeechLanguage.valid(" DE "), "de")
        XCTAssertEqual(SpeechLanguage.valid("zh"), "zh")
        XCTAssertNil(SpeechLanguage.valid("xx"))
        XCTAssertNil(SpeechLanguage.valid(""))
        XCTAssertNil(SpeechLanguage.valid("german"))
        XCTAssertNil(SpeechLanguage.valid("de,tr"))
    }

    // MARK: SpeechPin

    func testParsingOneCode() {
        XCTAssertEqual(SpeechPin(parsing: "de"), SpeechPin("de"))
        XCTAssertEqual(SpeechPin(parsing: "de")?.second, nil)
    }

    func testParsingTwoCodesWithCaseAndSpaces() {
        XCTAssertEqual(SpeechPin(parsing: "de,tr"), SpeechPin("de", second: "tr"))
        XCTAssertEqual(SpeechPin(parsing: "DE , tr"), SpeechPin("de", second: "tr"))
    }

    func testTheSameCodeTwiceIsJustOne() {
        let pin = SpeechPin(parsing: "de,de")
        XCTAssertEqual(pin?.main, "de")
        XCTAssertNil(pin?.second)
        XCTAssertEqual(pin?.codes, ["de"])
    }

    func testParsingRefusesThreeEmptyTrailingCommaAndUnknown() {
        for bad in ["de,tr,fr", "", " ", "de,", ",de", "xx", "de,xx", "xx,de", ",", "de;tr", "de tr"] {
            XCTAssertNil(SpeechPin(parsing: bad), "\"\(bad)\"")
        }
    }

    func testInitFromSettingsLeavesOutUnknownCodes() {
        XCTAssertEqual(SpeechPin(main: "de", second: "xx"), SpeechPin("de"))
        XCTAssertEqual(SpeechPin(main: "de", second: "tr"), SpeechPin("de", second: "tr"))
        XCTAssertEqual(SpeechPin(main: "DE", second: nil), SpeechPin("de"))
        XCTAssertNil(SpeechPin(main: "xx", second: "de"), "a bad main is no pin")
        XCTAssertNil(SpeechPin(main: nil, second: "de"), "a second without a main is nothing")
        XCTAssertNil(SpeechPin(main: nil, second: nil))
        XCTAssertNil(SpeechPin(main: "", second: "de"))
    }

    func testCodesAndTextRoundTrip() throws {
        let pin = SpeechPin("de", second: "tr")
        XCTAssertEqual(pin.codes, ["de", "tr"])
        XCTAssertEqual(pin.text, "de,tr")
        XCTAssertEqual(SpeechPin(parsing: pin.text), pin)
        XCTAssertEqual(SpeechPin("de").text, "de")
    }

    // MARK: Choices both front ends show

    func testEveryCommonChoiceIsValidAndTitled() {
        XCTAssertFalse(SpeechLanguageChoice.common.isEmpty)
        for choice in SpeechLanguageChoice.common {
            XCTAssertTrue(SpeechLanguageChoice.isValid(choice.code), choice.code)
            XCTAssertFalse(choice.title(locale: Locale(identifier: "en")).isEmpty)
        }
        XCTAssertEqual(SpeechLanguageChoice(code: "de").title(locale: Locale(identifier: "en")), "German")
        XCTAssertFalse(SpeechLanguageChoice.isValid("xx"))
        XCTAssertFalse(SpeechLanguageChoice.isValid("DE"), "only the code as Whisper writes it")
    }
}
