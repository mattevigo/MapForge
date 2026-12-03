import XCTest
@testable import MapForge

/// The reading model: an evening flattened into rows.
///
/// The tests that matter most are `testAnEncountersTurnsAreSplicedIntoItsPointersPlace` —
/// ADR-0016's file-order rule in one assertion — and
/// `testACorrectionIsDrawnBeneathTheTurnItTargets`, the one deliberate departure from it.
final class LogViewModelTests: XCTestCase {
    private var directory: URL!
    private var workspace: Workspace!
    private var mapURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("LogViewModelTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        workspace = Workspace(url: directory)
        mapURL = directory.appendingPathComponent("dungeon.png")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func writeSessionLog(_ lines: [SessionLine]) throws -> URL {
        let url = directory.appendingPathComponent("session.jsonl")
        let encoder = SessionLogFile.encoder()
        var data = Data()
        for line in lines {
            data.append(try encoder.encode(line))
            data.append(0x0A)
        }
        try data.write(to: url)
        return url
    }

    /// A Combat Log beside the given Map, named as the pointer will name it.
    private func writeCombatLog(_ lines: [LogLine], forMapAt map: URL,
                                named name: String = "fight.jsonl") throws {
        let folder = StatsStore.combatDirectory(forMapAt: map)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = CombatLogFile.encoder()
        var data = Data()
        for line in lines {
            data.append(try encoder.encode(line))
            data.append(0x0A)
        }
        try data.write(to: folder.appendingPathComponent(name))
    }

    private func combatant(_ name: String, id: UUID) -> Combatant {
        Combatant(id: id, name: name, kind: .creature, initiative: 10, block: StatBlock())
    }

    // MARK: The splice

    func testAnEncountersTurnsAreSplicedIntoItsPointersPlace() throws {
        let grix = UUID()
        try writeCombatLog([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
            .encounterEnded(endedAt: Date()),
        ], forMapAt: mapURL)

        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .comment(text: "before", map: "dungeon.png", pawnID: nil, at: Date()),
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
            .encounterEnded(map: "dungeon.png", at: Date()),
            .comment(text: "after", map: "dungeon.png", pawnID: nil, at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        // The fight sits between the two Comments, in file order, with no timestamp compared.
        let shape = rows.map { row -> String in
            switch row {
            case let .comment(text, _): "comment:\(text)"
            case .encounterStarted: "fight"
            case let .roundHeading(round): "round:\(round)"
            case let .turn(name): "turn:\(name)"
            case .encounterEnded: "fightEnd"
            case .sessionStarted: "start"
            default: "other"
            }
        }
        XCTAssertEqual(shape, ["start", "comment:before", "fight", "round:1", "turn:Grix",
                               "fightEnd", "comment:after"])
    }

    func testAPointerToAMissingFileRendersAsUnreadableRatherThanAGap() throws {
        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .encounterStarted(map: "dungeon.png", logFile: "gone.jsonl", at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        XCTAssertTrue(rows.contains { if case .encounterUnreadable = $0 { true } else { false } },
                      "a fight that cannot be read must say so, not vanish")
    }

    func testAMapInASubfolderResolvesItsCombatLog() throws {
        let nested = directory.appendingPathComponent("maps/crypt", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let nestedMap = nested.appendingPathComponent("dungeon.png")
        let grix = UUID()
        try writeCombatLog([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
        ], forMapAt: nestedMap)

        let url = try writeSessionLog([
            .encounterStarted(map: "maps/crypt/dungeon.png", logFile: "fight.jsonl", at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        XCTAssertTrue(rows.contains { if case .turn = $0 { true } else { false } },
                      "a relative path is what makes this join unambiguous")
    }

    // MARK: Corrections

    func testACorrectionIsDrawnBeneathTheTurnItTargets() throws {
        let grix = UUID()
        let rows = LogViewModel.combatRows([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix,
                  changes: [.hpChanged(combatantID: grix, from: 22, to: 15)], endedAt: Date()),
            .turn(round: 2, combatantID: grix, changes: [], endedAt: Date()),
            // Appended at the end of the file, targeting Round 1.
            .correction(targetRound: 1, targetCombatantID: grix,
                        changes: [.hpChanged(combatantID: grix, from: 15, to: 18)],
                        recordedAt: Date()),
        ])

        let names = rows.map { row -> String in
            switch row {
            case let .roundHeading(round): "round:\(round)"
            case .turn: "turn"
            case .change: "change"
            case .correction: "correction"
            case .correctionChange: "correctionChange"
            default: "other"
            }
        }
        // The Correction follows Round 1's Turn, not the end of the file. ADR-0010.
        XCTAssertEqual(names, ["round:1", "turn", "change", "correction", "correctionChange",
                               "round:2", "turn"])
    }

    func testACorrectionNamingNoKnownTurnIsDrawnAsAnOrphan() throws {
        let grix = UUID()
        let rows = LogViewModel.combatRows([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .correction(targetRound: 9, targetCombatantID: grix, changes: [], recordedAt: Date()),
        ])

        XCTAssertTrue(rows.contains { if case .orphanCorrection = $0 { true } else { false } },
                      "the fold ignores these; reading history must not")
    }

    // MARK: Grouping

    func testRoundsGroupTheirTurnsAndAHeadingAppearsOncePerRound() throws {
        let a = UUID(), b = UUID()
        let rows = LogViewModel.combatRows([
            .encounterStarted(startedAt: Date(), order: [a, b],
                              combatants: [combatant("Grix", id: a), combatant("Ogre", id: b)]),
            .turn(round: 1, combatantID: a, changes: [], endedAt: Date()),
            .turn(round: 1, combatantID: b, changes: [], endedAt: Date()),
            .turn(round: 2, combatantID: a, changes: [], endedAt: Date()),
        ])

        let headings = rows.filter { if case .roundHeading = $0 { true } else { false } }
        XCTAssertEqual(headings.count, 2, "one heading per Round, not per Turn")
    }

    func testATurnWithNoChangesStillAppears() throws {
        let grix = UUID()
        let rows = LogViewModel.combatRows([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
        ])

        XCTAssertTrue(rows.contains { if case .turn = $0 { true } else { false } },
                      "a run of empty Turns is the answer to when somebody stopped acting")
    }

    func testAChangeIsNamedForItsOwnTargetNotTheTurnsCombatant() throws {
        let grix = UUID(), ogre = UUID()
        let rows = LogViewModel.combatRows([
            .encounterStarted(startedAt: Date(), order: [grix, ogre],
                              combatants: [combatant("Grix", id: grix),
                                           combatant("Ogre", id: ogre)]),
            // Grix's Turn, but the damage lands on the Ogre.
            .turn(round: 1, combatantID: grix,
                  changes: [.hpChanged(combatantID: ogre, from: 30, to: 23)], endedAt: Date()),
        ])

        let changeName = rows.compactMap { row -> String? in
            if case let .change(_, name) = row { return name } else { return nil }
        }.first
        XCTAssertEqual(changeName, "Ogre", "a Turn records what happened during it, not to whom")
    }

    // MARK: Map separators

    func testAMapChangeDrawsASeparator() throws {
        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .comment(text: "in the crypt", map: "crypt.png", pawnID: nil, at: Date()),
            .comment(text: "in the cavern", map: "cavern.png", pawnID: nil, at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        let separators = rows.compactMap { row -> String? in
            if case let .mapSeparator(path) = row { return path } else { return nil }
        }
        XCTAssertEqual(separators, ["cavern.png"],
                       "the first Line establishes the Map; the second announces a change")
    }

    /// `sessionStarted` carries no Map field at all, so it is not a Line that disagrees about
    /// the Map — it is a Line with no opinion. A change either side of one is still a change.
    func testALineWithNoMapDoesNotBreakTheAdjacency() throws {
        let url = try writeSessionLog([
            .comment(text: "in the crypt", map: "crypt.png", pawnID: nil, at: Date()),
            .sessionStarted(startedAt: Date()),
            .comment(text: "in the cavern", map: "cavern.png", pawnID: nil, at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        let separators = rows.compactMap { row -> String? in
            if case let .mapSeparator(path) = row { return path } else { return nil }
        }
        XCTAssertEqual(separators, ["cavern.png"],
                       "a Line with no Map neither announces a change nor hides one")
    }

    func testTheFirstMapDoesNotDrawASeparator() throws {
        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .comment(text: "here", map: "crypt.png", pawnID: nil, at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        XCTAssertFalse(rows.contains { if case .mapSeparator = $0 { true } else { false } },
                       "a separator above the first Line would be a change from nothing")
    }

    // MARK: What must not vanish

    func testAnUnreadableLineKeepsItsPlace() throws {
        // Written by hand: an `unrecognised` line cannot be encoded, by design.
        let url = directory.appendingPathComponent("session.jsonl")
        let text = """
        {"line":"sessionStarted","startedAt":"2026-09-16T19:00:00Z"}
        {"line":"somethingFromTheFuture","at":"2026-09-16T19:05:00Z"}
        {"line":"sessionEnded","endedAt":"2026-09-16T23:00:00Z"}
        """
        try text.write(to: url, atomically: true, encoding: .utf8)

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        let shape = rows.map { row -> String in
            switch row {
            case .sessionStarted: "start"
            case .unreadableLine: "unreadable"
            case .sessionEnded: "end"
            default: "other"
            }
        }
        XCTAssertEqual(shape, ["start", "unreadable", "end"],
                       "position is the only fact an unreadable Line has left")
    }

    // MARK: Rolls across the splice

    /// A Roll is the first record that can appear on *both* sides of an Encounter's splice,
    /// so it is the first that could look inconsistent across it. The wording is shared, so
    /// the two read alike.
    func testARollReadsTheSameInsideAFightAndOutsideOne() throws {
        let grix = UUID()
        let roll = Roll(d20: 16, modifier: 5, difficultyClass: 15)
        try writeCombatLog([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [
                .savingThrow(combatantID: grix, name: "Grix", ability: .dexterity, roll: roll),
            ], endedAt: Date()),
            .encounterEnded(endedAt: Date()),
        ], forMapAt: mapURL)

        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .savingThrow(pawnID: grix, label: "Grix", map: "dungeon.png",
                         ability: .dexterity, roll: roll, at: Date()),
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
            .encounterEnded(map: "dungeon.png", at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)
        let texts = rows.map { LogRowText.describe($0, unit: .metres) }

        // The session-side row, and the combat-side one, say the same thing.
        XCTAssertTrue(texts.contains("Grix — DEX save 21 (16 + 5) vs DC 15 — succeeded"),
                      "the Session Log's Roll, in rows: \(texts)")
        let inFight = rows.contains {
            if case let .change(change, name) = $0,
               case .savingThrow = change, name == "Grix" { true } else { false }
        }
        XCTAssertTrue(inFight, "the Combat Log's Roll is spliced in as a Change row")
    }

    /// The Roll in the fight is a Change on its Turn, so it sits at the Change indent
    /// rather than at the top level a Session Line sits at.
    func testARollInAFightSitsUnderItsTurn() throws {
        let grix = UUID()
        try writeCombatLog([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [
                .abilityCheck(combatantID: grix, name: "Grix", skill: .stealth,
                              roll: Roll(d20: 12, modifier: 7)),
            ], endedAt: Date()),
            .encounterEnded(endedAt: Date()),
        ], forMapAt: mapURL)

        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
            .encounterEnded(map: "dungeon.png", at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)
        let rollRow = try XCTUnwrap(rows.first {
            if case let .change(change, _) = $0, case .abilityCheck = change { true } else { false }
        })
        XCTAssertEqual(rollRow.indent, 2, "a Roll in a fight is a Change on a Turn")
    }

    /// A Roll outside a fight is a Line of the evening, not a Change on anybody's Turn.
    func testARollOutsideAFightSitsAtTheTopLevel() throws {
        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            .abilityCheck(pawnID: UUID(), label: "Grix", map: "dungeon.png",
                          skill: .perception, roll: Roll(d20: 4, modifier: 1,
                                                         difficultyClass: 15), at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)
        let rollRow = try XCTUnwrap(rows.first {
            if case .abilityCheck = $0 { true } else { false }
        })
        XCTAssertEqual(rollRow.indent, 0)
        XCTAssertEqual(LogRowText.describe(rollRow, unit: .metres),
                       "Grix — Perception (WIS) 5 (4 + 1) vs DC 15 — failed")
    }

    // MARK: A live fight

    func testALiveEncounterIsReadFromMemoryAndMarked() throws {
        let grix = UUID()
        let url = try writeSessionLog([
            .sessionStarted(startedAt: Date()),
            // No `encounterEnded`: the fight is still running.
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
        ])

        let live: [LogLine] = [
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
        ]
        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace,
                                       liveEncounterLines: live)

        let isLive = rows.contains { if case .encounterStarted(_, true) = $0 { true } else { false } }
        XCTAssertTrue(isLive, "the running fight is marked in progress")
        XCTAssertTrue(rows.contains { if case .turn = $0 { true } else { false } },
                      "its Turns come from memory — the file may not have them yet")
    }

    /// The Turns above it are the ones that have *ended*. Without this row the Combatant
    /// currently acting is the one person the log does not mention.
    func testALiveEncounterNamesWhoseTurnItIsNow() throws {
        let grix = UUID(), ogre = UUID()
        let url = try writeSessionLog([
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
        ])

        let live: [LogLine] = [
            .encounterStarted(startedAt: Date(), order: [grix, ogre],
                              combatants: [combatant("Grix", id: grix),
                                           combatant("Ogre", id: ogre)]),
            // Grix has acted; the Ogre is up.
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
        ]
        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace,
                                       liveEncounterLines: live)

        let liveTurn = rows.compactMap { row -> String? in
            if case let .liveTurn(_, name) = row { return name } else { return nil }
        }
        XCTAssertEqual(liveTurn, ["Ogre"], "the fold decides whose Turn it is, here as everywhere")
        XCTAssertEqual(rows.last, .liveTurn(round: 1, combatantName: "Ogre"),
                       "it sits at the foot of the fight")
    }

    // MARK: Where an editable row's Line is

    /// The address counts the file's lines, not the ones the reader kept: a line nothing can
    /// decode still holds its place, or every Comment after it would name its neighbour.
    func testACommentRowIsAddressedByItsLineInTheFileUnreadableLinesCounted() throws {
        let at = Date(timeIntervalSince1970: 1_000)
        let url = try writeSessionLog([
            .sessionStarted(startedAt: at),
            .comment(text: "Before", map: nil, pawnID: nil, at: at),
        ])
        let after = try SessionLogFile.encoder()
            .encode(SessionLine.comment(text: "After", map: nil, pawnID: nil, at: at))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8) + after + Data([0x0A]))
        try handle.close()

        let rows = LogViewModel().addressedRows(sessionLogAt: url, workspace: workspace)

        let targets = rows.compactMap { addressed -> LogEditTarget? in
            guard case .comment = addressed.row else { return nil }
            return addressed.target
        }
        XCTAssertEqual(targets, [.sessionLine(index: 1), .sessionLine(index: 3)])
        XCTAssertNil(rows.first { if case .sessionStarted = $0.row { true } else { false } }?
            .target, "the evening's boundary is not the DM's to edit")
    }

    /// Every record the DM may remove is addressed; the evening's boundaries never are.
    func testTheSessionsRecordsAreAddressedAndItsBoundariesAreNot() throws {
        let at = Date(timeIntervalSince1970: 1_000)
        let roll = Roll(d20: 10, modifier: 0)
        let numbers = CharacterNumbersMoved(characterID: UUID(), name: "Durga",
                                            currentHP: Moved(from: 12, to: 19))
        let url = try writeSessionLog([
            .sessionStarted(startedAt: at),                                                    // 0
            .pawnMoved(pawnID: UUID(), label: "Grog", map: "dungeon.png",
                       from: MapPoint(x: 0, y: 0), to: MapPoint(x: 1, y: 0),
                       distanceSquares: 1, at: at),                                            // 1
            .savingThrow(pawnID: UUID(), label: "Grog", map: "dungeon.png",
                         ability: .dexterity, roll: roll, at: at),                             // 2
            .abilityCheck(pawnID: UUID(), label: "Grog", map: "dungeon.png",
                          skill: .stealth, roll: roll, at: at),                                // 3
            .characterChanged(numbers, pawnID: UUID(), label: "Durga", map: "dungeon.png",
                              at: at),                                                         // 4
            .longRest(partyID: UUID(), partyName: "Eroi", characters: [numbers], at: at),      // 5
            .encounterStarted(map: "dungeon.png", logFile: "missing.jsonl", at: at),           // 6
            .encounterEnded(map: "dungeon.png", at: at),                                       // 7
            .sessionEnded(endedAt: at),                                                        // 8
        ])

        let addressed = LogViewModel().addressedRows(sessionLogAt: url, workspace: workspace)
            .compactMap(\.target)

        XCTAssertEqual(addressed, [1, 2, 3, 4, 5].map { .sessionLine(index: $0) })
    }

    /// The fight's shape is neither changed nor removed; a movement can only be removed.
    func testAFightsStructureIsNotAddressedAndAMovementIsRemoveOnly() {
        let grix = UUID()
        let moved = Change.moved(combatantID: grix, from: MapPoint(x: 0, y: 0),
                                 to: MapPoint(x: 1, y: 0), distanceSquares: 1)
        let hit = Change.hpChanged(combatantID: grix, from: 9, to: 4)
        let structure: [Change] = [
            .orderChanged(order: [grix]),
            .initiativeChanged(combatantID: grix, from: 10, to: 12),
            .initiativeBonusChanged(combatantID: grix, from: 0, to: 1),
            .combatantRemoved(combatantID: grix),
            .combatantJoined(combatantID: grix, name: "Grix", kind: .creature,
                             initiative: 12, block: StatBlock()),
        ]
        let lines: [LogLine] = [
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: structure + [moved, hit], endedAt: Date()),
        ]
        let file = directory.appendingPathComponent("fight.jsonl")

        let rows = LogViewModel.addressedCombatRows(lines, addresses: [0, 1], logFile: file)

        let editable = rows.compactMap { addressed -> Change? in
            guard addressed.target != nil,
                  case let .change(change, _) = addressed.row else { return nil }
            return change
        }
        XCTAssertEqual(editable, [moved, hit])
        XCTAssertEqual(rows.first { $0.row == .change(hit, combatantName: "Grix") }?.target,
                       .combatChange(logFile: file, line: 1, change: 6))
        XCTAssertFalse(LogRow.change(moved, combatantName: "Grix").canBeEdited)
        XCTAssertTrue(LogRow.change(hit, combatantName: "Grix").canBeEdited)
    }

    // MARK: The open Turn

    /// A running fight started by `EncounterControl`, with the goblin (rolled 18) first and
    /// the ogre (rolled 12) second, its pointer written to the Session Log.
    private let goblin = UUID(), ogre = UUID()

    private func runningFight() throws -> (encounter: Encounter, sessionLog: URL) {
        var generator = ScriptedGenerator(d20Rolls: [18, 12])
        let (encounter, _) = EncounterControl.start(
            [.init(id: goblin, name: "Goblin", kind: .creature,
                   block: StatBlock(currentHP: 7, maxHP: 7)),
             .init(id: ogre, name: "Ogre", kind: .creature,
                   block: StatBlock(currentHP: 59, maxHP: 59))],
            using: &generator)
        let url = try writeSessionLog([
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
        ])
        return (encounter, url)
    }

    private func rows(of encounter: Encounter, sessionLog url: URL) -> [LogRow] {
        LogViewModel().rows(sessionLogAt: url, workspace: workspace,
                            liveEncounterLines: encounter.lines,
                            livePendingChanges: encounter.pendingChanges)
    }

    /// The hit the DM typed ten seconds ago is the one thing the log must not leave out.
    func testTheOpenTurnsChangesAreDrawnBeneathTheLiveTurnInTheOrderTheyWereMade() throws {
        var (encounter, url) = try runningFight()
        EncounterControl.next(&encounter)                     // the goblin's Turn ends
        EncounterControl.record(.hpChanged(combatantID: ogre, from: 59, to: 50), in: &encounter)
        EncounterControl.record(.noteAdded(combatantID: ogre, text: "Roars"), in: &encounter)

        let rows = rows(of: encounter, sessionLog: url)

        XCTAssertEqual(Array(rows.suffix(3)), [
            .liveTurn(round: 1, combatantName: "Ogre"),
            .change(.hpChanged(combatantID: ogre, from: 59, to: 50), combatantName: "Ogre"),
            .change(.noteAdded(combatantID: ogre, text: "Roars"), combatantName: "Ogre"),
        ])
    }

    /// A Pawn kept off the roster is in no snapshot and no join, and still rolls (ADR-0017).
    func testABufferedRollByAPawnOffTheRosterIsNamedByItsRoll() throws {
        var (encounter, url) = try runningFight()
        let villager = UUID()
        let roll = Roll(d20: 9, modifier: 1, difficultyClass: 12)
        EncounterControl.record(.savingThrow(combatantID: villager, name: "Villager",
                                             ability: .dexterity, roll: roll), in: &encounter)

        let rows = rows(of: encounter, sessionLog: url)

        XCTAssertEqual(rows.last, .change(.savingThrow(combatantID: villager, name: "Villager",
                                                       ability: .dexterity, roll: roll),
                                          combatantName: "Villager"))
    }

    /// When the Turn ends its Changes move up into it, once, and the next Turn starts empty.
    func testAnEndedTurnsChangesAreDrawnOnceAndTheNewLiveTurnIsEmpty() throws {
        var (encounter, url) = try runningFight()
        let hit = Change.hpChanged(combatantID: ogre, from: 59, to: 50)
        EncounterControl.record(hit, in: &encounter)
        EncounterControl.next(&encounter)                     // the goblin's Turn ends

        let rows = rows(of: encounter, sessionLog: url)

        XCTAssertEqual(rows.filter { $0 == .change(hit, combatantName: "Ogre") }.count, 1)
        XCTAssertEqual(rows.last, .liveTurn(round: 1, combatantName: "Ogre"))
    }

    /// Correcting writes a Correction at once and buffers nothing — except a Change that
    /// happens *now*, which `recordInTheLiveTurn` files in the live Turn wherever the cursor is.
    func testWhileCorrectingAnEditIsACorrectionAndOnlyALiveTurnChangeIsBuffered() throws {
        var (encounter, url) = try runningFight()
        EncounterControl.next(&encounter)                     // the goblin's Turn ends
        EncounterControl.previous(&encounter)                 // back to correct it
        let correcting = Change.hpChanged(combatantID: goblin, from: 7, to: 3)
        let now = Change.hpChanged(combatantID: ogre, from: 59, to: 40)
        EncounterControl.record(correcting, in: &encounter)
        EncounterControl.recordInTheLiveTurn(now, in: &encounter)

        let rows = rows(of: encounter, sessionLog: url)

        XCTAssertEqual(Array(rows.suffix(2)), [
            .liveTurn(round: 1, combatantName: "Ogre"),
            .change(now, combatantName: "Ogre"),
        ])
        XCTAssertTrue(rows.contains(.correctionChange(correcting, combatantName: "Goblin")))
    }

    /// A fight the DM stopped before anyone acted wrote a real file with nothing in it.
    /// Reporting that as unreadable would be the silent drop this view exists to avoid.
    func testAnEmptyButValidCombatLogIsNotReportedAsUnreadable() throws {
        try writeCombatLog([], forMapAt: mapURL)
        let url = try writeSessionLog([
            .encounterStarted(map: "dungeon.png", logFile: "fight.jsonl", at: Date()),
        ])

        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)

        XCTAssertFalse(rows.contains { if case .encounterUnreadable = $0 { true } else { false } },
                       "empty is not the same as unreadable")
        XCTAssertTrue(rows.contains { if case .encounterStarted = $0 { true } else { false } })
    }

    /// The live pointer is the one nothing closes. Asking "is there any close after me"
    /// answers correctly only for a file whose opens and closes alternate perfectly.
    func testAStrayCloseDoesNotMakeTheLivePointerLookFinished() throws {
        let grix = UUID()
        let url = try writeSessionLog([
            .encounterStarted(map: "dungeon.png", logFile: "first.jsonl", at: Date()),
            .encounterEnded(map: "dungeon.png", at: Date()),
            // The live fight, followed by a close that belongs to nothing.
            .encounterStarted(map: "dungeon.png", logFile: "second.jsonl", at: Date()),
        ])

        let live: [LogLine] = [
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
        ]
        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace,
                                       liveEncounterLines: live)

        XCTAssertTrue(rows.contains { if case .encounterStarted(_, true) = $0 { true } else { false } },
                      "the last unclosed pointer is the fight happening now")
    }

    func testAFinishedEncounterIsReadFromTheFileEvenWhileAnotherRunsLive() throws {
        let grix = UUID()
        try writeCombatLog([
            .encounterStarted(startedAt: Date(), order: [grix],
                              combatants: [combatant("Grix", id: grix)]),
            .turn(round: 1, combatantID: grix, changes: [], endedAt: Date()),
            .encounterEnded(endedAt: Date()),
        ], forMapAt: mapURL, named: "first.jsonl")

        let url = try writeSessionLog([
            .encounterStarted(map: "dungeon.png", logFile: "first.jsonl", at: Date()),
            .encounterEnded(map: "dungeon.png", at: Date()),
            .encounterStarted(map: "dungeon.png", logFile: "second.jsonl", at: Date()),
        ])

        let ogre = UUID()
        let live: [LogLine] = [
            .encounterStarted(startedAt: Date(), order: [ogre],
                              combatants: [combatant("Ogre", id: ogre)]),
            .turn(round: 1, combatantID: ogre, changes: [], endedAt: Date()),
        ]
        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace,
                                       liveEncounterLines: live)

        let names = rows.compactMap { row -> String? in
            if case let .turn(name) = row { return name } else { return nil }
        }
        XCTAssertEqual(names, ["Grix", "Ogre"],
                       "the finished fight comes off disk, the live one out of memory")
    }
}

/// A Character's numbers changed outside a fight, and a Long Rest: Session Lines, read in
/// the words the Combat Log's own hit point rows use, before → after (ADR-0037).
final class CharacterLogRowTests: XCTestCase {
    private var directory: URL!
    private var workspace: Workspace!
    private let durga = UUID()
    private let ayla = UUID()

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("CharacterLogRowTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        workspace = Workspace(url: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    /// The Log View's rows for `lines`, in the words they show.
    private func texts(_ lines: [SessionLine]) throws -> [String] {
        let url = directory.appendingPathComponent("session.jsonl")
        let encoder = SessionLogFile.encoder()
        var data = Data()
        for line in lines {
            data.append(try encoder.encode(line))
            data.append(0x0A)
        }
        try data.write(to: url)
        let rows = LogViewModel().rows(sessionLogAt: url, workspace: workspace)
        XCTAssertTrue(rows.allSatisfy { $0.indent == 0 }, "a Session Line sits at the top level")
        return rows.map { LogRowText.describe($0, unit: .metres) }
    }

    func testACharactersHitPointsChangingReadsBeforeAndAfter() throws {
        let rows = try texts([
            .characterChanged(CharacterNumbersMoved(characterID: durga, name: "Durga",
                                                    currentHP: Moved(from: 12, to: 19)),
                              pawnID: UUID(), label: "Durga", map: "street.png", at: Date()),
        ])
        XCTAssertEqual(rows, ["Durga — HP 12 → 19"])
    }

    func testEveryNumberOneGestureMovedReadsOnTheOneRow() throws {
        let rows = try texts([
            .characterChanged(CharacterNumbersMoved(characterID: durga, name: "Durga",
                                                    currentHP: Moved(from: nil, to: 5),
                                                    temporaryHP: Moved(from: 0, to: 4),
                                                    exhaustion: Moved(from: 0, to: 1)),
                              pawnID: UUID(), label: "Durga", map: "street.png", at: Date()),
        ])
        XCTAssertEqual(rows, ["Durga — HP — → 5, temp HP 0 → 4, exhaustion 0 → 1"])
    }

    func testACharactersChangeOnAnotherMapDrawsASeparator() throws {
        let rows = try texts([
            .comment(text: "in the crypt", map: "crypt.png", pawnID: nil, at: Date()),
            .characterChanged(CharacterNumbersMoved(characterID: durga, name: "Durga",
                                                    exhaustion: Moved(from: 2, to: 3)),
                              pawnID: UUID(), label: "Durga", map: "town/street.png", at: Date()),
        ])
        XCTAssertEqual(rows, ["in the crypt", "street.png", "Durga — exhaustion 2 → 3"])
    }

    func testALongRestReadsEachCharacterItChanged() throws {
        let rows = try texts([
            .comment(text: "at the inn", map: "inn.png", pawnID: nil, at: Date()),
            .longRest(partyID: UUID(), partyName: "Eroi", characters: [
                CharacterNumbersMoved(characterID: durga, name: "Durga",
                                      currentHP: Moved(from: 19, to: 48),
                                      temporaryHP: Moved(from: 5, to: 0)),
                CharacterNumbersMoved(characterID: ayla, name: "Ayla",
                                      exhaustion: Moved(from: 2, to: 1)),
            ], at: Date()),
            .comment(text: "morning", map: "inn.png", pawnID: nil, at: Date()),
        ])
        // No separator either side: a rest names no Map, so it changes none.
        XCTAssertEqual(rows, [
            "at the inn",
            "Long Rest — Durga HP 19 → 48, temp HP 5 → 0; Ayla exhaustion 2 → 1",
            "morning",
        ])
    }
}
