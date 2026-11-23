import Foundation

/// What a processing run did, so a bad transcript can be looked into afterwards: the model, the
/// language each track was heard as and how sure that was, what echo removal did, how long each
/// step took, and what failed. One JSON object per line in
/// `~/Library/Logs/MeetingCapture/meetingcapture.log`, 0600.
///
/// It never holds words from a recording, a title, a path, a note or an error's message, and the
/// types enforce that: a text value must be one short plain token, or it's written as `other`.
/// A problem with the log never fails a run, so every write error is dropped.
public struct RunLog: Sendable {

    enum Value: Sendable {
        case int(Int)
        case seconds(Double)
        /// 0…1, two decimals.
        case share(Double)
        case flag(Bool)
        /// A model id, a language code, a stage or a type name. Never free text.
        case token(String)
    }

    static let fileName = "meetingcapture.log"
    static let oldFileName = "meetingcapture.1.log"
    /// Past this the file becomes `meetingcapture.1.log`, replacing the one before.
    static let defaultLimit = 1_000_000

    public let folder: URL
    let limit: Int
    let clock: @Sendable () -> Date

    init(
        folder: URL, limit: Int = RunLog.defaultLimit, clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.limit = limit
        self.clock = clock
    }

    public static var defaultFolder: URL {
        AppHome.url().appendingPathComponent("Library/Logs/MeetingCapture")
    }

    /// The user's log. Nil inside a unit test process, so tests never write to the real one.
    public static var standard: RunLog? {
        NSClassFromString("XCTestCase") == nil ? RunLog(folder: defaultFolder) : nil
    }

    public var file: URL { folder.appendingPathComponent(Self.fileName) }

    /// One short plain word: letters, digits, `.`, `_` and `-`.
    static func token(_ text: String) -> String {
        let plain = text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        return plain && !text.isEmpty && text.count <= 64 ? text : "other"
    }

    /// A recording's name only when it's the one the app gives. A name the user chose could be a
    /// person's.
    static func recording(_ base: URL) -> Value {
        let name = base.lastPathComponent
        let isOurs = name.range(of: #"^(meeting_)?\d{8}_\d{6}$"#, options: .regularExpression) != nil
        return .token(isOurs ? name : "named")
    }

    /// An error's type, domain and code; its message can quote a path or a model's reply.
    static func fields(for error: Error) -> [String: Value] {
        let ns = error as NSError
        return [
            "error": .token(String(describing: type(of: error))),
            "domain": .token(ns.domain), "code": .int(ns.code),
        ]
    }

    func write(_ event: String, _ fields: [String: Value] = [:]) {
        var object: [String: Any] = [:]
        for (key, value) in fields {
            switch value {
            case .int(let n): object[key] = n
            case .seconds(let s): object[key] = Self.rounded(s, 10)
            case .share(let p): object[key] = Self.rounded(p, 100)
            case .flag(let on): object[key] = on
            case .token(let text): object[key] = Self.token(text)
            }
        }
        object["at"] = ISO8601DateFormatter().string(from: clock())
        object["event"] = Self.token(event)
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        append(line)
    }

    /// JSON can't hold NaN or infinity, and one bad number shouldn't cost the line.
    private static func rounded(_ number: Double, _ scale: Double) -> NSDecimalNumber {
        guard number.isFinite else { return -1 }
        return NSDecimalNumber(string: String(format: scale == 100 ? "%.2f" : "%.1f", number))
    }

    /// The app and the terminal can write at once, so the file is locked, and one line is one write.
    private func append(_ line: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Never through a link someone put in its place.
        let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return }
        var info = stat()
        let before = fstat(fd, &info) == 0 ? info.st_size : -1
        let written = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        // A full disk takes part of a line, and the next one would run into it.
        if written != line.count, before >= 0 { ftruncate(fd, before) }
        if fstat(fd, &info) == 0, info.st_size > off_t(limit) {
            // Only if the name is still this file: another process may have turned it over already.
            var named = stat()
            if lstat(file.path, &named) == 0, named.st_ino == info.st_ino {
                _ = rename(file.path, folder.appendingPathComponent(Self.oldFileName).path)
            }
        }
    }
}
