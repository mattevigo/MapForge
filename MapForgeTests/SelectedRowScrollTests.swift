import AppKit
import SwiftUI
import XCTest
@testable import MapForge

/// A Pawn selected on the Map may have its row off screen in the tab that is showing: the tab
/// scrolls to it, so the DM who clicked the goblin sees which goblin (the
/// `map-pawn-selection` spec). Read off the scroll view AppKit lays out.
@MainActor
final class SelectedRowScrollTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var window: NSWindow?

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SelectedRowScrollTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "MapForgeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        window = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func makeAppState(goblins count: Int = 60) -> AppState {
        let state = AppState(preferences: DisplayPreferences(defaults: defaults),
                             fogStore: FogStore(),
                             partyStore: PartyStore(directory: directory))
        state.open(Workspace(url: directory))
        state.mapURL = directory.appendingPathComponent("cave.png")
        state.mapImage = NSImage(size: NSSize(width: 1000, height: 800))
        state.squaresWide = 20
        state.fog.pawns = (0..<count).map {
            Pawn(at: MapPoint(x: 100, y: 100), label: "G\($0)", colorHex: "#C81E1E",
                 brightSquares: 0, kind: .creature)
        }
        return state
    }

    /// Hosts `view` in a window that is never shown, and settles it.
    private func host(_ view: some View, width: CGFloat) -> NSView {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        settle(host)
        return host
    }

    private func settle(_ view: NSView) {
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// The tab's list: the tallest scrolled content in the host.
    private func list(in host: NSView) throws -> NSScrollView {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(host)
        return try XCTUnwrap(found.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
    }

    private func offset(in host: NSView) throws -> CGFloat {
        try list(in: host).contentView.bounds.minY
    }

    private func sceneTab(_ state: AppState) -> NSView {
        host(ControlView().environmentObject(state), width: ControlView.minimumWindowWidth)
    }

    private func encounterTab(_ state: AppState) -> NSView {
        host(CombatPanel().environmentObject(state).frame(width: 364, height: 800), width: 364)
    }

    func testTheSceneTabScrollsToTheSelectedPawnsRow() throws {
        let state = makeAppState()
        let tab = sceneTab(state)
        XCTAssertEqual(try offset(in: tab), 0)

        state.select(onlyPawn: try XCTUnwrap(state.fog.pawns.last).id)
        settle(tab)

        XCTAssertGreaterThan(try offset(in: tab), 300)
    }

    func testTheRosterScrollsToTheSelectedPawnsRow() throws {
        let state = makeAppState()
        let tab = encounterTab(state)

        state.select(onlyPawn: try XCTUnwrap(state.fog.pawns.last).id)
        settle(tab)

        XCTAssertGreaterThan(try offset(in: tab), 300)
    }

    func testTheOrderScrollsToTheSelectedCombatantsRow() throws {
        let state = makeAppState()
        state.startSession()
        state.startEncounter()
        let tab = encounterTab(state)

        state.select(onlyPawn: try XCTUnwrap(state.encounter?.order.last))
        settle(tab)

        XCTAssertGreaterThan(try offset(in: tab), 300)
    }

    func testTheOrderScrollsToABenchedPawnsRow() throws {
        let state = makeAppState()
        state.startSession()
        state.startEncounter()
        let benched = try XCTUnwrap(state.encounter?.order.first)
        state.benchCombatant(benched)
        let tab = encounterTab(state)

        state.select(onlyPawn: benched)
        settle(tab)

        XCTAssertGreaterThan(try offset(in: tab), 300)
    }

    func testARowAlreadyInViewIsNotScrolled() throws {
        let state = makeAppState()
        let tab = encounterTab(state)

        state.select(onlyPawn: state.fog.pawns[0].id)
        settle(tab)

        XCTAssertEqual(try offset(in: tab), 0)
    }

    /// Selecting a first Pawn brings the Stat Editor in under the rows and takes their height:
    /// the row is in view of what is left, not of what there was.
    func testTheRowIsInViewOnceTheEditorHasTakenItsHeight() throws {
        let state = makeAppState()
        let tab = encounterTab(state)
        let before = try list(in: tab).contentView.bounds.height
        let rowHeight = try XCTUnwrap(list(in: tab).documentView).frame.height / 60
        let lastVisible = Int(before / rowHeight) - 1

        state.select(onlyPawn: state.fog.pawns[lastVisible].id)
        settle(tab)

        let visible = try list(in: tab).contentView.bounds
        XCTAssertLessThan(visible.height, before, "precondition: the editor took some height")
        XCTAssertGreaterThanOrEqual(visible.maxY, CGFloat(lastVisible + 1) * rowHeight - 4)
    }

    /// The same in the Scene tab, whose rows have no height the test can divide for: the last
    /// row in view before the editor came in is still in view after it.
    func testTheSceneTabsRowIsInViewOnceTheEditorHasTakenItsHeight() throws {
        let state = makeAppState()
        let tab = sceneTab(state)
        let before = try list(in: tab).contentView.bounds
        let content = try XCTUnwrap(list(in: tab).documentView).frame.height
        let rowHeight = content / 62
        let lastVisible = Int(before.height / rowHeight) - 3

        state.select(onlyPawn: state.fog.pawns[lastVisible].id)
        settle(tab)

        let after = try list(in: tab).contentView.bounds
        XCTAssertLessThan(after.height, before.height, "precondition: the editor took height")
        XCTAssertGreaterThan(after.minY, 0, "the row the editor covered was not scrolled clear")
    }

    /// Several shows none of them, so there is no row to go to.
    func testSeveralSelectedScrollsNowhere() throws {
        let state = makeAppState()
        let tab = encounterTab(state)

        state.selectPawns(inside: CGRect(x: 0, y: 0, width: 200, height: 200), mode: .replace)
        settle(tab)

        XCTAssertEqual(state.selection.pawnIDs.count, 60)
        XCTAssertEqual(try offset(in: tab), 0)
    }
}
