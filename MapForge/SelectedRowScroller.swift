import SwiftUI

/// Scrolls the list in it to the selected Pawn's row, when that row is off screen.
///
/// Round each list of Pawns the live panel's tabs draw. A Pawn selected on the Map may have
/// its row anywhere in a long list, and the DM who clicked the goblin should see which goblin.
/// Only the tab on screen has a list to scroll: a click on the Map never switches tab.
struct SelectedRowScroller<Content: View>: View {
    @EnvironmentObject private var appState: AppState
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            content.onChange(of: appState.selection.onlyPawn) { _, pawn in
                guard let pawn else { return }
                // No anchor: the least that brings the row into view, and nothing at all for
                // a row already in it — a clicked row stays under the cursor. Resolved by
                // SwiftUI against the list as this update leaves it, so a row the Stat Editor
                // has just come in over is scrolled clear of it.
                proxy.scrollTo(SelectedRowID(pawn: pawn))
            }
        }
    }
}

/// A Pawn's row as `SelectedRowScroller` aims at it. Its own type rather than the Pawn's ID,
/// which each list's `ForEach` already gives to the row and the hairline above it both.
private struct SelectedRowID: Hashable {
    let pawn: Pawn.ID
}

extension View {
    /// The row of `pawn`, for the list's `SelectedRowScroller` to scroll to.
    func selectedRow(of pawn: Pawn.ID) -> some View {
        id(SelectedRowID(pawn: pawn))
    }
}
