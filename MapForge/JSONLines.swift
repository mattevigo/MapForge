import Foundation

/// A log file as its lines: the one place that decides what "line *n*" of a JSONL file is.
///
/// The readers and the rewrite both split here, so an index the Log View hands out names the
/// same bytes the rewrite replaces — the readers drop what they cannot decode, and an index
/// into what they *kept* would name the wrong line in any file holding one they did not.
enum JSONLines {
    /// Every non-empty line of `data`, without its newline, exactly as written.
    static func lines(of data: Data) -> [Data] {
        data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
    }

    /// The lines of the file at `url`, or none when there is no file.
    static func lines(at url: URL, fileManager: FileManager = .default) throws -> [Data] {
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        return lines(of: try Data(contentsOf: url))
    }

    /// Every line of the file at `url` that decodes as `type`, with its place among the
    /// file's lines — the address the DM's edits are made at (ADR-0038). The places of lines
    /// that could not be decoded are skipped, not renumbered.
    static func decoded<Line: Decodable>(_ type: Line.Type, at url: URL,
                                         decoder: JSONDecoder,
                                         fileManager: FileManager = .default)
        throws -> [(index: Int, line: Line)] {
        try lines(at: url, fileManager: fileManager)
            .enumerated()
            .compactMap { index, data in
                (try? decoder.decode(type, from: data)).map { (index, $0) }
            }
    }

    /// Rewrites the file at `url` as `edit` leaves its lines (ADR-0038).
    ///
    /// Atomic — a new file written beside it and moved into place — so a crash mid-edit leaves
    /// the old file or the new one, never half of each. Every line `edit` does not touch is
    /// written back byte for byte, the ones no reader of this version can decode included:
    /// an edit to one Line must not be the thing that loses another.
    static func rewrite(_ url: URL, _ edit: (inout [Data]) throws -> Void) throws {
        var lines = try lines(at: url)
        try edit(&lines)
        var data = Data()
        for line in lines {
            data.append(line)
            data.append(0x0A)
        }
        try data.write(to: url, options: .atomic)
    }

    /// `rewrite(_:_:)` for a file a writer holds open to append to.
    ///
    /// The file is replaced, not written into, so `handle` would go on appending to the old
    /// one — a file nobody can see. It is closed first and reopened, at its end, on whatever
    /// is there afterwards, the edit refused or not.
    static func rewrite(_ url: URL, reopening handle: inout FileHandle,
                        _ edit: (inout [Data]) throws -> Void) throws {
        try handle.close()
        defer {
            if let reopened = try? FileHandle(forWritingTo: url) {
                _ = try? reopened.seekToEnd()
                handle = reopened
            }
        }
        try rewrite(url, edit)
    }
}
