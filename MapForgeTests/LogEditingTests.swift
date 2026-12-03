import AppKit
import XCTest
@testable import MapForge

/// The DM changing or removing a Line from the Log View (ADR-0038).
///
/// Driven through `AppState`, the Log View's one way in, against real files: what matters is
/// what is on disk afterwards — the edited Line changed, and every other line exactly as it
/// was, the ones this build cannot read included.
@MainActor
final class LogEditingTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var workspace: Workspace!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("LogEditingTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        workspace = Workspace(url: directory)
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
        state.open(workspace)
        state.mapURL = directory.appendingPathComponent("dungeon.png")
        state.mapImage = NSImage(size: NSSize(width: 1000, height: 800))
        state.squaresWide = 20
        return state
    }

    private func sessionLines(_ state: AppState) throws -> [SessionLine] {
        try SessionLogReader().read(at: XCTUnwrap(state.sessionLogURL))
    }

    private func comments(_ state: AppState) throws -> [String] {
        try sessionLines(state).compactMap {
            if case let .comment(text, _, _, _) = $0 { text } else { nil }
        }
    }

    /// The file's lines as bytes, the way a DM's text editor would show them.
    private func rawLines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    /// A line written by a later version, and one that is not JSON at all.
    private let future = #"{"line":"somethingNew","at":"2026-12-01T20:00:00Z"}"#
    private let garbage = "this is not json"

    /// A running Session whose file reads: started, "Teh door", "Second", a future line,
    /// garbage, "Last". The two foreign lines are written behind the writer's back and the
    /// Session resumed, so the writer appends after them as it would after a later version.
    private func eveningWithForeignLines() throws -> AppState {
        let state = makeAppState()
        state.startSession()
        state.addComment("Teh door")
        state.addComment("Second")
        let url = try XCTUnwrap(state.sessionLogURL)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((future + "\n" + garbage + "\n").utf8))
        try handle.close()
        state.resumeSession(in: workspace)
        state.addComment("Last")
        return state
    }

    // MARK: Changing a Comment

    func testChangingACommentRewritesThatLineAndNoOther() throws {
        let state = try eveningWithForeignLines()
        let url = try XCTUnwrap(state.sessionLogURL)
        let before = try rawLines(url)

        state.editLog(.sessionLine(index: 1), .text("The door"))

        let after = try rawLines(url)
        XCTAssertEqual(after.count, before.count)
        for index in before.indices where index != 1 {
            XCTAssertEqual(after[index], before[index], "line \(index) is untouched")
        }
        guard case let .comment(text, _, _, _) = try SessionLogFile.decoder()
            .decode(SessionLine.self, from: Data(after[1].utf8)) else {
            return XCTFail("still a Comment")
        }
        XCTAssertEqual(text, "The door")
    }

    // MARK: Removing

    func testRemovingACommentDeletesThatLineAndNoOther() throws {
        let state = try eveningWithForeignLines()
        let url = try XCTUnwrap(state.sessionLogURL)
        var expected = try rawLines(url)
        expected.remove(at: 2)

        state.editLog(.sessionLine(index: 2), .remove)

        XCTAssertEqual(try rawLines(url), expected)
    }

    // MARK: The evening carries on

    /// The file is replaced, not written into: a writer still holding the old one would
    /// append the rest of the evening to a file nobody can see.
    func testTheNextCommentAfterAnEditLandsAtTheEndOfTheEditedLog() throws {
        let state = makeAppState()
        state.startSession()
        state.addComment("Teh door")

        state.editLog(.sessionLine(index: 1), .text("The door"))
        state.addComment("Then the stairs")

        XCTAssertEqual(try comments(state), ["The door", "Then the stairs"])
    }

    /// An edit records nothing, so ADR-0014's silence holds and the hand-back still lands.
    func testACommentCanBeEditedMidFightAndTheFightsEndIsStillRecorded() throws {
        let state = makeAppState()
        state.fog.pawns = [Pawn(at: MapPoint(x: 100, y: 100), label: "Grog",
                                colorHex: "#C81E1E", brightSquares: 6, kind: .player)]
        state.startSession()
        state.addComment("Teh door")
        state.startEncounter()

        state.editLog(.sessionLine(index: 1), .text("The door"))
        state.stopEncounter()

        let lines = try sessionLines(state)
        XCTAssertEqual(try comments(state), ["The door"])
        guard case .encounterEnded = lines.last else {
            return XCTFail("the fight's end lands after the edit, at the foot of the Log")
        }
        XCTAssertEqual(lines.count, 4, "started, the Comment, the pointer, the end")
    }

    // MARK: What the Log View offers

    /// Removing leaves no trace (ADR-0038), so it is asked every time — the precedent "End
    /// the session?" set: a DM who knows the button always asks never wonders.
    func testRemovingAsksFirstAndSaysItIsForGood() {
        XCTAssertEqual(RemoveLinePrompt.title, "Remove from the log?")
        XCTAssertEqual(RemoveLinePrompt.message, "It will be gone from the log for good.")
    }

    /// An empty Comment is not a Comment; removing it is the other button.
    func testAnEmptyOrBlankTextIsNotSaved() {
        XCTAssertFalse(LineEditPolicy.canSave(text: ""))
        XCTAssertFalse(LineEditPolicy.canSave(text: "   \n"))
        XCTAssertTrue(LineEditPolicy.canSave(text: "The door"))
    }

    func testACommentCanBeEditedAndTheEveningsBoundariesCannot() {
        XCTAssertTrue(LogRow.comment(text: "x", at: Date()).canBeEdited)
        XCTAssertFalse(LogRow.sessionStarted(at: Date()).canBeEdited)
    }

    // MARK: A Roll outside a fight

    /// The index of the first Line of the running Session for which `matches` holds.
    private func index(in state: AppState, where matches: (SessionLine) -> Bool) throws -> Int {
        try XCTUnwrap(SessionLogReader().readAddressed(at: XCTUnwrap(state.sessionLogURL))
            .first { matches($0.line) }?.index)
    }

    private let grog = Pawn(at: MapPoint(x: 100, y: 100), label: "Grog",
                            colorHex: "#C81E1E", brightSquares: 6, kind: .player)

    func testChangingARollRewritesItsFaceModifierAndDCAndKeepsWhoAndWhen() throws {
        let state = makeAppState()
        state.startSession()
        state.recordSessionRoll(pawn: grog, ability: .dexterity,
                                roll: Roll(d20: 3, modifier: 1, difficultyClass: 15))
        let index = try index(in: state) { if case .savingThrow = $0 { true } else { false } }
        guard case let .savingThrow(pawnID, label, map, ability, _, at) =
                try sessionLines(state)[index] else { return XCTFail("precondition") }

        let corrected = Roll(d20: 13, modifier: 2, difficultyClass: 12)
        state.editLog(.sessionLine(index: index), .roll(corrected))

        XCTAssertEqual(try sessionLines(state)[index],
                       .savingThrow(pawnID: pawnID, label: label, map: map,
                                    ability: ability, roll: corrected, at: at))
    }

    /// The DC is optional when recorded (ADR-0017), so it can be taken away again.
    func testARollsDifficultyClassCanBeCleared() throws {
        let state = makeAppState()
        state.startSession()
        state.recordSessionRoll(pawn: grog, skill: .stealth,
                                roll: Roll(d20: 11, modifier: 4, difficultyClass: 15))
        let index = try index(in: state) { if case .abilityCheck = $0 { true } else { false } }

        state.editLog(.sessionLine(index: index), .roll(Roll(d20: 11, modifier: 4)))

        guard case let .abilityCheck(_, _, _, skill, roll, _) = try sessionLines(state)[index] else {
            return XCTFail("still an ability check")
        }
        XCTAssertEqual(skill, .stealth)
        XCTAssertNil(roll.difficultyClass)
    }

    // MARK: Records that can only be removed

    func testRemovingAMovementDeletesThatLineAndLeavesThePawnWhereItStands() throws {
        let state = makeAppState()
        state.fog.pawns = [grog]
        state.startSession()
        state.addComment("Before")
        state.movePawn(id: grog.id, to: MapPoint(x: 250, y: 100))
        state.commitPawnMove(id: grog.id, from: MapPoint(x: 100, y: 100))
        state.addComment("After")
        let url = try XCTUnwrap(state.sessionLogURL)
        let index = try index(in: state) { if case .pawnMoved = $0 { true } else { false } }
        var expected = try rawLines(url)
        expected.remove(at: index)

        state.editLog(.sessionLine(index: index), .remove)

        XCTAssertEqual(try rawLines(url), expected)
        XCTAssertEqual(state.fog.pawns.first?.at, MapPoint(x: 250, y: 100))
    }

    func testOnlyARollOffersEditAmongTheRecordsThatCanOnlyBeRemoved() {
        let roll = Roll(d20: 10, modifier: 0)
        XCTAssertTrue(LogRow.savingThrow(label: "G", ability: .strength, roll: roll, at: Date()).canBeEdited)
        XCTAssertTrue(LogRow.abilityCheck(label: "G", skill: .stealth, roll: roll, at: Date()).canBeEdited)
        XCTAssertFalse(LogRow.pawnMoved(label: "G", distanceSquares: 1, at: Date()).canBeEdited)
        XCTAssertFalse(LogRow.longRest(characters: [], at: Date()).canBeEdited)
    }
}
