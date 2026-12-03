import Foundation

/// Where a Line the DM can change or remove lives (ADR-0038).
///
/// Handed out by `LogViewModel` beside the row it draws, and handed back to
/// `AppState.editLog`. An index counts the file's lines as `JSONLines` splits them, so a line
/// no reader could decode still holds its place.
enum LogEditTarget: Equatable {
    /// A Line of the running Session's Log.
    case sessionLine(index: Int)
}

/// What the DM did to a Line.
enum LineEdit: Equatable {
    /// Gone, and nothing says it was there.
    case remove
    /// A Comment's or a note's new text.
    case text(String)
    /// A Roll's face, Modifier and Difficulty Class. Who rolled, and what for, stay.
    case roll(Roll)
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
        if edit == .remove {
            lines.remove(at: index)
            return
        }
        let line = try SessionLogFile.decoder().decode(SessionLine.self, from: lines[index])
        guard let edited = line.applying(edit) else { throw LineEditRefused() }
        lines[index] = try SessionLogFile.encoder().encode(edited)
    }
}

extension SessionLine {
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
/// Every addressed row can be removed; this says whether **Edit…** is offered too. Some Lines
/// can only go: a movement's endpoints are where the Pawn stands, and a Character's numbers
/// are set in the roster, not by rewriting the Line that once reported them.
extension LogRow {
    var canBeEdited: Bool {
        switch self {
        case .comment, .savingThrow, .abilityCheck: true
        default: false
        }
    }
}

/// What the DM is asked before a Line goes.
///
/// Asked every time, as "End the session?" is: a removal leaves no trace to undo it from
/// (ADR-0038), and a DM who knows the button always asks never has to wonder.
enum RemoveLinePrompt {
    static var title: String { String(localized: "Remove from the log?") }
    static var message: String { String(localized: "It will be gone from the log for good.") }
}

enum LineEditPolicy {
    /// An empty Comment or note is not one. Removing it is the other button.
    static func canSave(text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
