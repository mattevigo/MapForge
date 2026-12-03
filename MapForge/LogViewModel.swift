import CoreGraphics
import Foundation

/// One row of the Log View: the evening flattened into things a DM reads, in the order they
/// happened.
///
/// Deliberately flat rather than a tree of Rounds holding Turns holding Changes. The view is a
/// `ScrollView` over a `ForEach` and nothing else, and the indentation that makes the grouping
/// visible is a property of the row rather than a shape the view has to walk. A tree would put
/// the ordering rules in two places — here and in the view's traversal — and ADR-0016's whole
/// point is that the order is decided once.
enum LogRow: Equatable {
    case sessionStarted(at: Date)
    case sessionEnded(at: Date)
    case comment(text: String, at: Date)
    case pawnMoved(label: String, distanceSquares: CGFloat, at: Date)

    /// A Roll outside a fight. Carries the same `Roll` the Combat Log's own row does, so
    /// the two sides of an Encounter's splice read identically — the wording lives in
    /// `LogRowText` and is shared rather than written twice.
    case savingThrow(label: String, ability: Ability, roll: Roll, at: Date)
    case abilityCheck(label: String, skill: Skill, roll: Roll, at: Date)

    /// A Character's shared numbers changed outside a fight, and a Long Rest (ADR-0037). The
    /// Character, not the Pawn the edit was made through, is what the row names: the wound is
    /// hers, on whichever Map.
    case characterChanged(CharacterNumbersMoved, at: Date)
    case longRest(characters: [CharacterNumbersMoved], at: Date)

    /// The Map changed. Synthetic: nothing records a switch, so this is inferred from two
    /// consecutive Lines disagreeing about their Map. See ADR-0016.
    case mapSeparator(path: String)

    case encounterStarted(map: String?, isLive: Bool)
    case encounterEnded

    /// The pointer resolved to nothing. Drawn rather than skipped: a fight that silently
    /// vanishes leaves a gap nobody can see.
    case encounterUnreadable(map: String?, logFile: String)

    case roundHeading(round: Int)
    case turn(combatantName: String)
    case change(Change, combatantName: String)

    case correction(targetRound: Int, targetCombatantName: String)
    case correctionChange(Change, combatantName: String)

    /// A Correction naming a Turn that is not in the file. `CombatLogFold` ignores these,
    /// which is right for computing state and wrong for reading history.
    case orphanCorrection(targetRound: Int)

    /// Whose Turn it is right now, at the foot of a live fight.
    ///
    /// The Turns above it are the ones that have *ended* — a Turn writes its line when it is
    /// over — so without this the Combatant currently acting is the one person the log does
    /// not mention.
    case liveTurn(round: Int, combatantName: String)

    /// A Line this version cannot read, or one that would not parse at all. Position is the
    /// only fact it has left — `SessionLine.unrecognised` keeps no timestamp.
    case unreadableLine

    // Deliberately not `Identifiable`. The log is rebuilt wholesale on every append and rows
    // are never diffed across reads, so the view identifies them by position —
    // `ForEach(Array(rows.enumerated()), id: \.offset)` — and an id on the row itself would
    // be a second answer to a question the view has already answered.
}

/// How deep a row sits: Rounds hold Turns, Turns hold Changes.
///
/// A property of the row rather than a shape the view walks, so the grouping and the order are
/// decided in the same pass.
extension LogRow {
    var indent: Int {
        switch self {
        case .turn, .liveTurn, .correction, .orphanCorrection: 1
        case .change, .correctionChange: 2
        default: 0
        }
    }
}

/// A row of the Log View and, when the DM may change or remove its Line, where that Line is.
///
/// Beside the row rather than inside it: `LogRow` is what a Line *says*, compared by value
/// throughout, and where it sits in a file is not part of that.
struct AddressedLogRow: Equatable {
    var row: LogRow
    var target: LogEditTarget?
}

/// Reads an evening: a Session Log, and the Combat Logs it points at, as one list of rows.
///
/// The rules are ADR-0016's. File order throughout, no timestamp is ever compared, each
/// Encounter's Turns spliced into the hole its pointer marks — and Corrections moved beneath
/// the Turn they target, which is the one deliberate departure and the thing ADR-0010 bought
/// append-only Corrections for.
struct LogViewModel {
    private let combatReader: CombatLogReader
    private let sessionReader: SessionLogReader
    private let fileManager: FileManager

    init(sessionReader: SessionLogReader = SessionLogReader(),
         combatReader: CombatLogReader = CombatLogReader(),
         fileManager: FileManager = .default) {
        self.sessionReader = sessionReader
        self.combatReader = combatReader
        self.fileManager = fileManager
    }

    /// The evening as rows.
    ///
    /// `liveEncounterLines` is the running fight's lines, which the Encounter holds in memory
    /// and has not necessarily flushed. Passing them is what lets a Turn appear the moment it
    /// ends rather than at the next read of the file. `livePendingChanges` is the Turn still
    /// running — ADR-0008's write-behind buffer, on no disk yet — drawn beneath whose Turn it
    /// is, so the hit typed a moment ago is not the one thing the log leaves out.
    func rows(sessionLogAt url: URL,
              workspace: Workspace,
              liveEncounterLines: [LogLine] = [],
              livePendingChanges: [Change] = []) -> [LogRow] {
        addressedRows(sessionLogAt: url, workspace: workspace,
                liveEncounterLines: liveEncounterLines,
                livePendingChanges: livePendingChanges).map(\.row)
    }

    /// The evening as rows, each with the address of its Line when the DM may edit it.
    func addressedRows(sessionLogAt url: URL,
                 workspace: Workspace,
                 liveEncounterLines: [LogLine] = [],
                 livePendingChanges: [Change] = []) -> [AddressedLogRow] {
        let fileLines = (try? sessionReader.readAddressed(at: url)) ?? []
        let lines = fileLines.map(\.line)
        let liveIndex = Self.unclosedEncounterIndex(in: lines)
        var evening: [AddressedLogRow] = []
        var currentMap: String?
        var hasSeenMap = false

        /// A row with nothing of the DM's to edit.
        func append(_ rows: [LogRow]) { evening += rows.map { AddressedLogRow(row: $0) } }
        /// A row whose Line the DM may edit, addressed by its place in the file.
        func append(_ row: LogRow, line fileIndex: Int) {
            evening.append(AddressedLogRow(row: row, target: .sessionLine(index: fileIndex)))
        }

        for (index, (fileIndex, line)) in fileLines.enumerated() {
            // A Map change is inferred, never recorded. The first Line establishes the Map
            // rather than announcing it: a separator above the opening line would be a change
            // from nothing.
            if let map = line.map {
                if hasSeenMap, currentMap != map { append([.mapSeparator(path: map)]) }
                currentMap = map
                hasSeenMap = true
            }

            switch line {
            case let .sessionStarted(at):
                append([.sessionStarted(at: at)])
            case let .sessionEnded(at):
                append([.sessionEnded(at: at)])
            case let .comment(text, _, _, at):
                append(.comment(text: text, at: at), line: fileIndex)
            case let .pawnMoved(_, label, _, _, _, distance, at):
                append(.pawnMoved(label: label, distanceSquares: distance, at: at), line: fileIndex)
            case let .savingThrow(_, label, _, ability, roll, at):
                append(.savingThrow(label: label, ability: ability, roll: roll, at: at), line: fileIndex)
            case let .abilityCheck(_, label, _, skill, roll, at):
                append(.abilityCheck(label: label, skill: skill, roll: roll, at: at), line: fileIndex)
            case let .encounterStarted(map, logFile, _):
                // The live fight is the one pointer nothing closes: the Session Log falls
                // silent for a fight's whole extent (ADR-0014), so a pointer with no close
                // after it is the fight happening now.
                let isLive = !liveEncounterLines.isEmpty && index == liveIndex
                evening += encounterRows(map: map, logFile: logFile, workspace: workspace,
                                        liveLines: isLive ? liveEncounterLines : [],
                                        pending: isLive ? livePendingChanges : [])
            case .encounterEnded:
                append([.encounterEnded])
            case let .characterChanged(numbers, _, _, _, at):
                append(.characterChanged(numbers, at: at), line: fileIndex)
            case let .longRest(_, _, characters, at):
                append(.longRest(characters: characters, at: at), line: fileIndex)
            case .unrecognised:
                append([.unreadableLine])
            }
        }
        return evening
    }

    /// The pointer no `encounterEnded` closes, if there is one.
    ///
    /// Walked forwards once, tracking the open pointer and clearing it on each close, rather
    /// than asking of each pointer "is there any close after me" — that question answers
    /// correctly only for a file whose opens and closes alternate perfectly, and says
    /// "finished" for every pointer the moment a stray close appears anywhere later.
    private static func unclosedEncounterIndex(in lines: [SessionLine]) -> Int? {
        var open: Int?
        for (index, line) in lines.enumerated() {
            switch line {
            case .encounterStarted: open = index
            case .encounterEnded: open = nil
            default: continue
            }
        }
        return open
    }

    /// One fight: its pointer row, then its Turns, then whatever closes it.
    private func encounterRows(map: String?, logFile: String, workspace: Workspace,
                               liveLines: [LogLine], pending: [Change]) -> [AddressedLogRow] {
        let logURL = SessionMapPath.resolve(map, in: workspace)
            .map { StatsStore.combatDirectory(forMapAt: $0).appendingPathComponent(logFile) }

        // A live fight is read from memory: its last Turn may not be on disk yet, and the
        // Encounter is the authority on a fight still running. Its rows are addressed by
        // where each line sits in the file, which only means something while the file and
        // the fight agree line for line; when they do not, nothing is offered for editing.
        if !liveLines.isEmpty {
            let onDisk = logURL.flatMap { try? combatReader.readAddressed(at: $0) }
            let agrees = onDisk.map { disk in
                disk.count == liveLines.count
                    && zip(disk, liveLines).allSatisfy { $0.line.isSameOnDisk(as: $1) }
            } ?? false
            return [AddressedLogRow(row: .encounterStarted(map: map, isLive: true))]
                + Self.addressedCombatRows(liveLines,
                                     addresses: agrees ? onDisk?.map(\.index) : nil,
                                     logFile: logURL)
                + Self.addressedLiveTurnRows(liveLines, pending: pending)
        }
        // Missing or unparseable is unreadable; **empty is not**. A fight the DM stopped
        // before anyone took a Turn wrote a real file with nothing in it, and reporting that
        // as an error would be the silent drop this view exists to avoid, wearing a warning's
        // clothes.
        guard let logURL,
              fileManager.fileExists(atPath: logURL.path),
              let addressed = try? combatReader.readAddressed(at: logURL) else {
            return [AddressedLogRow(row: .encounterUnreadable(map: map, logFile: logFile))]
        }
        return [AddressedLogRow(row: .encounterStarted(map: map, isLive: false))]
            + Self.addressedCombatRows(addressed.map(\.line), addresses: addressed.map(\.index),
                                 logFile: logURL)
    }

    /// Whose Turn it is, for a fight still running, and what has happened in it so far.
    ///
    /// Folded from the same lines the rows came from rather than read off the `Encounter`:
    /// the fold is what decides whose Turn it is everywhere else in this app, and a second
    /// answer computed differently would be a second truth. The buffered Changes read exactly
    /// as an ended Turn's do — the live Turn is a Turn whose line is not on disk yet.
    static func liveTurnRows(_ lines: [LogLine], pending: [Change] = []) -> [LogRow] {
        let state = CombatLogFold.fold(lines)
        guard !state.hasEnded, let active = state.activeCombatantID else { return [] }
        let names = CombatantNames(lines, pending: pending)
        return [.liveTurn(round: state.round,
                          combatantName: state.name(of: active) ?? String(localized: "Unknown Combatant"))]
            + pending.map { .change($0, combatantName: names.name(of: $0.combatantID)) }
    }

    /// The same rows, each buffered Change the DM may edit addressed by its place in the
    /// buffer (ADR-0038).
    static func addressedLiveTurnRows(_ lines: [LogLine], pending: [Change]) -> [AddressedLogRow] {
        let rows = liveTurnRows(lines, pending: pending)
        guard !rows.isEmpty else { return [] }
        return [AddressedLogRow(row: rows[0])] + zip(rows.dropFirst(), pending.indices).map { row, index in
            AddressedLogRow(row: row,
                     target: pending[index].canBeRemoved
                        ? .pendingChange(index: index, expected: pending[index]) : nil)
        }
    }

    /// A Combat Log as rows: Rounds grouping Turns, Turns grouping Changes, Corrections drawn
    /// beneath the Turn they name.
    static func combatRows(_ lines: [LogLine]) -> [LogRow] {
        addressedCombatRows(lines, addresses: nil, logFile: nil).map(\.row)
    }

    /// The same rows, each Change the DM may edit addressed by `addresses[i]` — line *i*'s
    /// place in the file at `logFile` — and its place in that line. Nothing is addressed
    /// without both.
    static func addressedCombatRows(_ lines: [LogLine], addresses: [Int]?,
                              logFile: URL?) -> [AddressedLogRow] {
        let names = CombatantNames(lines)

        func changeRows(_ changes: [Change], line: Int,
                        as row: (Change, String) -> LogRow) -> [AddressedLogRow] {
            changes.enumerated().map { offset, change in
                var target: LogEditTarget?
                if let address = addresses?[line], let logFile, change.canBeRemoved {
                    target = .combatChange(logFile: logFile, line: address, change: offset)
                }
                return AddressedLogRow(row: row(change, names.name(of: change.combatantID)),
                                       target: target)
            }
        }

        // Gathered first so a Correction can be drawn under its Turn in one pass. Keyed as the
        // fold keys them, so the two agree about what a Correction targets.
        var corrections: [TurnKey: [(round: Int, line: Int, changes: [Change])]] = [:]
        for case let (line, .correction(round, combatantID, changes, _)) in lines.enumerated() {
            corrections[TurnKey(round: round, combatantID: combatantID), default: []]
                .append((round, line, changes))
        }

        var rows: [AddressedLogRow] = []
        var round: Int?
        var targeted: Set<TurnKey> = []

        for (index, line) in lines.enumerated() {
            switch line {
            case .encounterStarted:
                continue
            case let .turn(turnRound, combatantID, changes, _):
                if round != turnRound {
                    rows.append(AddressedLogRow(row: .roundHeading(round: turnRound)))
                    round = turnRound
                }
                let name = names.name(of: combatantID)
                // An empty Turn still appears: a run of them is the answer to "when did the
                // ogre stop doing anything", and hiding them makes the Round's count wrong.
                rows.append(AddressedLogRow(row: .turn(combatantName: name)))
                rows += changeRows(changes, line: index) { .change($0, combatantName: $1) }

                let key = TurnKey(round: turnRound, combatantID: combatantID)
                for correction in corrections[key] ?? [] {
                    rows.append(AddressedLogRow(row: .correction(targetRound: correction.round,
                                                          targetCombatantName: name)))
                    rows += changeRows(correction.changes, line: correction.line) {
                        .correctionChange($0, combatantName: $1)
                    }
                }
                targeted.insert(key)
            case let .correction(round, combatantID, _, _):
                // Drawn where the file put it only when its Turn never arrives. A Correction
                // whose Turn exists was already drawn beneath it.
                if !targeted.contains(TurnKey(round: round, combatantID: combatantID)) {
                    rows.append(AddressedLogRow(row: .orphanCorrection(targetRound: round)))
                }
            case .encounterEnded:
                continue
            }
        }
        return rows
    }

    /// How a Turn is addressed, and how a Correction names the Turn it amends.
    private struct TurnKey: Hashable {
        let round: Int
        let combatantID: UUID
    }
}

/// Every name a Combat Log knows, from its opening snapshot and from whoever joined later.
///
/// A Turn carries a `combatantID` and no name — the names are on `encounterStarted`'s snapshot
/// and on each `combatantJoined`. An ID that resolves to nothing is named as unknown rather
/// than blank: a row with no name reads as a bug, and a fight whose roster was written by a
/// later version should still be legible.
struct CombatantNames {
    private var names: [UUID: String] = [:]

    /// `pending` is the open Turn's buffer, learnt from after every written line, as the
    /// fold applies it.
    init(_ lines: [LogLine], pending: [Change] = []) {
        for line in lines {
            switch line {
            case let .encounterStarted(_, _, combatants):
                for combatant in combatants { names[combatant.id] = combatant.name }
            case let .turn(_, _, changes, _), let .correction(_, _, changes, _):
                learn(from: changes)
            case .encounterEnded:
                continue
            }
        }
        learn(from: pending)
    }

    private mutating func learn(from changes: [Change]) {
        for change in changes {
            switch change {
            case let .combatantJoined(id, name, _, _, _):
                names[id] = name
            // A Roll can be the only line that names its Pawn: one kept off the
            // roster never joins and is in no snapshot, yet it rolls.
            case let .savingThrow(id, name, _, _), let .abilityCheck(id, name, _, _):
                // `updateValue` only if absent: a Combatant who joined under a name
                // keeps it, and a Pawn renamed mid-fight does not rewrite history.
                if names[id] == nil { names[id] = name }
            default:
                continue
            }
        }
    }

    func name(of id: UUID?) -> String {
        guard let id else { return "—" }
        return names[id] ?? String(localized: "Unknown Combatant")
    }
}

private extension SessionLine {
    /// The Map this Line names, or nil for the Lines that name none.
    ///
    /// Doubly optional at the source — a Line may carry no Map, and three Lines have no Map
    /// field at all — which is flattened here because a Map separator wants one question
    /// answered: does this Line say what Map it happened on?
    var map: String? {
        switch self {
        case let .comment(_, map, _, _): map
        case let .pawnMoved(_, _, map, _, _, _, _): map
        case let .savingThrow(_, _, map, _, _, _): map
        case let .abilityCheck(_, _, map, _, _, _): map
        case let .encounterStarted(map, _, _): map
        case let .encounterEnded(map, _): map
        case let .characterChanged(_, _, _, map, _): map
        // A rest is taken in the roster, not on a Map, so it changes no Map either.
        case .sessionStarted, .sessionEnded, .longRest, .unrecognised: nil
        }
    }
}
