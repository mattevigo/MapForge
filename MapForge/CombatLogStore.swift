import Foundation

/// Shared naming for the JSONL files in a Map's combat folder.
enum CombatLogFile {
    static let fileExtension = "jsonl"

    /// `2026-09-11T143200Z.jsonl` — sortable as text, unique to the second, and legible.
    /// Colons are avoided: they are legal in a POSIX filename and a lifetime of trouble in
    /// every tool that handles one.
    static func name(startedAt date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "\(formatter.string(from: date)).\(fileExtension)"
    }

    /// The encoder every Log line is written with.
    ///
    /// Deliberately *not* pretty-printed, unlike every other store in this app: a newline
    /// inside an object would split it across two lines and the format would stop meaning
    /// anything. `.sortedKeys` keeps a line stable between runs, and `.withoutEscapingSlashes`
    /// keeps a DM's note readable.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension LogLine {
    /// Whether two lines would be written as the same bytes.
    ///
    /// Not `==`: the file keeps time to the second, and a line still in memory keeps the
    /// fraction it was made with, so a line read back is never equal to the one written. The
    /// bytes are the line's identity on disk, and on disk is where the DM's edit is made.
    func isSameOnDisk(as other: LogLine) -> Bool {
        let encoder = CombatLogFile.encoder()
        guard let mine = try? encoder.encode(self), let theirs = try? encoder.encode(other) else {
            return false
        }
        return mine == theirs
    }
}

/// Appends lines to one Encounter's Combat Log.
///
/// One line per call, flushed on every call. A Turn ending is the durability boundary the
/// whole format is built on — see `docs/adr/0008-combat-is-an-append-only-turn-log.md` — so
/// nothing here is debounced. The one rewrite is the DM's own edit from the Log View
/// (ADR-0038), and it goes through here so the handle appends to the file that replaced the
/// old one.
final class CombatLogWriter {
    /// The file this writer appends to. One per Encounter, named for when it started.
    let url: URL

    private var handle: FileHandle

    init(forMapAt mapURL: URL, startedAt: Date = Date(),
         fileManager: FileManager = .default) throws {
        let directory = StatsStore.combatDirectory(forMapAt: mapURL)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(CombatLogFile.name(startedAt: startedAt))
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    /// Reopens an existing Log to append to it — the writer a resumed fight needs.
    ///
    /// Seeks to the end and adds to what is there, so picking a Log up again is the same
    /// operation as starting it, minus creating the file.
    init(reopening url: URL) throws {
        self.url = url
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    deinit { try? handle.close() }

    /// Appends one line and flushes it. A crash after this returns has lost nothing.
    func append(_ line: LogLine) throws {
        var data = try CombatLogFile.encoder().encode(line)
        data.append(0x0A)
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    /// Rewrites the Log as `edit` leaves its lines (`JSONLines.rewrite`) — the DM's edit
    /// from the Log View, the one rewrite there is (ADR-0038).
    func rewrite(_ edit: (inout [Data]) throws -> Void) throws {
        try JSONLines.rewrite(url, reopening: &handle, edit)
    }

    func close() throws {
        try handle.close()
    }
}

/// Reads a Combat Log back.
struct CombatLogReader {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Every line of a Log, in the order they were written.
    ///
    /// A **truncated or malformed final line is dropped, not an error**: that is the crash
    /// case ADR-0008 accepts, and refusing to open the file would lose a whole session to
    /// save the last Turn of it. An absent file reads as no lines — a Map nobody has
    /// fought on.
    func read(at url: URL) throws -> [LogLine] {
        try readAddressed(at: url).map(\.line)
    }

    /// Every line this version can decode, with its place among the file's lines
    /// (`JSONLines.decoded`) — the address the DM's edits are made at (ADR-0038).
    func readAddressed(at url: URL) throws -> [(index: Int, line: LogLine)] {
        try JSONLines.decoded(LogLine.self, at: url, decoder: CombatLogFile.decoder(),
                              fileManager: fileManager)
    }

    /// Every Encounter fought on a Map, oldest first. The filenames sort as text because
    /// `CombatLogFile.name` is built so they do.
    func logURLs(forMapAt mapURL: URL) -> [URL] {
        let directory = StatsStore.combatDirectory(forMapAt: mapURL)
        let contents = (try? fileManager.contentsOfDirectory(at: directory,
                                                             includingPropertiesForKeys: nil)) ?? []
        return contents
            .filter { $0.pathExtension == CombatLogFile.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The most recent Encounter on a Map — the one to resume if it never ended.
    func newestLogURL(forMapAt mapURL: URL) -> URL? {
        logURLs(forMapAt: mapURL).last
    }
}
