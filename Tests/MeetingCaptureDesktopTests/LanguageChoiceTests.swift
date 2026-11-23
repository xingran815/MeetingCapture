import XCTest

@testable import MeetingCaptureCore
@testable import MeetingCaptureDesktop

/// M10 in the app: who can pick a language for one re-run.
@MainActor
final class LanguageChoiceTests: AppModelTestCase {

    func testAnEnglishOnlyModelCannotChooseALanguage() {
        for id in ["openai_whisper-base.en", "openai_whisper-small.en", "openai_whisper-tiny.en"] {
            model.settings.whisperModel = id
            XCTAssertFalse(model.canChooseLanguage, id)
        }
    }

    func testMultilingualModelsCan() {
        for id in ["openai_whisper-small", "openai_whisper-medium", "openai_whisper-large-v3-v20240930_626MB"] {
            model.settings.whisperModel = id
            XCTAssertTrue(model.canChooseLanguage, id)
        }
    }

    func testEveryLanguageTheMenuOffersIsOneWhisperKnows() {
        for choice in SpeechLanguageChoice.common {
            XCTAssertNotNil(SpeechPin(parsing: choice.code), choice.code)
            for other in SpeechLanguageChoice.common where other != choice {
                XCTAssertNotNil(SpeechPin(parsing: "\(choice.code),\(other.code)"))
            }
        }
    }
}
