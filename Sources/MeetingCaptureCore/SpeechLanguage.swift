import Foundation
import WhisperKit

/// A language WhisperKit heard, and how sure it was (0…1).
struct LanguageGuess: Equatable, Sendable {
    let code: String
    let probability: Double
}

/// Which language each track is transcribed in. Whisper takes one language for a whole track, and
/// a wrong one costs the whole track: German heard as English came back as English sentences and
/// `[Speaking German]`, from a guess it was 27% sure of (M10).
enum SpeechLanguage {

    /// Under this a guess isn't used on its own. The bad guess was 0.27 and the right ones on the
    /// same call 0.73 to 0.87, so this sits between; other calls may differ.
    static let confident = 0.5

    enum Source: String, Sendable { case pinned, heard, borrowed, unsure, none }

    struct Choice: Equatable, Sendable {
        /// Nil leaves it to WhisperKit, window by window.
        let code: String?
        let source: Source
    }

    /// What each track was last heard as for sure, in earlier parts.
    struct Earlier: Equatable, Sendable {
        var mic: LanguageGuess?
        var system: LanguageGuess?

        mutating func add(mic: LanguageGuess?, system: LanguageGuess?) {
            if let sure = SpeechLanguage.sure(mic) { self.mic = sure }
            if let sure = SpeechLanguage.sure(system) { self.system = sure }
        }
    }

    private static func sure(_ guess: LanguageGuess?) -> LanguageGuess? {
        guess.flatMap { $0.probability >= confident ? $0 : nil }
    }

    /// An unsure track takes a language that was heard for sure: its own in an earlier part, then the
    /// other track's in this part, then the other track's earlier one. If its own guess is any of
    /// those, the guess stands. With no sure one anywhere, both take the likelier guess, because two
    /// people on a call mostly share a language.
    static func choose(
        mic: LanguageGuess?, system: LanguageGuess?, earlier: Earlier = Earlier()
    ) -> (mic: Choice, system: Choice) {
        let likeliest = [mic, system].compactMap { $0 }.max { $0.probability < $1.probability }
        func choice(_ own: LanguageGuess?, lenders: [LanguageGuess?]) -> Choice {
            if let own = sure(own) { return Choice(code: own.code, source: .heard) }
            let lenders = lenders.compactMap { $0 }
            if let lent = lenders.first(where: { $0.code == own?.code }) ?? lenders.first {
                return Choice(code: lent.code, source: .borrowed)
            }
            if let likeliest { return Choice(code: likeliest.code, source: .unsure) }
            return Choice(code: nil, source: .none)
        }
        return (
            choice(mic, lenders: [earlier.mic, sure(system), earlier.system]),
            choice(system, lenders: [earlier.system, sure(mic), earlier.mic])
        )
    }

    /// One guess from several windows of a track: the language with the most total probability,
    /// as sure as its share of all windows.
    static func combine(_ windows: [LanguageGuess]) -> LanguageGuess? {
        guard !windows.isEmpty else { return nil }
        var totals: [String: Double] = [:]
        for window in windows { totals[window.code, default: 0] += window.probability }
        // Ties go to the earlier code, so a run is repeatable.
        guard let best = totals.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        return LanguageGuess(code: best.key, probability: best.value / Double(windows.count))
    }

    // MARK: Choosing one by hand

    /// A code Whisper knows, such as `de`, or nil.
    static func valid(_ code: String) -> String? {
        let code = code.trimmingCharacters(in: .whitespaces).lowercased()
        return Constants.languageCodes.contains(code) ? code : nil
    }
}

/// The languages the user chose, instead of detecting one. With two, every phrase is transcribed in
/// both and the surer version kept (M10).
public struct SpeechPin: Equatable, Sendable {
    public let main: String
    public let second: String?

    public init(_ main: String, second: String? = nil) {
        self.main = main
        self.second = second == main ? nil : second
    }

    /// From `de` or `de,tr`. Nil if a code isn't one Whisper knows, or there are more than two.
    public init?(parsing text: String) {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        let codes = parts.compactMap { SpeechLanguage.valid(String($0)) }
        guard !codes.isEmpty, codes.count == parts.count, codes.count <= 2 else { return nil }
        self.init(codes[0], second: codes.count == 2 ? codes[1] : nil)
    }

    /// From the settings. A code Whisper doesn't know, which an older version saved as typed, is
    /// left out, because Whisper reads it as English without saying so.
    init?(main: String?, second: String?) {
        guard let main = main.flatMap(SpeechLanguage.valid) else { return nil }
        self.init(main, second: second.flatMap(SpeechLanguage.valid))
    }

    /// Cantonese came with large-v3. An older model reads its code as the end of the text and
    /// transcribes nothing (M10 deep review). An English-only model ignores the choice.
    public func unknown(to model: String) -> String? {
        codes.contains("yue") && !model.contains("large-v3") && !WhisperModelCatalog.isEnglishOnly(model) ? "yue" : nil
    }

    public struct UnknownLanguage: Error, LocalizedError {
        let code: String
        let model: String
        public var errorDescription: String? {
            "\(model) doesn't know the language \(code). Choose a Large v3 model or another language."
        }
    }

    public var codes: [String] { [main] + (second.map { [$0] } ?? []) }

    /// What two languages cost against one, as both front ends say it. Measured 4.4 to 6.5 times on
    /// Large v3 Turbo, the slower on talk that switches inside sentences (D-117).
    public static let twoLanguageTime = "up to seven times as long"
    /// `de` or `de,tr`.
    public var text: String { codes.joined(separator: ",") }
}

/// A language both front ends offer, for the setting and for one re-run.
public struct SpeechLanguageChoice: Identifiable, Hashable, Sendable {
    public let code: String
    public var id: String { code }

    public init(code: String) { self.code = code }

    /// "German", in the Mac's own language.
    public func title(locale: Locale = .current) -> String {
        locale.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code
    }

    /// The common ones; any other code Whisper knows works in the terminal.
    public static let common = ["en", "de", "tr", "zh", "fr", "es", "it", "pt", "nl", "pl", "ru", "ja", "ko", "ar"]
        .map(SpeechLanguageChoice.init(code:))

    public static func isValid(_ code: String) -> Bool { SpeechLanguage.valid(code) == code }
}
