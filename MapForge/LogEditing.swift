import Foundation

/// Where a Line the DM can change or remove lives (ADR-0038).
///
/// Handed out by `LogViewModel` beside the row it draws, and handed back to
/// `AppState.editLog`. An index counts the file's lines as `JSONLines` splits them, so a line
/// no reader could decode still holds its place.
enum LogEditTarget: Equatable {
    /// A Line of the running Session's Log.
    case sessionLine(index: Int)
    /// One Change inside a Turn's or a Correction's line of the Combat Log at `logFile`.
    case combatChange(logFile: URL, line: Int, change: Int)
    /// One Change still in the open Turn's buffer, on no disk yet. Carries the Change it
    /// expects to find: the Turn can end while the Log View is open, and an index alone
    /// would then name whatever took its place.
    case pendingChange(index: Int, expected: Change)
}

/// What the DM did to a Line.
enum LineEdit: Equatable {
    /// Gone, and nothing says it was there.
    case remove
    /// A Comment's or a note's new text.
    case text(String)
    /// A Roll's face, Modifier and Difficulty Class. Who rolled, and what for, stay.
    case roll(Roll)
    /// A value Change's *after* — hit points, temporary or maximum hit points, armour class,
    /// exhaustion. Its *before* stays as written, and so does every later Change's
    /// (ADR-0038: an edit touches only the Line the DM edited).
    case number(Int?)
    /// Which Condition a Condition Change applied or removed.
    case condition(Condition)
    /// Whether a concentration Change began or ended concentration.
    case flag(Bool)
}

/// A Line that cannot take the edit asked of it: the file moved under the Log View, or the
/// edit does not fit the Line.
struct LineEditRefused: Error {}

/// Applies a `LineEdit` to a Session Log's lines.
///
/// Pure over the lines, so the rule is tested apart from any file. A Line is decoded, changed
/// and encoded again; every other line is never decoded at all.
enum SessionLogEditing {
    static func apply(_ edit: LineEdit, toLineAt index: Int, in lines: inout [Data]) throws {
        guard lines.indices.contains(index) else { throw LineEditRefused() }
        let line = try SessionLogFile.decoder().decode(SessionLine.self, from: lines[index])
        if edit == .remove {
            // Checked here and not only in the menu: an address gone stale must not take
            // the evening's opening line, or a fight's pointer, with it.
            guard line.canBeRemoved else { throw LineEditRefused() }
            lines.remove(at: index)
            return
        }
        guard let edited = line.applying(edit) else { throw LineEditRefused() }
        lines[index] = try SessionLogFile.encoder().encode(edited)
    }
}

extension SessionLine {
    /// Whether the DM may remove this Line (ADR-0038). The evening's and each fight's
    /// boundaries never: they are how a reader finds a fight inside an evening (ADR-0014,
    /// ADR-0016).
    var canBeRemoved: Bool {
        switch self {
        case .comment, .pawnMoved, .savingThrow, .abilityCheck, .characterChanged, .longRest:
            true
        case .sessionStarted, .sessionEnded, .encounterStarted, .encounterEnded, .unrecognised:
            false
        }
    }

    /// This Line with `edit` applied, keeping everything the edit does not name — its Map,
    /// its time, the Pawn beside it — or nil when the edit does not fit this kind of Line.
    func applying(_ edit: LineEdit) -> SessionLine? {
        switch (self, edit) {
        case let (.comment(_, map, pawnID, at), .text(text)):
            .comment(text: text, map: map, pawnID: pawnID, at: at)
        case let (.savingThrow(pawnID, label, map, ability, _, at), .roll(roll)):
            .savingThrow(pawnID: pawnID, label: label, map: map, ability: ability, roll: roll, at: at)
        case let (.abilityCheck(pawnID, label, map, skill, _, at), .roll(roll)):
            .abilityCheck(pawnID: pawnID, label: label, map: map, skill: skill, roll: roll, at: at)
        default:
            nil
        }
    }
}

/// What the Log View offers on a row whose Line the DM may edit (ADR-0038's table).
///
/// Every addressed row can be removed; this says whether **Change…** is offered too. Some Lines
/// can only go: a movement's endpoints are where the Pawn stands, and a Character's numbers
/// are set in the roster, not by rewriting the Line that once reported them.
extension LogRow {
    var canBeEdited: Bool {
        switch self {
        case .comment, .savingThrow, .abilityCheck: true
        case let .change(change, _), let .correctionChange(change, _): change.canBeEdited
        default: false
        }
    }
}

/// Which Changes in a Combat Log the DM may edit (ADR-0038's table).
///
/// The fight's shape — who joined, who was Benched, the Order, Initiative — is neither
/// changed nor removed: a join removed would leave Turns naming a Combatant the Log never
/// introduced. A movement can go but not change, because the Pawn stands where it stands.
extension Change {
    var canBeEdited: Bool {
        switch self {
        case .hpChanged, .tempHPChanged, .maxHPChanged, .acChanged, .exhaustionChanged,
             .conditionAdded, .conditionRemoved, .concentrationChanged, .noteAdded,
             .savingThrow, .abilityCheck:
            true
        case .moved, .initiativeChanged, .initiativeBonusChanged, .orderChanged,
             .combatantJoined, .combatantRemoved, .unrecognised:
            false
        }
    }

    var canBeRemoved: Bool {
        if case .moved = self { return true }
        return canBeEdited
    }

    /// This Change with `edit` applied, or nil when the edit does not fit it. Only the
    /// *after* moves; the *before* is what was written and stays so.
    func applying(_ edit: LineEdit) -> Change? {
        switch (self, edit) {
        case let (.hpChanged(id, from, _), .number(to)):
            .hpChanged(combatantID: id, from: from, to: to)
        case let (.maxHPChanged(id, from, _), .number(to)):
            .maxHPChanged(combatantID: id, from: from, to: to)
        case let (.tempHPChanged(id, from, _), .number(to?)):
            .tempHPChanged(combatantID: id, from: from, to: to)
        case let (.acChanged(id, from, _), .number(to?)):
            .acChanged(combatantID: id, from: from, to: to)
        case let (.exhaustionChanged(id, from, _), .number(to?)) where (0...6).contains(to):
            .exhaustionChanged(combatantID: id, from: from, to: to)
        case let (.conditionAdded(id, _), .condition(condition)):
            .conditionAdded(combatantID: id, condition: condition)
        case let (.conditionRemoved(id, _), .condition(condition)):
            .conditionRemoved(combatantID: id, condition: condition)
        case let (.concentrationChanged(id, _), .flag(isConcentrating)):
            .concentrationChanged(combatantID: id, isConcentrating: isConcentrating)
        case let (.noteAdded(id, _), .text(text)):
            .noteAdded(combatantID: id, text: text)
        case let (.savingThrow(id, name, ability, _), .roll(roll)):
            .savingThrow(combatantID: id, name: name, ability: ability, roll: roll)
        case let (.abilityCheck(id, name, skill, _), .roll(roll)):
            .abilityCheck(combatantID: id, name: name, skill: skill, roll: roll)
        default:
            nil
        }
    }
}

extension LogLine {
    /// This line with its `index`th Change edited or removed, or `.some(nil)` when the line
    /// itself goes: a Correction left with no Changes corrects nothing. A Turn left with none
    /// stays — it is still a Turn that happened, and hiding it would miscount the Round.
    func editingChange(at index: Int, _ edit: LineEdit) throws -> LogLine? {
        switch self {
        case let .turn(round, combatantID, changes, endedAt):
            return .turn(round: round, combatantID: combatantID,
                         changes: try Self.edited(changes, at: index, edit), endedAt: endedAt)
        case let .correction(round, combatantID, changes, recordedAt):
            let remaining = try Self.edited(changes, at: index, edit)
            guard !remaining.isEmpty else { return nil }
            return .correction(targetRound: round, targetCombatantID: combatantID,
                               changes: remaining, recordedAt: recordedAt)
        case .encounterStarted, .encounterEnded:
            throw LineEditRefused()
        }
    }

    private static func edited(_ changes: [Change], at index: Int,
                               _ edit: LineEdit) throws -> [Change] {
        guard changes.indices.contains(index) else { throw LineEditRefused() }
        var changes = changes
        if edit == .remove {
            guard changes[index].canBeRemoved else { throw LineEditRefused() }
            changes.remove(at: index)
        } else {
            guard changes[index].canBeEdited,
                  let edited = changes[index].applying(edit) else { throw LineEditRefused() }
            changes[index] = edited
        }
        return changes
    }
}

/// Applies a `LineEdit` to one Change of a Combat Log's lines.
enum CombatLogEditing {
    /// What an edit did to the Log, for the `Encounter` holding the same fight in memory.
    struct Applied {
        /// The edited line's place among the lines a reader *decodes* — the index it has in
        /// `Encounter.lines`, which never held the lines no reader could decode.
        var decodedIndex: Int
        /// The line as it was, to check the `Encounter` agrees before it is changed.
        var original: LogLine
        /// The line as it is now, or nil when it is gone.
        var edited: LogLine?
    }

    @discardableResult
    static func apply(_ edit: LineEdit, toChange change: Int, ofLineAt index: Int,
                      in lines: inout [Data]) throws -> Applied {
        guard lines.indices.contains(index) else { throw LineEditRefused() }
        let decoder = CombatLogFile.decoder()
        let decodedIndex = lines[..<index]
            .filter { (try? decoder.decode(LogLine.self, from: $0)) != nil }
            .count
        let original = try decoder.decode(LogLine.self, from: lines[index])
        let edited = try original.editingChange(at: change, edit)
        if let edited {
            lines[index] = try CombatLogFile.encoder().encode(edited)
        } else {
            lines.remove(at: index)
        }
        return Applied(decodedIndex: decodedIndex, original: original, edited: edited)
    }
}

/// What the DM is asked before a Line goes.
///
/// Asked every time, as "End the session?" is: a removal leaves no trace to undo it from
/// (ADR-0038), and a DM who knows the button always asks never has to wonder.
enum RemoveLinePrompt {
    static var title: String { String(localized: "Remove from the Log?") }
    static var message: String { String(localized: "It will be gone from the Log for good.") }
}

enum LineEditPolicy {
    /// An empty Comment or note is not one. Removing it is the other button.
    static func canSave(text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether Save can write `edit` to the Line `row` draws — asked of the same rules the
    /// write itself applies, so a Save that would be refused is never offered: exhaustion
    /// past 6, a blank text.
    static func canSave(_ edit: LineEdit, for row: LogRow) -> Bool {
        if case let .text(text) = edit, !canSave(text: text) { return false }
        switch row {
        case let .change(change, _), let .correctionChange(change, _):
            return change.applying(edit) != nil
        case .comment:
            if case .text = edit { return true } else { return false }
        case .savingThrow, .abilityCheck:
            if case .roll = edit { return true } else { return false }
        default:
            return false
        }
    }
}
