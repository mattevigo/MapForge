import AppKit
import XCTest
@testable import MapForge

/// Whom the Stat Editor edits, in the Scene tab and the Encounter tab alike: the Pawn the
/// Selection holds when it holds exactly one (`CONTEXT.md`, **Selection**, **Stat Editor**).
///
/// One Selection rather than a pointer per tab, so switching tabs keeps the same Pawn in the
/// editor, and the Pawn ringed on the Map is the Pawn being edited. A fight ending lets go of
/// one Pawn whichever tab is showing, because the rule (`CombatSelectionPolicy`) is about the
/// fight, not about the tab.
@MainActor
final class StatEditorSubjectTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("StatEditorSubjectTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "MapForgeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func makeAppState() -> AppState {
        let state = AppState(preferences: DisplayPreferences(defaults: defaults),
                             fogStore: FogStore(),
                             partyStore: PartyStore(directory: directory))
        state.mapURL = directory.appendingPathComponent("cave.png")
        state.mapImage = NSImage(size: NSSize(width: 1000, height: 800))
        state.squaresWide = 20
        state.open(Workspace(url: directory))
        return state
    }

    private let grog = Pawn(at: MapPoint(x: 100, y: 100), label: "Grog", colorHex: "#C81E1E",
                            brightSquares: 0, kind: .player)
    private let goblin = Pawn(at: MapPoint(x: 300, y: 100), label: "Goblin", colorHex: "#C81E1E",
                              brightSquares: 0, kind: .creature)
    private let lantern = Light(at: MapPoint(x: 100, y: 300), brightSquares: 4, name: "lantern")

    /// Grog, the goblin and a lantern on the Map, nothing selected, no fight.
    private func prep() -> AppState {
        let state = makeAppState()
        state.fog.pawns = [grog, goblin]
        state.fog.lights = [lantern]
        return state
    }

    /// The same with a fight running.
    private func fight() throws -> (state: AppState, active: Pawn.ID, other: Pawn.ID) {
        let state = prep()
        state.startSession()
        state.startEncounter()
        let active = try XCTUnwrap(state.encounter?.activeCombatantID)
        return (state, active, active == grog.id ? goblin.id : grog.id)
    }

    // MARK: Outside a fight

    func testOutsideAFightNothingSelectedEditsNobody() {
        XCTAssertNil(prep().statEditorSubject)
    }

    func testOutsideAFightTheOnePawnSelectedIsEdited() {
        let state = prep()
        state.select(onlyPawn: goblin.id)
        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }

    func testOutsideAFightALightBesideThePawnChangesNothing() {
        let state = prep()
        state.toggleSelection(pawn: goblin.id)
        state.toggleSelection(light: lantern.id)
        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }

    func testOutsideAFightSeveralPawnsEditNobody() {
        let state = prep()
        state.toggleSelection(pawn: grog.id)
        state.toggleSelection(pawn: goblin.id)
        XCTAssertNil(state.statEditorSubject)
    }

    func testOutsideAFightALightAloneEditsNobody() {
        let state = prep()
        state.toggleSelection(light: lantern.id)
        XCTAssertNil(state.statEditorSubject)
    }

    // MARK: During a fight

    func testDuringAFightNothingSelectedEditsTheActiveCombatant() throws {
        let (state, active, _) = try fight()
        XCTAssertEqual(state.statEditorSubject, active)
        XCTAssertNil(state.selection.onlyPawn, "shown, not selected: no ring and no outline")
    }

    func testDuringAFightTheOnePawnSelectedWinsOverTheActiveCombatant() throws {
        let (state, _, other) = try fight()
        state.select(onlyPawn: other)
        XCTAssertEqual(state.statEditorSubject, other)
    }

    func testDuringAFightALightBesideThePawnChangesNothing() throws {
        let (state, _, other) = try fight()
        state.toggleSelection(pawn: other)
        state.toggleSelection(light: lantern.id)
        XCTAssertEqual(state.statEditorSubject, other)
    }

    /// Several shows nobody — not the active Combatant, who would look selected.
    func testDuringAFightSeveralPawnsEditNobody() throws {
        let (state, active, other) = try fight()
        state.toggleSelection(pawn: active)
        state.toggleSelection(pawn: other)
        XCTAssertNil(state.statEditorSubject)
    }

    func testDuringAFightALightAloneLeavesTheActiveCombatant() throws {
        let (state, active, _) = try fight()
        state.toggleSelection(light: lantern.id)
        XCTAssertEqual(state.statEditorSubject, active)
    }

    // MARK: However it came to be one

    func testAShiftClickThatLeavesOnePawnEditsIt() {
        let state = prep()
        state.toggleSelection(pawn: grog.id)
        state.toggleSelection(pawn: goblin.id)

        state.toggleSelection(pawn: grog.id)

        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }

    func testARectangleThatCoversOnePawnEditsIt() {
        let state = prep()
        state.selectPawns(inside: CGRect(x: 250, y: 50, width: 100, height: 100), mode: .replace)
        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }

    // MARK: A fight ending

    func testStoppingAFightEndsASelectionOfOnePawn() throws {
        let (state, _, other) = try fight()
        state.toggleSelection(pawn: other)
        state.toggleSelection(light: lantern.id)

        state.stopEncounter()

        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertNil(state.statEditorSubject)
    }

    /// Several are picked to be moved, and nobody is being edited by accident: the party is
    /// still ready to walk out.
    func testStoppingAFightKeepsASelectionOfSeveral() throws {
        let (state, active, other) = try fight()
        state.toggleSelection(pawn: active)
        state.toggleSelection(pawn: other)

        state.stopEncounter()

        XCTAssertEqual(state.selection.pawnIDs, [active, other])
    }

    /// Turns going by is the fight going on, not ending.
    func testEndingATurnKeepsTheSelection() throws {
        let (state, active, other) = try fight()
        state.select(onlyPawn: other)
        state.endTurn()
        XCTAssertEqual(state.statEditorSubject, other)

        state.toggleSelection(pawn: active)
        state.endTurn()
        XCTAssertEqual(state.selection.pawnIDs, [active, other])
    }

    /// Letting go of a Pawn is not touching it: stopping a fight is not a rest
    /// (`CONTEXT.md`, **Encounter**).
    func testEndingTheSelectionTouchesNoStatBlock() throws {
        let state = prep()
        state.setStatBlock(StatBlock(currentHP: 4, maxHP: 7), for: goblin.id)
        state.startSession()
        state.startEncounter()
        state.select(onlyPawn: goblin.id)

        state.stopEncounter()

        XCTAssertEqual(state.statBlock(for: goblin.id).currentHP, 4)
    }

    // MARK: A Pawn that is gone

    func testADeletedPawnIsNotWhomTheNextFightEdits() throws {
        let state = prep()
        state.select(onlyPawn: goblin.id)

        state.removePawnFromMap(goblin.id)
        state.startSession()
        state.startEncounter()

        XCTAssertEqual(state.statEditorSubject, grog.id)
    }

    /// The other route a fight ends by: closing the Map flushes it rather than stopping it.
    func testAnotherMapsPawnIsNotWhomTheNextFightEdits() throws {
        let state = prep()
        state.select(onlyPawn: goblin.id)

        state.loadMap(image: NSImage(size: NSSize(width: 500, height: 500)),
                      at: directory.appendingPathComponent("tavern.png"))
        state.fog.pawns = [grog]
        state.startSession()
        state.startEncounter()

        XCTAssertEqual(state.statEditorSubject, grog.id)
    }

    func testOpeningAnotherMapDuringAFightEndsTheSelection() throws {
        let (state, _, other) = try fight()
        state.select(onlyPawn: other)

        state.loadMap(image: NSImage(size: NSSize(width: 500, height: 500)),
                      at: directory.appendingPathComponent("tavern.png"))

        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertNil(state.statEditorSubject)
    }

    // MARK: The Wall Editor

    /// The tabs stay on screen in the Wall Editor, so a row can be clicked there; the Pawn it
    /// selected is still selected back in the Live View, however the DM leaves.
    func testAPawnSelectedInTheWallEditorStaysSelectedAfterDone() {
        let state = prep()
        state.select(onlyPawn: grog.id)
        state.beginFogEditing()
        XCTAssertTrue(state.selection.isEmpty, "opening it ends what was selected before")

        state.select(onlyPawn: goblin.id)
        XCTAssertEqual(state.statEditorSubject, goblin.id)
        state.endFogEditing()

        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }

    func testAPawnSelectedInTheWallEditorStaysSelectedAfterCancel() {
        let state = prep()
        let edits = FogEdits(document: state.fog)
        state.beginFogEditing()
        state.select(onlyPawn: goblin.id)

        state.cancelFogEditing(edits)

        XCTAssertEqual(state.statEditorSubject, goblin.id)
    }
}
