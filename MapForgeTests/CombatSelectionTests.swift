import XCTest
@testable import MapForge

/// What is left selected when a fight ends (`CONTEXT.md`, **Selection**).
///
/// One Pawn selected is one the Stat Editor is editing, and an editor still offering the last
/// Combatant's hit points when the fight is over invites a DM to type into numbers they did
/// not choose. Several are picked to be moved, and nothing about a fight ending changes that.
final class CombatSelectionTests: XCTestCase {
    private let rogue = UUID(), fighter = UUID(), lantern = UUID()

    func testAnEndedEncounterLetsGoOfOnePawnAndItsLights() {
        var selection = Selection()
        selection.toggle(pawn: rogue)
        selection.toggle(light: lantern)

        XCTAssertTrue(CombatSelectionPolicy.afterEncounterEnds(selection).isEmpty)
    }

    func testAnEndedEncounterKeepsSeveralPawns() {
        var selection = Selection()
        selection.add(pawns: [rogue, fighter])
        selection.toggle(light: lantern)

        XCTAssertEqual(CombatSelectionPolicy.afterEncounterEnds(selection), selection)
    }

    func testAnEndedEncounterKeepsALightAlone() {
        var selection = Selection()
        selection.toggle(light: lantern)

        XCTAssertEqual(CombatSelectionPolicy.afterEncounterEnds(selection), selection)
    }
}
