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
}
