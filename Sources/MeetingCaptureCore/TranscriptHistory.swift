import Foundation

/// A re-run replaces `<base>.txt`, and a worse one used to leave no way back (M10). The transcript
/// it replaces is kept as `<base>.previous-1.txt`, then `-2`, up to 9. They are fixed names, so
/// Move to Trash finds them without matching (D-44).
enum TranscriptHistory {

    static let suffixes = (1...9).map { ".previous-\($0).txt" }

    /// Copies the transcript at `<base>.txt` aside before `new` replaces it, and returns the copy.
    /// Nil if there's nothing to keep: no transcript, an empty one, or the same text. Once all nine
    /// are taken the last one is replaced, so the first transcripts, the hardest to make again
    /// after the WAV is gone, stay.
    ///
    /// Throws rather than letting the caller overwrite a transcript that couldn't be kept.
    @discardableResult
    static func keep(base: URL, replacedBy new: String) throws -> URL? {
        let current = base.appendingPathExtension("txt")
        let fm = FileManager.default
        guard fm.fileExists(atPath: current.path) else { return nil }
        let old = try Data(contentsOf: current)
        guard !isBlank(String(decoding: old, as: UTF8.self)), old != Data(new.utf8) else { return nil }
        let dir = base.deletingLastPathComponent()
        let slots = suffixes.map { dir.appendingPathComponent(base.lastPathComponent + $0) }
        // Written whole under a name of its own first, so a full disk leaves no half transcript that
        // looks like a kept one.
        let temporary = dir.appendingPathComponent(".\(base.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temporary) }
        try old.write(to: temporary, options: .withoutOverwriting)
        // A transcript the user made private stays private in its copy.
        if let mode = try? fm.attributesOfItem(atPath: current.path)[.posixPermissions] {
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
        }
        // Refuses a slot that's taken, even by a dangling link or by another process just now.
        for slot in slots {
            if renamex_np(temporary.path, slot.path, UInt32(RENAME_EXCL)) == 0 { return slot }
            // A disk that can't rename that way (some network and USB ones) says so instead of EEXIST.
            let refused = errno
            var info = stat()
            if refused != EEXIST, lstat(slot.path, &info) != 0, rename(temporary.path, slot.path) == 0 { return slot }
        }
        let last = slots[slots.count - 1]
        guard rename(temporary.path, last.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: last.path])
        }
        return last
    }

    struct NoWords: Error, LocalizedError {
        var errorDescription: String? { "No words were found, so the earlier transcript was left as it is." }
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func hasWords(base: URL) -> Bool {
        (try? String(contentsOf: base.appendingPathExtension("txt"), encoding: .utf8)).map { !isBlank($0) } ?? false
    }
}
