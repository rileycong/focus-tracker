import SwiftUI

/// Vault-menu sync settings. Apply confirms the draft, and Back discards it.
struct SyncVaultSettingsView: View {
    let model: AppModel

    @State private var draftEnabled: Bool
    @State private var draftRemote: String
    @State private var isApplying = false

    // MARK: - Pinned copy (the 2026-09-20 amendment, Delta 3 — EXACT)

    static let instructionBackup =
        "This quietly saves every change in your vault to your private "
            + "GitHub backup, about a minute after you make it."
    static let instructionLink =
        "To get the link: open your repo on GitHub → click the green Code "
            + "button → copy the HTTPS link → paste it here."
    static let instructionSwitchOff =
        "You can switch sync off at any time — the app keeps working "
            + "exactly as it does today."

    init(model: AppModel) {
        self.model = model
        _draftEnabled = State(initialValue: model.isSyncEnabled)
        _draftRemote = State(initialValue: model.syncRemoteEntry)
    }

    var body: some View {
        VaultSettingsPanel(title: "Sync Vault") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Sync vault via Git", isOn: $draftEnabled)
                TextField(
                    "Remote URL", text: $draftRemote,
                    prompt: Text(AppModel.syncRemotePlaceholder)
                )
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Remote URL")
                .onSubmit(apply)
                if draftEnabled && draftRemote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Enter a GitHub link to enable sync.")
                        .foregroundStyle(.secondary)
                } else if draftRemote != model.syncRemoteEntry,
                          AppModel.isUnrecognizedSyncRemoteDraft(draftRemote) {
                    Text(Self.unrecognizedRemoteMessage)
                        .foregroundStyle(DesignTokens.warning)
                }
                Text(AppModel.syncHealthLine(for: model.syncHealth))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: 5) {
                    Text(Self.instructionBackup)
                    Text(Self.instructionLink)
                    Text(Self.instructionSwitchOff)
                }
                .font(WorkspaceTypography.font(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(isApplying)
        } footer: {
            HStack(spacing: 8) {
                Button(role: .cancel) {
                    model.clearSyncSheetRequest()
                } label: {
                    Text("Back").frame(minWidth: 56)
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isApplying)
                Button(action: apply) {
                    Text("Apply").frame(minWidth: 56)
                }
                .keyboardShortcut(.defaultAction)
                .tint(DesignTokens.focusRing)
                .disabled(!canApply)
            }
            .buttonStyle(.bordered)
        }
        .interactiveDismissDisabled(isApplying)
        .task {
            // The pinned settings-UI "sheet-appear" context: the STATIC
            // health refresh + the ONE reachability probe — nothing more.
            await model.syncSettingsSheetAppeared()
        }
    }

    /// Delta 2's pinned garbage message (the amendment's exact string).
    static let unrecognizedRemoteMessage = AppModel.unrecognizedSyncRemoteMessage

    private var canApply: Bool {
        !isApplying && model.canApplySyncSettings(enabled: draftEnabled, remoteDraft: draftRemote)
    }

    private func apply() {
        guard canApply else { return }
        isApplying = true
        Task {
            if await model.applySyncSettings(enabled: draftEnabled, remoteDraft: draftRemote) {
                model.clearSyncSheetRequest()
            }
            isApplying = false
        }
    }
}
