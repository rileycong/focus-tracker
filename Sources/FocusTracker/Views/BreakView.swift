import SwiftUI

/// The break countdown screen (issue #23, PRD §14.2–§14.4, §21): shown
/// exactly while `AppPhase.breakActive` is up — swapped in by the app
/// shell's ONE phase-driven path. Dark, minimal, calm, the session timer's
/// single-priority layout without any of the session context.
///
/// **Presentation (engineer's choice, documented):** the circular ring with
/// the big monospaced countdown inside it — the same calm shape the session
/// timer uses (PRD §21), so the two countdowns read as one visual language.
///
/// **Deliberately NOT shown (pinned do-not-show list, §14.4):** task
/// title/project/categories, "Session N today", ratings, notes, overrun
/// time (the timer stops at expiry; time past expiry is never counted,
/// displayed or logged). A break links to no task and collects no ratings —
/// ratings are collected only after work sessions.
///
/// # Ticking (issue #23 criterion 13, the #20/#21 pattern)
/// A `TimelineView(.periodic)` re-renders about once per second and derives
/// every displayed value from the engine's pure functions through the
/// `AppModel` passthroughs (`breakRemainingSeconds`, `breakProgressFraction`,
/// `isBreakExpired`) — nothing mutates the engine.
///
/// # Expiry (pinned semantics, §14.3)
/// When the countdown hits 0 the ring completes (full "done" color) and an
/// IN-APP notification banner appears — keyed off the model's observable
/// `isBreakExpired` state, re-read on every tick. NOT a system notification
/// (no `UNUserNotificationCenter`). #60: the ~1 s watcher starts media pulses
/// and shared shake regardless of focus, until explicit acknowledgment.
/// Focus-back and presentation changes never end/log/route a break.
///
/// # Controls (issue #23 criteria 14/16; post-expiry label amended by #42;
/// collapse added by #43)
/// While the break runs: **End break early** (`endEarlyLabel`) — ends the
/// break now and logs the actual timed duration (§14.4). After expiry the
/// same control becomes **Stop alarm** (`postExpiryLabel`, #60) — the
/// break ends and logs at that acknowledgment and the flow routes to the
/// `.sessionStart` phase, so the session-start sheet opens directly with
/// the last session's target pre-selected (#34; the label used to read
/// "Back to tasks", which only described #23's pre-#34 `.tasksView`
/// exit — the routing had already changed, the label hadn't). One model
/// API (`AppModel.endBreak()`), two labels — the control shape is the
/// engineer's choice, the behavior is pinned.
///
/// # Compact collapse (issue #43)
/// A **Mini** control (the focus timer's placement language — bordered,
/// in the controls row, next to the end control) flips the model's
/// `isMiniBreakActive` via `collapseToMiniBreak()`: the app shell swaps
/// this screen for the countdown-only `MiniBreakView` and the SAME #37
/// presentation controller compacts the main window. `BreakView` only
/// exists while a break runs, so the control can never appear otherwise;
/// `collapseToMiniBreak()` still guards break-active (the
/// `collapseToMiniTimer` precedent).
struct BreakView: View {
    /// The composition root — the break passthroughs and the pinned
    /// `endBreak()` path.
    let model: AppModel

    /// The end-control's label while the break is still running (issue
    /// #42: hoisted from the inline literal to a testable constant; the
    /// wording is unchanged — ends now, logs the actual timed duration).
    static let endEarlyLabel = "End break early"

    /// #60 explicit acknowledgment, retaining #34/#42 picker routing.
    static let postExpiryLabel = "Stop alarm"
    static let acknowledgmentHint = "End the break and open the next-session picker."

    private func endBreak() {
        Task { await model.endBreak() }
    }

    private var keyboardActions: [AppKeyboardCommand: () -> Void] {
        guard case .breakActive = model.appPhase else { return [:] }
        return [.endSessionOrBreak: endBreak,
            .toggleMini: model.collapseToMiniBreak]
    }

    var body: some View {
        GeometryReader { geometry in
            let diameter = SessionRingLayout.diameter(for: geometry.size)
            ScrollView {
                VStack(spacing: 0) {
                    Text("Break")
                        .font(DesignTokens.sessionTitleFont)
                        .accessibilityAddTraits(.isHeader)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(spacing: 0) {
                            ringBlock(diameter: diameter)
                                .padding(.top, 16)
                            expiryBanner
                                .opacity(model.isBreakExpired ? 1 : 0)
                                .accessibilityHidden(!model.isBreakExpired)
                                .padding(.top, 10)
                            controls
                                .padding(.top, 14)
                        }
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, DesignTokens.spacingL)
                .padding(.vertical, DesignTokens.spacingM)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .expiryAlarmShake(isActive: model.isExpiryAlarmActive)
        }
        .background(DesignTokens.background)
        .focusedSceneValue(\.appKeyboardActions, keyboardActions)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                model.evaluateBreakExpiry()
            }
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private func ringBlock(diameter: CGFloat) -> some View {
        let remaining = model.breakRemainingSeconds ?? 0
        let progress = model.breakProgressFraction
        let expired = model.isBreakExpired
        let arc = TimerDisplay.ringArc(progressFraction: progress)
        ZStack {
            // Track.
            Circle()
                .strokeBorder(DesignTokens.divider, lineWidth: SessionRingLayout.lineWidth)
            // Remaining arc: from the clamped progress offset to 1 — the
            // ring shrinks as time passes. At expiry the geometry swaps to
            // the FULL circle (0→1) via the pure, regression-tested
            // `TimerDisplay.ringArc`, completing into the subtle "done"
            // color.
            Circle()
                .trim(from: arc.from, to: arc.to)
                .stroke(
                    expired
                        ? DesignTokens.workspaceStatus(.done).tint
                        : DesignTokens.workspaceStatus(.inProgress).tint,
                    style: StrokeStyle(
                        lineWidth: SessionRingLayout.lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(SessionRingLayout.lineWidth / 2)
                .animation(DesignTokens.ringTickAnimation, value: arc)
            Text(TimerDisplay.countdownText(remainingSeconds: remaining))
                .font(DesignTokens.sessionCountdownFont(diameter * 0.19))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(expired ? DesignTokens.workspaceStatus(.done).tint : Color.primary)
        }
        .frame(width: diameter, height: diameter)
    }

    /// The in-app break-finished notification (criterion 15): a persistent
    /// banner retained alongside the #60 repeating alarm in the full view.
    private var expiryBanner: some View {
        Text("Break finished — head back when you're ready.")
            .font(WorkspaceTypography.font(13, emphasized: true))
            .foregroundStyle(DesignTokens.workspaceStatus(.done).tint)
    }

    /// The controls row (issue #43): the collapse control — the focus
    /// timer's "Mini" placement language (bordered, `pip.enter`, next to
    /// the end control) — plus the one end control with its two #42 labels.
    /// Both re-derive on every ~1 s tick inside the enclosing
    /// `TimelineView`, so the end control's label swaps at expiry.
    private var controls: some View {
        HStack(spacing: DesignTokens.spacingM) {
            // Collapse-to-mini (issue #43): flips the model's mini-break
            // flag; `FocusTrackerApp` swaps this shell to `MiniBreakView`
            // and compacts the same on-screen window through the #37
            // controller. `BreakView` only exists while a break runs, so
            // the control can never appear otherwise;
            // `collapseToMiniBreak()` still guards break-active.
            Button {
                model.collapseToMiniBreak()
            } label: {
                Label("Mini", systemImage: "pip.enter")
            }
            .buttonStyle(.bordered)
            .help("Collapse to the always-on-top mini break timer")
            endControl
        }
        .controlSize(.regular)
        .font(DesignTokens.sessionSupportingFont)
    }

    /// One control, two labels (criteria 14/16; #42 hoists them to the
    /// testable constants above): `endEarlyLabel` while the break runs —
    /// ends now and logs the ACTUAL timed duration; `postExpiryLabel`
    /// after expiry — acknowledges the alarm: the break ends and logs at
    /// that acknowledgment (the post-expiry duration is the configured
    /// one, the engine clamps) and the flow routes to the `.sessionStart`
    /// sheet (#34; routing unchanged by the #42 rename). In compact mode
    /// the SAME control and labels render in `MiniBreakView` (issue #43).
    private var endControl: some View {
        Button(action: endBreak) {
            Text(model.isBreakExpired ? Self.postExpiryLabel : Self.endEarlyLabel)
        }
        .buttonStyle(.bordered)
        .help(Self.acknowledgmentHint)
        .accessibilityHint(Self.acknowledgmentHint)
    }
}
