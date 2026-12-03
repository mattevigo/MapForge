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
        XCTAssertEqual(RemoveLinePrompt.title, "Remove from the Log?")
        XCTAssertEqual(RemoveLinePrompt.message, "It will be gone from the Log for good.")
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

    // MARK: A Change in a fight (ticket 04)

    private let goblin = Pawn(at: MapPoint(x: 300, y: 100), label: "Goblin",
                              colorHex: "#1E8C1E", brightSquares: 0, kind: .creature)

    /// A running fight on a Map that exists, so the Log View can find its Combat Log, with
    /// the goblin at 20 hit points.
    private func fightWithTheGoblin() throws -> AppState {
        let state = makeAppState()
        try Data().write(to: XCTUnwrap(state.mapURL))
        state.fog.pawns = [goblin]
        state.editStatBlock(for: goblin.id) { $0.currentHP = 20; $0.maxHP = 20 }
        state.startSession()
        state.startEncounter()
        return state
    }

    private func addressedRows(_ state: AppState) throws -> [AddressedLogRow] {
        LogViewModel().addressedRows(sessionLogAt: try XCTUnwrap(state.sessionLogURL),
                               workspace: workspace,
                               liveEncounterLines: state.encounter?.lines ?? [],
                               livePendingChanges: state.encounter?.pendingChanges ?? [])
    }

    /// Where the Log View puts the row drawing `change`, if it draws one.
    private func address(of change: Change, in state: AppState,
                         name: String = "Goblin") throws -> LogEditTarget? {
        try addressedRows(state).first {
            $0.row == .change(change, combatantName: name)
                || $0.row == .correctionChange(change, combatantName: name)
        }?.target
    }

    private func target(of change: Change, in state: AppState,
                        name: String = "Goblin") throws -> LogEditTarget {
        try XCTUnwrap(address(of: change, in: state, name: name),
                      "the row drawing \(change) is addressed")
    }

    private func goblinHP(_ state: AppState) -> Int? {
        state.encounter?.blocks[goblin.id]?.currentHP
    }

    /// Two ended Turns: 20 → 12, then 12 → 5.
    private func twoHits(_ state: AppState) -> (Change, Change) {
        state.editStatBlock(for: goblin.id) { $0.currentHP = 12 }
        state.endTurn()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 5 }
        state.endTurn()
        return (.hpChanged(combatantID: goblin.id, from: 20, to: 12),
                .hpChanged(combatantID: goblin.id, from: 12, to: 5))
    }

    /// ADR-0038's example: nothing is added up, so a later Change still sets what it set.
    func testRemovingAnEarlierHitLeavesTheGoblinWhereTheLaterOneSetHim() throws {
        let state = try fightWithTheGoblin()
        let (first, _) = twoHits(state)

        state.editLog(try target(of: first, in: state), .remove)

        XCTAssertEqual(goblinHP(state), 5)
        XCTAssertNil(try address(of: first, in: state), "the Change is gone from the Log")
    }

    func testRemovingTheLatestHitReturnsTheGoblinToTheOneBefore() throws {
        let state = try fightWithTheGoblin()
        let (_, second) = twoHits(state)

        state.editLog(try target(of: second, in: state), .remove)

        XCTAssertEqual(goblinHP(state), 12)
    }

    private func combatLogURL(_ state: AppState) throws -> URL {
        try XCTUnwrap(state.logWriter?.url)
    }

    private func combatLines(_ state: AppState) throws -> [LogLine] {
        try CombatLogReader().read(at: combatLogURL(state))
    }

    /// An edit touches only the Line the DM edited: no *before* is re-chained.
    func testChangingAHitRewritesItsAfterAndLeavesEveryBeforeAsWritten() throws {
        let state = try fightWithTheGoblin()
        let (first, second) = twoHits(state)

        state.editLog(try target(of: first, in: state), .number(15))

        let changes = try combatLines(state).flatMap { line -> [Change] in
            if case let .turn(_, _, changes, _) = line { changes } else { [] }
        }
        XCTAssertEqual(changes, [.hpChanged(combatantID: goblin.id, from: 20, to: 15), second])
        XCTAssertEqual(goblinHP(state), 5, "Round 2 still sets 5")
    }

    func testATurnLeftWithNoChangesStaysAndACorrectionLeftWithNoneGoes() throws {
        let state = try fightWithTheGoblin()
        let (first, _) = twoHits(state)
        state.stepBackForCorrection()                     // correcting Round 2
        state.editStatBlock(for: goblin.id) { $0.currentHP = 4 }
        state.endTurn()                                   // walks back to live
        let corrected = Change.hpChanged(combatantID: goblin.id, from: 5, to: 4)
        let linesBefore = try combatLines(state).count

        state.editLog(try target(of: first, in: state), .remove)
        state.editLog(try target(of: corrected, in: state), .remove)

        let lines = try combatLines(state)
        XCTAssertEqual(lines.count, linesBefore - 1, "the Correction's line is gone")
        XCTAssertFalse(lines.contains { if case .correction = $0 { true } else { false } })
        guard case let .turn(1, _, changes, _) = lines[1] else {
            return XCTFail("Round 1's Turn is still there")
        }
        XCTAssertEqual(changes, [])
        XCTAssertEqual(goblinHP(state), 5)
    }

    /// The writer appends to the file that replaced the old one, and the file still says
    /// what the fight in memory says.
    func testAfterAnEditTheNextTurnAppendsToTheRewrittenLogAndTheTwoAgree() throws {
        let state = try fightWithTheGoblin()
        let (first, _) = twoHits(state)

        state.editLog(try target(of: first, in: state), .number(18))
        state.editStatBlock(for: goblin.id) { $0.currentHP = 1 }
        state.endTurn()

        let lines = try combatLines(state)
        XCTAssertEqual(lines.count, 4, "the opening line and three Turns")
        XCTAssertEqual(CombatLogFold.fold(lines).blocks, state.encounter?.blocks)
        XCTAssertEqual(goblinHP(state), 1)
    }

    /// A line no reader can decode sits between two Turns; the edit after it must land on
    /// the Turn the DM pointed at, and the line itself must survive byte for byte.
    func testAnUnreadableLineInTheCombatLogSurvivesAnEditAfterIt() throws {
        let state = try fightWithTheGoblin()
        let (_, second) = twoHits(state)
        let url = try combatLogURL(state)
        try JSONLines.rewrite(url) { $0.insert(Data(self.garbage.utf8), at: 2) }
        let before = try rawLines(url)

        state.editLog(try target(of: second, in: state), .number(9))

        let after = try rawLines(url)
        XCTAssertEqual(after.count, before.count)
        XCTAssertEqual(after[2], garbage)
        XCTAssertEqual(Array(after[..<3]), Array(before[..<3]))
        XCTAssertEqual(goblinHP(state), 9)
    }

    // MARK: A Change in the open Turn (ticket 05)

    /// The buffer is on no disk yet: taking a Change out of it re-folds the fight and writes
    /// nothing.
    func testRemovingABufferedHitReturnsTheGoblinAndWritesNothing() throws {
        let state = try fightWithTheGoblin()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 12 }
        let hit = Change.hpChanged(combatantID: goblin.id, from: 20, to: 12)
        let onDisk = try rawLines(combatLogURL(state))

        state.editLog(try target(of: hit, in: state), .remove)

        XCTAssertEqual(goblinHP(state), 20)
        XCTAssertEqual(state.encounter?.pendingChanges, [])
        XCTAssertEqual(try rawLines(combatLogURL(state)), onDisk)
    }

    func testEndingTheTurnAfterAnEditWritesTheBufferAsEdited() throws {
        let state = try fightWithTheGoblin()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 12 }
        let hit = Change.hpChanged(combatantID: goblin.id, from: 20, to: 12)

        state.editLog(try target(of: hit, in: state), .number(14))
        state.endTurn()

        guard case let .turn(_, _, changes, _) = try combatLines(state).last else {
            return XCTFail("the Turn was written")
        }
        XCTAssertEqual(changes, [.hpChanged(combatantID: goblin.id, from: 20, to: 14)])
    }

    /// The buffer is always the live Turn's, wherever the correction cursor is.
    func testWhileCorrectingABufferedChangeIsStillEditedInTheBuffer() throws {
        let state = try fightWithTheGoblin()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 12 }
        state.endTurn()
        state.addNote("Snarls")
        let note = Change.noteAdded(combatantID: goblin.id, text: "Snarls")
        let target = try target(of: note, in: state)
        state.stepBackForCorrection()
        let linesBefore = try combatLines(state).count

        state.editLog(target, .text("Snarls and flees"))

        XCTAssertEqual(state.encounter?.pendingChanges,
                       [.noteAdded(combatantID: goblin.id, text: "Snarls and flees")])
        XCTAssertEqual(try combatLines(state).count, linesBefore, "no Correction was written")
    }

    /// The Turn ended while the popover was open: the index now names nothing, and the edit
    /// must not land on whatever took its place.
    func testAnEditToABufferedChangeThatIsNoLongerThereChangesNothing() throws {
        let state = try fightWithTheGoblin()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 12 }
        let target = try target(of: .hpChanged(combatantID: goblin.id, from: 20, to: 12),
                                in: state)
        state.endTurn()
        state.editStatBlock(for: goblin.id) { $0.currentHP = 3 }

        state.editLog(target, .remove)

        XCTAssertEqual(goblinHP(state), 3)
        XCTAssertEqual(state.encounter?.pendingChanges,
                       [.hpChanged(combatantID: goblin.id, from: 12, to: 3)])
    }

    // MARK: Refusals (review)

    /// The boundary rule is the Log's, not only the menu's: a stale address must not take an
    /// evening's opening line with it.
    func testTheEveningsBoundariesCannotBeRemovedEvenByAStaleAddress() throws {
        let state = makeAppState()
        state.startSession()
        state.addComment("Kept")
        let url = try XCTUnwrap(state.sessionLogURL)
        let before = try rawLines(url)

        state.editLog(.sessionLine(index: 0), .remove)

        XCTAssertEqual(try rawLines(url), before)
    }

    /// The fight follows the file, never runs ahead of it: if the rewrite fails, the
    /// Encounter is left as it was.
    func testAFailedRewriteLeavesTheFightAsItWas() throws {
        let state = try fightWithTheGoblin()
        let (_, second) = twoHits(state)
        let target = try target(of: second, in: state)
        let url = try combatLogURL(state)
        let folder = url.deletingLastPathComponent()
        let before = try rawLines(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                       ofItemAtPath: folder.path) }

        state.editLog(target, .number(9))

        XCTAssertEqual(try rawLines(url), before, "precondition: the rewrite failed")
        XCTAssertEqual(goblinHP(state), 5, "the fight did not take an edit the file never got")
    }

    /// Exhaustion is a level from 0 to 6; a number outside it is not one Save can write.
    func testAnExhaustionOutsideItsLevelsIsNotSaved() {
        let row = LogRow.change(.exhaustionChanged(combatantID: UUID(), from: 0, to: 1),
                                combatantName: "Grog")
        XCTAssertTrue(LineEditPolicy.canSave(.number(6), for: row))
        XCTAssertFalse(LineEditPolicy.canSave(.number(7), for: row))
        XCTAssertFalse(LineEditPolicy.canSave(.text(" "), for: .comment(text: "x", at: Date())))
    }
}
