import SwiftUI

/// The #19 session-start sheet presentation request, wired by `TasksView`
/// like the #16/#17 sheet requests. Fresh identity per presentation (the
/// `let id = UUID()` pattern of `TaskFormRequest`), plus the optional
/// preselected target for the row context-menu entry points.
///
/// Issue #34 generalizes the pre-selection: with no row hand-off (the
/// toolbar entry passes nil), `TasksView` composes the model's #34
/// last-session target (`lastSessionTargetID`) — every entry point
/// pre-selects the previous session's task when it is still planning-
/// eligible; the eligibility filter lives in
/// `SessionStartPicker.preselectedTargetID(requesting:in:)`, applied by
/// the sheet at construction as its initial selection state (issue #42:
/// seeded, not onAppear-driven).
struct SessionStartRequest: Identifiable {
    let id = UUID()
    /// The task/subtask ID pre-selected in the picker (issue #19
    /// nice-to-have): a row's context menu hands over that row's ID; the
    /// toolbar entry passes nil. An ID that is not planning-eligible (the
    /// context menus only offer the action on eligible rows anyway, but an
    /// inventory may change in between) simply leaves the picker without a
    /// selection — never a crash.
    let preselectedTargetID: UUID?
}

/// The session-start sheet (issue #19, PRD §8.6, §9.1, §9.2): from here the
/// user either (a) **picks an eligible existing task/subtask** — the pure
/// `SessionStartPicker` grouping over the plain inventory, searchable — or
/// (b) **creates an ad-hoc task inline** (title + at least one category,
/// PRD §8.6, reusing #16's `TaskFormState` category token logic verbatim),
/// then starts a focus session with a configurable duration (default 25
/// minutes, PRD §9.2).
///
/// # Wiring
/// The view performs **no model work itself**: the `onStart`/`onStartAdHoc`
/// closures are wired by `TasksView` to `AppModel.startSession` /
/// `AppModel.startAdHocSession`. Every typed refusal (`SessionStartOutcome
/// .refused`) surfaces **inline in the sheet** — the sheet stays open and
/// shows the reason — while a thrown I/O error (not a user decision) is
/// shown inline through its localized description for the same reason.
/// `.started` dismisses the sheet; the app phase swap to the timer screen
/// is the model's job.
///
/// # Pre-selection (issues #34 + #42)
/// The caller's `preselectedTargetID` (a row hand-off, else the last
/// session's target) seeds the picker's selection as INITIAL `@State` at
/// construction, eligibility-filtered through the pure
/// `SessionStartPicker.preselectedTargetID(requesting:in:)` (#34's
/// composition over the unchanged #9/#41 rule). Construction-time seeding
/// is the #42 fix — see the init's root-cause note.
///
/// # Duration field (documented engineer's choice)
/// A plain minutes text field defaulting to "25". Invalid input (empty,
/// non-numeric, zero, negative, fractional — `parseDurationMinutes`) both
/// disables Start **and** shows an inline hint: the issue pins
/// "prevented or typed-refused", and prevention needs no extra refusal case
/// in the model's pinned refusal order. No fixed preset buttons (PRD §9.2).
struct SessionStartView: View {

    /// The sheet's two modes: pick an existing eligible target, or create
    /// the ad-hoc task inline (PRD §8.6's two paths).
    enum Mode: Hashable {
        case pick
        case create
    }

    /// The inventory snapshot to pick from (`AppModel.tasks` at presentation
    /// time — the sheet is short-lived; no live sync needed).
    let tasks: [TaskItem]
    let catalog: TaskWorkspaceCatalog?
    /// The category combobox's suggestion list (#16 pattern:
    /// `TaskFormState.knownCategoryNames(in:)`, gathered by `TasksView`).
    let knownCategoryNames: [String]
    /// The preselected target ID: a row's context-menu hand-off (#19), or
    /// the caller's #34 composition (row hand-off, else the last session's
    /// target) — eligibility-filtered at construction into the sheet's
    /// initial selection state (see the init).
    let preselectedTargetID: UUID?
    /// The start handler over an existing target (→ `AppModel.startSession`).
    let onStart: (UUID, TimeInterval) async throws -> AppModel.SessionStartOutcome
    /// The ad-hoc start handler (→ `AppModel.startAdHocSession`).
    let onStartAdHoc: (String, [String], TimeInterval) async throws
        -> AppModel.SessionStartOutcome

    /// Cancel behavior (issue #34): the phase-driven session-start
    /// presentation is not a dismissal context, so the app shell hands
    /// over `AppModel.cancelSessionStart()`; the #19 Tasks-presented
    /// sheet passes nothing and keeps the `dismiss()` fallback.
    var onCancel: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .pick
    @State private var query = ""
    @State private var selectedRow: OutlineRowID?
    @State private var collapsedRows: Set<OutlineRowID> = []
    @FocusState private var pickerFocused: Bool
    @FocusState private var pickModeFocused: Bool
    @FocusState private var createModeFocused: Bool
    @FocusState private var cancelFocused: Bool
    /// The ad-hoc form state — #16's `TaskFormState` reused wholesale: only
    /// the title and category fields are exposed (PRD §8.6: "no other
    /// fields — optional metadata is added later via the normal forms"), and
    /// the status is pinned to In Progress by the model's ad-hoc path.
    @State private var adHoc = TaskFormState()
    @State private var durationText = "25"
    @State private var inlineMessage: String?
    @State private var isStarting = false

    // MARK: - Init

    /// Seed each presentation from the caller's eligible target, including after a break.
    init(
        tasks: [TaskItem],
        catalog: TaskWorkspaceCatalog? = nil,
        knownCategoryNames: [String],
        preselectedTargetID: UUID?,
        onStart: @escaping (UUID, TimeInterval) async throws
            -> AppModel.SessionStartOutcome,
        onStartAdHoc: @escaping (String, [String], TimeInterval) async throws
            -> AppModel.SessionStartOutcome,
        onCancel: (() -> Void)? = nil
    ) {
        self.tasks = tasks
        self.catalog = catalog
        self.knownCategoryNames = knownCategoryNames
        self.preselectedTargetID = preselectedTargetID
        self.onStart = onStart
        self.onStartAdHoc = onStartAdHoc
        self.onCancel = onCancel
        let initialID = Self.initialSelectedTargetID(requesting: preselectedTargetID, in: tasks)
        _selectedRow = State(initialValue: initialID.flatMap { OutlineRowID.vaultTarget($0, in: tasks) })
    }

    // MARK: - Derived state

    private var selectedTargetID: UUID? {
        guard let selectedRow, let id = selectedRow.itemID,
              pickerRows.contains(where: { $0.id == selectedRow }),
              OutlineRowID.vaultTarget(id, in: tasks) == selectedRow,
              selectedRow.item(in: tasks) != nil else { return nil }
        return id
    }

    private var pickerRows: [SessionPickerRow] {
        SessionPickerRow.visibleRows(in: tasks, query: query, collapsed: collapsedRows, catalog: catalog)
    }

    /// The parsed duration in minutes (nil = invalid — Start disabled).
    private var durationMinutes: Int? {
        Self.parseDurationMinutes(durationText)
    }

    private var canStart: Bool {
        guard !isStarting, durationMinutes != nil else { return false }
        switch mode {
        case .pick: return selectedTargetID != nil
        case .create: return adHoc.isValid
        }
    }

    /// The category combobox's suggestions: the inventory's known names the
    /// form has not committed yet (#16 combobox pattern).
    private var categorySuggestions: [String] {
        knownCategoryNames.filter { !adHoc.containsCategory(named: $0) }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start Session")
                .font(WorkspaceTypography.font(21, emphasized: true))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: DesignTokens.spacingXS) {
                SessionChoiceChip(title: "Pick a task", selected: mode == .pick, keyboardFocus: $pickModeFocused) {
                    mode = .pick
                }
                SessionChoiceChip(title: "New ad-hoc task", selected: mode == .create, keyboardFocus: $createModeFocused) {
                    mode = .create
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Start mode")

            switch mode {
            case .pick: pickerSection
            case .create: adHocSection
            }

            Divider()
            footer
        }
        .font(WorkspaceTypography.font(14))
        .controlSize(.regular)
        .padding(22)
        .frame(width: 520, height: 520)
        .background(DesignTokens.background)
        .defaultFocus($pickerFocused, true)
        .task {
            await Task.yield()
            if mode == .pick { pickerFocused = true }
        }
    }

    // MARK: - Mode (a): the eligible picker

    private var pickerSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.spacingS) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search tasks", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("session.search")
            }
            .font(WorkspaceTypography.font(14))
            .padding(DesignTokens.spacingS)
            .background(DesignTokens.workspaceSidebar, in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.cornerRadius)
                    .strokeBorder(DesignTokens.divider)
                    .allowsHitTesting(false)
            }
            .padding(.bottom, 8)
            if pickerRows.isEmpty {
                ContentUnavailableView(
                    query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "No eligible tasks" : "No matching tasks",
                    systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            let rows = pickerRows
                            ForEach(rows) { row in
                                if case .project = row.id, row.id != rows.first?.id {
                                    Rectangle()
                                        .fill(DesignTokens.divider)
                                        .frame(height: 1)
                                        .padding(.vertical, DesignTokens.spacingS)
                                }
                                pickerRow(row)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .outlineKeyboard(focused: $pickerFocused) { key in
                        switch KeyboardOutline(rows: pickerRows.map(\.outline)).move(key, from: selectedRow) {
                        case .select(let id): selectedRow = id
                        case .expand(let id, let expanded): setPickerExpansion(id, expanded: expanded)
                        case nil: break
                        }
                    }
                    .focusEffectDisabled(selectedRow != nil)
                    .onChange(of: selectedRow, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .onChange(of: query) { _, _ in
            collapsedRows.removeAll()
            reconcilePickerSelection()
        }
        .onChange(of: tasks) { _, _ in reconcilePickerSelection() }
    }

    private func pickerRow(_ row: SessionPickerRow) -> some View {
        HStack(spacing: DesignTokens.spacingS) {
            if let expanded = row.outline.isExpanded {
                Button {
                    setPickerExpansion(row.id, expanded: !expanded)
                    selectedRow = row.id
                    pickerFocused = true
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: DesignTokens.tasksChevronIconSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel("\(expanded ? "Collapse" : "Expand") \(row.title)")
            }
            Button {
                selectedRow = row.id
                pickerFocused = true
            } label: {
                HStack(spacing: DesignTokens.spacingS) {
                    if let status = row.status {
                        Circle()
                            .fill(DesignTokens.statusColor(status))
                            .frame(width: DesignTokens.tasksStatusDotSize, height: DesignTokens.tasksStatusDotSize)
                            .accessibilityLabel(status.rawValue)
                    }
                    Text(row.title)
                        .font(row.font)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.spacingS)
                    if let count = row.count {
                        Text("\(count)")
                            .font(DesignTokens.tasksMetadataFont)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityAddTraits(selectedRow == row.id ? .isSelected : [])
        }
        .padding(.vertical, row.target == nil ? DesignTokens.spacingS : DesignTokens.tasksRowVerticalPadding)
        .padding(.horizontal, DesignTokens.spacingS)
        .outlineSelection(row.id, selection: selectedRow, focused: pickerFocused)
        .padding(.leading, row.indent)
    }

    private func setPickerExpansion(_ id: OutlineRowID, expanded: Bool) {
        if expanded { collapsedRows.remove(id) }
        else { collapsedRows.insert(id) }
        reconcilePickerSelection(fallback: id)
    }

    private func reconcilePickerSelection(fallback: OutlineRowID? = nil) {
        if let selectedRow, !pickerRows.contains(where: { $0.id == selectedRow }) {
            self.selectedRow = fallback
        }
    }

    // MARK: - Mode (b): the ad-hoc task

    private var adHocSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TextField("Title", text: $adHoc.title)
                    .textFieldStyle(.roundedBorder)
                VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
                    categoryField
                    if !adHoc.categoryNames.isEmpty {
                        categoryChips
                    }
                }
            }
            .padding(.vertical, 3)
        }
    }

    /// The #16 category combobox pattern, compact: Enter commits the whole
    /// draft, commas commit complete segments, and the menu offers the
    /// inventory's known names not yet committed.
    private var categoryField: some View {
        HStack(spacing: DesignTokens.spacingS) {
            TextField("Category (Enter or comma to add)", text: $adHoc.categoryDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { adHoc.commitWholeDraft() }
                .onChange(of: adHoc.categoryDraft) { _, _ in
                    adHoc.commitCompletedCategorySegments()
                }
            if !categorySuggestions.isEmpty {
                Menu {
                    ForEach(categorySuggestions, id: \.self) { name in
                        Button(name) { adHoc.commitCategory(name) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(DesignTokens.adHocFieldFont)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Suggested categories from the vault")
            }
        }
    }

    private var categoryChips: some View {
        FlowChips(names: adHoc.categoryNames) { name in
            adHoc.removeCategory(name)
        }
    }

    // MARK: - Footer (duration + refusal surface + actions)

    private var footer: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            if let message = inlineMessage {
                Text(message)
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(DesignTokens.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                HStack(spacing: DesignTokens.spacingXS) {
                    Text("Duration")
                        .font(WorkspaceTypography.font(13))
                        .foregroundStyle(.secondary)
                    TextField("25", text: $durationText)
                        .frame(width: 52)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .accessibilityLabel("Duration (min)")
                    Text("min")
                        .font(WorkspaceTypography.font(13))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .activateOnReturn(focus: $cancelFocused, perform: cancel)
                    .keyboardShortcut(.cancelAction)
                Button {
                    start()
                } label: {
                    if isStarting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Start", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.focusRing.opacity(0.70))
                .keyboardShortcut(pickModeFocused || createModeFocused || cancelFocused ? nil : .defaultAction)
                .disabled(!canStart)
            }
        }
    }

    // MARK: - Actions

    private func cancel() {
        // Phase-driven sheets route through the caller. Tasks sheets dismiss locally.
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func start() {
        guard canStart, let minutes = durationMinutes else { return }
        let selectedID = selectedTargetID
        let startMode = mode
        let seconds = TimeInterval(minutes) * 60
        isStarting = true
        inlineMessage = nil
        let adHocTitle = adHoc.title
        let adHocCategories = adHoc.categoryNames
        Task {
            do {
                let outcome: AppModel.SessionStartOutcome
                switch startMode {
                case .pick:
                    guard let selectedID else {
                        isStarting = false
                        return
                    }
                    outcome = try await onStart(selectedID, seconds)
                case .create:
                    outcome = try await onStartAdHoc(adHocTitle, adHocCategories, seconds)
                }
                finish(outcome)
            } catch {
                // A thrown I/O failure (not a user decision) surfaces inline
                // for the same reason the typed refusals do.
                isStarting = false
                inlineMessage = error.localizedDescription
            }
        }
    }

    private func finish(_ outcome: AppModel.SessionStartOutcome) {
        isStarting = false
        switch outcome {
        case .started:
            dismiss()
        case .refused(let refusal):
            inlineMessage = Self.refusalMessage(refusal)
        }
    }

    // MARK: - Pure helpers (unit-tested)

    /// The sheet's initial picker selection (issue #42): the caller's
    /// requested target — the #34 last-session target for the phase-driven
    /// and manual entries, a row's ID for the context-menu entry — when it
    /// is planning-eligible in the presented inventory, else nil (no
    /// selection). A pure delegation to
    /// `SessionStartPicker.preselectedTargetID(requesting:in:)` — the #34
    /// composition over the UNCHANGED #9/#41 eligibility rule — so the
    /// construction-time seed (see the init) is unit-testable like the
    /// sheet's other pure helpers: Done/Blocked/Dropped, a hidden
    /// ancestor (#41), an absent ID and no request all resolve to nil by
    /// pinned design, while an eligible To Do/In Progress task or subtask
    /// (any depth, all-active ancestors) resolves to itself.
    static func initialSelectedTargetID(
        requesting requestedID: UUID?, in tasks: [TaskItem]
    ) -> UUID? {
        SessionStartPicker.preselectedTargetID(requesting: requestedID, in: tasks)
    }

    /// The duration field's parse rule (issue #19): a positive whole number
    /// of minutes; nil for anything else (empty, non-numeric, zero,
    /// negative, fractional). Documented choice: invalid input *prevents*
    /// starting (Start disabled + inline hint) rather than adding a refusal
    /// case to the model's pinned order.
    static func parseDurationMinutes(_ raw: String) -> Int? {
        guard
            let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            value >= 1
        else { return nil }
        return value
    }

    /// The user-facing inline copy for each typed refusal (the sheet stays
    /// open and shows the reason — never an alert storm, #19).
    static func refusalMessage(_ refusal: AppModel.SessionStartRefusal) -> String {
        switch refusal {
        case .manualSessionUnresolved:
            return "Finish or close Log Past Session before starting a session."
        case .sessionAlreadyActive:
            return "A session is already running."
        case .sessionEndingUnresolved:
            return
                "A session just ended — finish the wrap-up form before starting a new one."
        case .breakActive:
            return
                "A break is running — finish or end the break before starting a session."
        case .postSessionChoiceActive:
            return
                "Choose what's next (start a session or take a break) before starting one here."
        case .vaultNotConfigured:
            return "No vault is configured. Choose a vault folder first."
        case .pendingRecoveryUnresolved:
            return
                "A recovered session is waiting to be resumed or ended. Resolve it before starting a new one."
        case .unknownTarget:
            return "That task is no longer in the inventory. Close this sheet and try again."
        case .targetRefused(_, .blocked):
            return "This item is Blocked — unblock it before starting a session."
        case .targetRefused(_, .dropped):
            return "This item is Dropped — restore it before starting a session."
        case .targetRefused(_, .alreadyDone):
            return "This item is already Done — nothing to work on."
        case .adHocTaskInvalid:
            return "An ad-hoc task needs a title and at least one category."
        case .adHocCreationFailed(let error):
            return "Could not save the ad-hoc task: \(error)"
        }
    }
}

/// A minimal wrapping chip row (the #16 form's category chip language,
/// compact enough for the sheet): each committed name as a capsule with a
/// remove button. #40 amendment 4: the chips render at the ad-hoc form's
/// own `adHocChipFont`/`adHocChipRemoveIconSize` scale so they stay
/// coherent with the one-step-up entry fields (the #16 forms keep the
/// shared `chipFont`/`chipRemoveIconSize`).
private struct FlowChips: View {
    let names: [String]
    let onRemove: (String) -> Void

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)],
            alignment: .leading,
            spacing: DesignTokens.spacingS
        ) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: DesignTokens.spacingXS) {
                    Text(name)
                        .font(DesignTokens.adHocChipFont)
                        .lineLimit(1)
                    Button {
                        onRemove(name)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: DesignTokens.adHocChipRemoveIconSize))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Remove \(name)"))
                }
                .padding(.horizontal, DesignTokens.spacingS)
                .padding(.vertical, DesignTokens.spacingS)
                .background(DesignTokens.chipBackground)
                .cornerRadius(DesignTokens.cornerRadius)
            }
        }
    }
}
