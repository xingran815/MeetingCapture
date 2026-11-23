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
        guard !old.isEmpty, old != Data(new.utf8) else { return nil }
        let dir = base.deletingLastPathComponent()
        let slots = suffixes.map { dir.appendingPathComponent(base.lastPathComponent + $0) }
        // Not `fileExists`, which follows a link and calls a dangling one free.
        let free = slots.first { (try? fm.attributesOfItem(atPath: $0.path)) == nil }
        let slot = free ?? slots[slots.count - 1]
        try old.write(to: slot, options: free == nil ? .atomic : .withoutOverwriting)
        return slot
    }
}
