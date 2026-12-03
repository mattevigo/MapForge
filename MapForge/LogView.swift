import SwiftUI

/// Which of its four states the Log View is in.
///
/// Four, not three. "Recording, nothing yet" is distinct from "no Session" on purpose: *am I
/// actually recording?* is the question this view exists to answer, and the two look identical
/// if they share a message — an empty pane that reads as failure.
///
/// A value rather than a tangle of `if`s inside a view, as `CommentBarState` is, and for the
/// same reason: the decision is the feature, and the drawing is not.
enum LogViewState: Equatable {
    /// There is nowhere a Session could have been written.
    case noWorkspace
    /// Nothing is recording.
    case noSession
    /// A Session is running and has recorded nothing yet.
    case recordingNothingYet
    /// The evening, as rows.
    case lines

    /// What an empty pane says, or nil when there are Lines to draw instead.
    var message: String? {
        switch self {
        case .noWorkspace: String(localized: "Open a Workspace to record a Session.")
        case .noSession: String(localized: "No Session running — press Start Session to begin recording.")
        case .recordingNothingYet: String(localized: "Recording. Nothing has happened yet.")
        case .lines: nil
        }
    }
}

enum LogViewPolicy {
    /// Checked outermost first: a DM with no Workspace is told about the Workspace, having
    /// not yet done the thing that makes the rest possible.
    static func state(hasWorkspace: Bool, hasSession: Bool, isEmpty: Bool) -> LogViewState {
        guard hasWorkspace else { return .noWorkspace }
        guard hasSession else { return .noSession }
        return isEmpty ? .recordingNothingYet : .lines
    }

    /// A row's height of slack, so rubber-banding does not drop following.
    static let followSlop: CGFloat = 24

    /// Whether the view should still follow the newest Line.
    ///
    /// Both measurements are taken in the ScrollView's own coordinate space: `contentMaxY` is
    /// the bottom edge of the content, and `viewportHeight` is the height of the clip it
    /// scrolls inside. At the bottom the two coincide — the content's last pixel is level with
    /// the clip's last pixel — and scrolling up pushes `contentMaxY` below the fold, past the
    /// viewport's height.
    ///
    /// The difference is what matters, never `contentMaxY` alone: it equals the viewport's
    /// height at the bottom rather than zero, so a bare `contentMaxY <= slop` is false for
    /// every log taller than its pane and following latches off exactly when it starts to
    /// matter. A content shorter than its viewport never scrolls and always follows.
    static func isFollowing(contentMaxY: CGFloat, viewportHeight: CGFloat) -> Bool {
        contentMaxY <= viewportHeight + followSlop
    }
}

/// The evening, read back: the Log View.
///
/// Takes the Map's place in the Control Window, and the Live Toolbar's with it — nothing on
/// screen here is about the Player Display. The Live Panel and the Comment Bar stay, because a
/// DM reading back over the night is the DM about to write the next Line of it.
///
/// Thin over `LogViewModel`: every ordering rule is decided there, and this draws the rows it
/// is handed in the order it is handed them. See `docs/adr/0016-the-log-view-splices-it-does-not-merge.md`.
struct LogView: View {
    let rows: [AddressedLogRow]
    let hasWorkspace: Bool
    let hasSession: Bool
    /// What a "moved" Line's distance is read in. Lines store squares, so a switch re-reads
    /// the whole evening rather than only what is written after it.
    let unit: DistanceUnit
    /// The DM changed or removed a Line (ADR-0038). Already confirmed when it is a removal.
    var onEdit: (LogEditTarget, LineEdit) -> Void = { _, _ in }

    /// The row whose Change popover is open, by position.
    @State private var editing: Int?
    /// The Line the DM asked to remove, awaiting the answer to `RemoveLinePrompt`.
    @State private var removing: LogEditTarget?

    /// Whether the view is still following the newest Line.
    ///
    /// Released when the DM scrolls up and taken again when they scroll back to the bottom —
    /// the behaviour every chat app has, and the reason for it is concrete: a DM scrolled up
    /// to check Round 2 must not be yanked away by a Pawn drag, and a DM at the bottom must
    /// always see the newest.
    @State private var isFollowing = true

    /// What `scrollTo` aims at. Distinct from `scrollSpace`: one names a view to scroll to,
    /// the other the coordinate space positions are measured in.
    private static let bottomAnchor = "log-bottom"
    private static let scrollSpace = "log-scroll"

    var body: some View {
        Group {
            if let message = emptyMessage {
                empty(message)
            } else {
                log
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        .accessibilityIdentifier("log-view")
    }

    private var emptyMessage: String? {
        LogViewPolicy.state(hasWorkspace: hasWorkspace, hasSession: hasSession,
                            isEmpty: rows.isEmpty).message
    }

    private func empty(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .accessibilityIdentifier("log-empty")
    }

    private var log: some View {
        // The viewport's own height, which `isFollowing` measures the content against. Read
        // out here rather than inside the ScrollView: in there a GeometryReader measures the
        // content, which is the whole scrollable length and not the window onto it.
        GeometryReader { viewport in
            scrollingLog(viewportHeight: viewport.size.height)
        }
    }

    private func scrollingLog(viewportHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // The house pattern — there is no `List` and no `Table` in this app. Rows are
                // built by hand so the indentation that carries the grouping is a property of
                // the row rather than a shape this view has to walk.
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, addressed in
                        LogRowView(row: addressed.row, unit: unit)
                            .contentShape(Rectangle())
                            .contextMenu { menu(for: addressed, at: index) }
                            .popover(isPresented: isEditing(index), arrowEdge: .trailing) {
                                if let target = addressed.target {
                                    LineEditor(row: addressed.row) { edit in
                                        editing = nil
                                        onEdit(target, edit)
                                    } cancel: {
                                        editing = nil
                                    }
                                }
                            }
                            .id(index)
                            // Addressed by identifier because every `staticText` in this
                            // window publishes an empty `label` on this macOS — see
                            // `.scratch/ui-tests-never-ran/`. A count is what a UI test can
                            // assert on when the words are unreachable.
                            .accessibilityIdentifier("log-row")
                    }
                    // The thing the view follows. Zero-height, so it never claims a row.
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchor)
                }
                .padding(8)
                .background(
                    // Where the content's bottom edge sits inside the clip, which is how the
                    // view learns the DM scrolled up. SwiftUI has no scroll-offset binding on
                    // macOS 15, so the position is read from the geometry instead.
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: LogScrollOffset.self,
                            value: geometry.frame(in: .named(Self.scrollSpace)).maxY)
                    })
            }
            .coordinateSpace(name: Self.scrollSpace)
            .onPreferenceChange(LogScrollOffset.self) { contentMaxY in
                isFollowing = LogViewPolicy.isFollowing(contentMaxY: contentMaxY,
                                                        viewportHeight: viewportHeight)
            }
            .alert(RemoveLinePrompt.title, isPresented: isRemoving) {
                Button("Remove", role: .destructive) {
                    if let target = removing { onEdit(target, .remove) }
                    removing = nil
                }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                Text(RemoveLinePrompt.message)
            }
            .onAppear { scrollToBottom(proxy) }
            .onChange(of: rows.count) { _, _ in
                guard isFollowing else { return }
                scrollToBottom(proxy)
            }
        }
    }

    /// **Change…** where the Line can take one, and **Remove** on every Line the DM may edit.
    /// A row with no target has no menu at all — a heading or a boundary is structure.
    @ViewBuilder
    private func menu(for addressed: AddressedLogRow, at index: Int) -> some View {
        if let target = addressed.target {
            if addressed.row.canBeEdited {
                Button("Change…") { editing = index }
            }
            Button("Remove", role: .destructive) { removing = target }
        }
    }

    private func isEditing(_ index: Int) -> Binding<Bool> {
        Binding(get: { editing == index },
                set: { if !$0, editing == index { editing = nil } })
    }

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        // Deferred a runloop turn: on the first layout the anchor has no position yet, and
        // scrolling to it does nothing.
        DispatchQueue.main.async {
            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
        }
    }
}

/// Where the content's bottom edge sits in the ScrollView's coordinate space.
///
/// `LogViewPolicy.isFollowing` is what reads it, and it needs the viewport's height to mean
/// anything — at the bottom this value *is* the viewport's height, not zero.
private struct LogScrollOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// One row. Indentation carries the grouping; colour carries what kind of thing it is.
struct LogRowView: View {
    let row: LogRow
    let unit: DistanceUnit

    var body: some View {
        switch row {
        case .mapSeparator:
            separator(LogRowText.describe(row, unit: unit))
        case .roundHeading:
            heading(LogRowText.describe(row, unit: unit))
        default:
            line
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let time = timestamp {
                Text(time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            Text(LogRowText.describe(row, unit: unit))
                .font(font)
                .foregroundStyle(colour)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(row.indent) * 14)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 6)
    }

    /// A Map change, drawn as the section break it is. The same treatment the Order's bench
    /// divider uses, so one list in this app does not invent a second way to break a section.
    private func separator(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Divider().padding(.vertical, 4)
            Text(text)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        }
    }

    /// Only the Lines that carry a time show one. A Turn carries `endedAt` — when it
    /// *finished* — which is not a fact a DM wants, and ADR-0016 never compares these anyway.
    private var timestamp: String? {
        switch row {
        case let .sessionStarted(at), let .sessionEnded(at),
             let .comment(_, at), let .pawnMoved(_, _, at),
             let .savingThrow(_, _, _, at), let .abilityCheck(_, _, _, at),
             let .characterChanged(_, at), let .longRest(_, at):
            LogRowText.time(at)
        default:
            nil
        }
    }

    private var font: Font {
        switch row {
        case .turn, .liveTurn: .callout.weight(.medium)
        case .encounterStarted, .encounterEnded, .sessionStarted, .sessionEnded:
            .caption.weight(.semibold)
        default: .callout
        }
    }

    /// Problems must read as problems. An unreadable Line or an unresolvable fight is not
    /// content, and drawing it like content is how a log comes to lie quietly.
    private var colour: HierarchicalShapeStyle {
        switch row {
        case .unreadableLine, .encounterUnreadable, .orphanCorrection: .tertiary
        case .change, .correctionChange, .correction: .secondary
        case .sessionStarted, .sessionEnded, .encounterStarted, .encounterEnded: .secondary
        default: .primary
        }
    }
}

/// The fields of one Line, for the DM to change (ADR-0038).
///
/// Shaped by what the Line is: a Comment or a note is its text; a Roll is its face, Modifier
/// and Difficulty Class, never who rolled or what for; a value Change is its new value, a
/// Condition Change its Condition, a concentration Change whether it began. Return saves,
/// Escape cancels, and an empty text is refused — removing is the other menu item.
struct LineEditor: View {
    let row: LogRow
    let save: (LineEdit) -> Void
    let cancel: () -> Void

    /// What the fields are, from what the Line is.
    private enum Form {
        case text
        case roll
        /// A number; `optional` when the value may be blank, as hit points may.
        case number(optional: Bool)
        case condition
        case flag
    }

    private let form: Form
    @State private var text = ""
    @State private var d20: Int?
    @State private var modifier = 0
    @State private var difficultyClass: Int?
    @State private var number: Int?
    @State private var condition = Condition.blinded
    @State private var flag = false

    init(row: LogRow, save: @escaping (LineEdit) -> Void, cancel: @escaping () -> Void) {
        self.row = row
        self.save = save
        self.cancel = cancel
        var roll: Roll?
        switch row {
        case let .comment(text, _):
            form = .text
            _text = State(initialValue: text)
        case let .savingThrow(_, _, value, _), let .abilityCheck(_, _, value, _):
            form = .roll
            roll = value
        case let .change(change, _), let .correctionChange(change, _):
            switch change {
            case let .noteAdded(_, text):
                form = .text
                _text = State(initialValue: text)
            case let .savingThrow(_, _, _, value), let .abilityCheck(_, _, _, value):
                form = .roll
                roll = value
            case let .hpChanged(_, _, to), let .maxHPChanged(_, _, to):
                form = .number(optional: true)
                _number = State(initialValue: to)
            case let .tempHPChanged(_, _, to), let .acChanged(_, _, to),
                 let .exhaustionChanged(_, _, to):
                form = .number(optional: false)
                _number = State(initialValue: to)
            case let .conditionAdded(_, value), let .conditionRemoved(_, value):
                form = .condition
                _condition = State(initialValue: value)
            case let .concentrationChanged(_, value):
                form = .flag
                _flag = State(initialValue: value)
            default:
                form = .text
            }
        default:
            form = .text
        }
        if let roll {
            _d20 = State(initialValue: roll.d20)
            _modifier = State(initialValue: roll.modifier)
            _difficultyClass = State(initialValue: roll.difficultyClass)
        }
    }

    /// What Save would write, or nil while the fields cannot make one the Line takes.
    private var edit: LineEdit? {
        fieldsEdit.flatMap { LineEditPolicy.canSave($0, for: row) ? $0 : nil }
    }

    private var fieldsEdit: LineEdit? {
        switch form {
        case .text:
            LineEditPolicy.canSave(text: text) ? .text(text) : nil
        case .roll:
            d20.map { .roll(Roll(d20: $0, modifier: modifier, difficultyClass: difficultyClass)) }
        case let .number(optional):
            optional || number != nil ? .number(number) : nil
        case .condition:
            .condition(condition)
        case .flag:
            .flag(flag)
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            fields
            HStack {
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(edit == nil)
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var fields: some View {
        switch form {
        case .roll:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Text("d20 roll:").padding(.top, 6)
                    D20Faces(face: $d20)
                }
                HStack(spacing: 10) {
                    Text("Modifier:")
                    NumberField(value: modifier, identifier: "log-roll-modifier", width: 60,
                                edited: { modifier = $0 ?? 0 }) { modifier = $0 ?? 0 }
                    Spacer()
                    Text("Difficulty Class:")
                    NumberField(value: difficultyClass, identifier: "log-roll-difficulty-class",
                                width: 60, edited: { difficultyClass = $0 }) { difficultyClass = $0 }
                }
            }
            .frame(width: 440)
        case .number:
            NumberField(value: number, identifier: "log-change-value", width: 60,
                        submitted: commit, edited: { number = $0 }) { number = $0 }
        case .condition:
            Picker("", selection: $condition) {
                ForEach(Condition.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200)
        case .flag:
            Toggle("Concentrating", isOn: $flag)
        case .text:
            TextField("", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .frame(width: 280)
                .onSubmit(commit)
        }
    }

    private func commit() {
        guard let edit else { return }
        save(edit)
    }
}
