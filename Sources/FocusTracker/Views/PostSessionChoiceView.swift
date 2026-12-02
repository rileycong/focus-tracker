import SwiftUI

/// The minimal post-session choice (issue #23, PRD §14.1, §20.7): after the
/// end-of-session modal is submitted, the flow stops here for the explicit
/// choice — **Start Next Session**, **Take Break**, or **Back to Tasks**.
/// Back to Tasks is pure routing after either successful submission outcome;
/// it starts and logs nothing. NOTHING auto-starts
/// and NO break auto-begins (§14.1; §19 non-goals: automatic break start).
/// Presented by the app shell's ONE phase-driven path for
/// `AppPhase.postSessionChoice` (inline view — the engineer's choice
/// documented on the phase: after the blocking modal the timer has nothing
/// to render under a sheet, so a full calm screen is more honest than a
/// small sheet over nothing).
///
/// # Partial-outcome warning (issue #23 criterion 3)
/// On the `.completionFailedAfterLog` path the phase payload carries the
/// §6.5 completion failure, surfaced here INLINE so the insertion does not
/// swallow #22's documented guidance: the session IS logged, the task was
/// NOT marked Done — complete it manually from the task list.
///
/// # Break duration (issue #23 criterion 5, §14.2)
/// Configurable BEFORE the break starts, right at this choice step
/// (engineer's choice, documented placement): a stepper over whole minutes,
/// defaulting to the pinned 5 minutes, feeding `AppModel.takeBreak(duration:)`.
/// No mid-break reconfiguration exists.
struct PostSessionChoiceView: View {
    /// The composition root — `chooseStartNextSession()` and
    /// `takeBreak(duration:)` are the pinned paths.
    /// Issue #34 amends #23's pinned exit: Start Next Session now opens
    /// the session-start sheet directly (the `.sessionStart` phase)
    /// instead of returning to Tasks.
    let model: AppModel
    /// The §6.5 completion failure carried from the
    /// `.completionFailedAfterLog` submission; nil on the `.success` path.
    let completionFailure: VaultStoreError?

    @State private var breakMinutes = 5
    @State private var customBreak = false
    @State private var breakStartFailure: String?

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Text("Session saved")
                        .font(WorkspaceTypography.font(26, emphasized: true))
                        .accessibilityLabel("Session logged")
                        .accessibilityAddTraits(.isHeader)
                    if let failure = completionFailure {
                        partialWarning(failure)
                            .padding(.top, DesignTokens.spacingM)
                    }
                    breakSection
                        .padding(.top, 22)
                    Divider()
                        .padding(.vertical, 18)
                    HStack(spacing: 10) {
                        Button("Start Next Session", action: model.chooseStartNextSession)
                            .activateOnReturn(perform: model.chooseStartNextSession)
                        Button("Back to Tasks", action: model.chooseBackToTasks)
                            .activateOnReturn(perform: model.chooseBackToTasks)
                    }
                    .buttonStyle(.bordered)
                    if let failureText = breakStartFailure {
                        Text(failureText)
                            .font(DesignTokens.annotationFont)
                            .foregroundStyle(DesignTokens.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, DesignTokens.spacingM)
                    }
                }
                .font(WorkspaceTypography.font(14))
                .controlSize(.regular)
                .frame(maxWidth: 365)
                .padding(DesignTokens.spacingL)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(DesignTokens.background)
    }

    /// The #22 partial-outcome guidance, inline (criterion 3) — the same
    /// honest message the modal's partial path documented, now kept visible
    /// while the user decides what's next.
    private func partialWarning(_ failure: VaultStoreError) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text(
                "Session logged, but the task was not marked Done — "
                    + "complete it manually from the task list."
            )
            .font(DesignTokens.annotationFont)
            .foregroundStyle(DesignTokens.warning)
            .fixedSize(horizontal: false, vertical: true)
            Text(failure.description)
                .font(DesignTokens.annotationFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.spacingM)
        .frame(maxWidth: 420, alignment: .leading)
        .background(DesignTokens.bannerBackground)
        .cornerRadius(DesignTokens.cornerRadius)
    }

    private var breakSection: some View {
        VStack(spacing: 10) {
            Text("Break duration")
                .font(WorkspaceTypography.font(14, emphasized: true))
            HStack(spacing: 8) {
                ForEach([5, 10, 15], id: \.self) { minutes in
                    SessionChoiceChip(title: "\(minutes) min", selected: !customBreak && breakMinutes == minutes) {
                        customBreak = false
                        breakMinutes = minutes
                    }
                }
                SessionChoiceChip(title: "Custom", selected: customBreak) { customBreak = true }
            }
            if customBreak {
                Stepper("\(breakMinutes) min", value: $breakMinutes, in: 1...60)
                    .frame(width: 128)
                    .accessibilityLabel("Custom break duration")
                    .accessibilityValue("\(breakMinutes) minutes")
            }
            Button("Take Break", action: takeBreak)
                .activateOnReturn(perform: takeBreak)
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.workspaceStatus(.inProgress).tint.opacity(0.65))
        }
    }

    private func takeBreak() {
        do {
            try model.takeBreak(duration: TimeInterval(breakMinutes) * 60)
        } catch {
            breakStartFailure = String(describing: error)
        }
    }
}

struct SessionChoiceChip: View {
    let title: String
    let selected: Bool
    var keyboardFocus: FocusState<Bool>.Binding? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? DesignTokens.focusRing.opacity(0.25) : .white.opacity(0.09),
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .activateOnReturn(focus: keyboardFocus, perform: action)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
