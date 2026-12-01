import Foundation

/// Whom the Stat Editor edits, where the two tabs of the live panel read it.
@MainActor
extension AppState {
    /// Whom the Stat Editor edits, in either tab (`CombatSelectionPolicy.subject`).
    var statEditorSubject: Pawn.ID? {
        CombatSelectionPolicy.subject(of: selection, during: encounter)
    }
}
