import SwiftUI

/// Folder selection is read-only until validation and any required consent.
/// Onboarding applies a valid folder immediately. Change Vault stages the
/// selection so the user can review the path and explicitly confirm it.
struct ChooseVaultView: View {
    enum PresentationContext {
        case onboardingSection
        case switcherSheet
    }

    let model: AppModel
    let context: PresentationContext

    @State private var selectedFolder: FolderSelection?
    @State private var consentRequest: FolderSelection?
    @State private var createMissingFolders = false
    @State private var inlineError: String?
    @State private var cancelNotice = false
    @State private var isWorking = false

    private struct FolderSelection {
        let url: URL
        let validation: VaultStructureValidator.ValidationOutcome

        var needsFolders: Bool {
            switch validation {
            case .missingTasks, .missingLogs, .bothMissing: true
            case .valid, .nameCollision: false
            }
        }
    }

    // MARK: - Body

    var body: some View {
        switch context {
        case .onboardingSection:
            onboardingSection
        case .switcherSheet:
            switcherSheet
        }
    }

    // MARK: - Onboarding embedding (#26's section, verbatim)

    private var onboardingSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            Text("Use an existing vault")
                .font(DesignTokens.sectionFont)
            Text(
                "Choose a folder that contains Tasks/ and Logs/ — or one "
                    + "where they can be scaffolded with your consent.")
                .font(DesignTokens.annotationFont)
                .foregroundStyle(.secondary)
            chooseButton
            consentIfRequested
            inlineMessages
        }
    }

    // MARK: - Switcher sheet chrome (issue #45)

    private var switcherSheet: some View {
        VaultSettingsPanel(title: "Change Vault", subtitle: currentVaultLine) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Folder")
                    Button(selectedFolder == nil ? "Choose a folder…" : "Choose another folder…") {
                        pickExistingVault()
                    }
                }
                if let selectedFolder {
                    Text(displayPath(selectedFolder.url))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if selectedFolder.needsFolders {
                        Text("This folder is missing " + Self.missingFoldersDescription(selectedFolder.validation) + ".")
                            .foregroundStyle(.secondary)
                        Toggle("Create the missing folders", isOn: $createMissingFolders)
                    }
                }
                if let inlineError {
                    Text(inlineError)
                        .foregroundStyle(DesignTokens.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(isWorking)
        } footer: {
            Button("Cancel", role: .cancel) {
                model.clearVaultSwitchRequest()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isWorking)
            Button("Switch Vault") {
                guard let selectedFolder, canSwitchVault else { return }
                applySelection(selectedFolder, allowScaffolding: createMissingFolders)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canSwitchVault)
        }
        .interactiveDismissDisabled(isWorking)
    }

    private var canSwitchVault: Bool {
        guard let selectedFolder, !isWorking, selectedFolder.validation != .nameCollision else { return false }
        return !selectedFolder.needsFolders || createMissingFolders
    }

    private var currentVaultLine: String {
        model.vaultURL.map { "Current: " + displayPath($0) } ?? "No vault configured"
    }

    private func displayPath(_ url: URL) -> String {
        (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Shared flow UI

    private var chooseButton: some View {
        Button("Choose Existing Vault…") {
            pickExistingVault()
        }
        .buttonStyle(.bordered)
        .disabled(isWorking)
    }

    @ViewBuilder
    private var consentIfRequested: some View {
        if let request = consentRequest {
            consentView(request)
        }
    }

    /// The explicit consent UI for a structure-mismatch pre-check (pinned:
    /// consent is required before ANY modification; nothing was touched by
    /// the pre-check itself).
    private func consentView(_ request: FolderSelection) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
            Text(
                "“\(request.url.lastPathComponent)” is missing "
                    + Self.missingFoldersDescription(request.validation) + ".")
                .font(DesignTokens.bodyFont)
            Text(
                "Scaffold the missing folders in place? Existing content is "
                    + "never touched.")
                .font(DesignTokens.annotationFont)
                .foregroundStyle(.secondary)
            HStack(spacing: DesignTokens.spacingS) {
                Button("Scaffold missing folders") {
                    applySelection(request, allowScaffolding: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
                Button("Cancel", role: .cancel) {
                    consentRequest = nil
                    cancelNotice = true
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
        }
        .padding(DesignTokens.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.bannerBackground)
        .cornerRadius(DesignTokens.cornerRadius)
    }

    /// The inline error + typed-cancel surfaces (the #19 precedent).
    private var inlineMessages: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            if let inlineError {
                Text(inlineError)
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(DesignTokens.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if cancelNotice {
                Text("Cancelled — nothing was changed.")
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions (the #26 flow, lifted)

    private func pickExistingVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if context == .switcherSheet {
            panel.directoryURL = selectedFolder?.url ?? model.vaultURL
            panel.prompt = "Choose folder"
        } else {
            panel.message = "Choose the vault folder that contains Tasks/ and Logs/."
            panel.prompt = "Choose vault"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inlineError = nil
        cancelNotice = false
        consentRequest = nil
        createMissingFolders = false

        let folder = FolderSelection(url: url, validation: VaultStructureValidator.validate(at: url))
        if context == .switcherSheet {
            selectedFolder = folder
            if folder.validation == .nameCollision { showCollision(at: url) }
            return
        }
        switch folder.validation {
        case .valid:
            applySelection(folder, allowScaffolding: false)
        case .missingTasks, .missingLogs, .bothMissing:
            consentRequest = folder
        case .nameCollision:
            showCollision(at: url)
        }
    }

    private func applySelection(_ folder: FolderSelection, allowScaffolding: Bool) {
        consentRequest = nil
        inlineError = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let outcome = try await model.selectExistingVault(
                    at: folder.url, scaffoldMissingWithConsent: allowScaffolding)
                switch outcome {
                case .scaffolded, .selected:
                    if context == .switcherSheet { model.clearVaultSwitchRequest() }
                case .cancelled(let url):
                    let updated = FolderSelection(url: url, validation: VaultStructureValidator.validate(at: url))
                    if context == .switcherSheet {
                        selectedFolder = updated
                        createMissingFolders = false
                    } else if updated.needsFolders {
                        consentRequest = updated
                    }
                case .nameCollision(let url):
                    if context == .switcherSheet {
                        selectedFolder = FolderSelection(url: url, validation: .nameCollision)
                    }
                    showCollision(at: url)
                case .refusedWhileManualSessionUnresolved:
                    inlineError = "Finish or close Log Past Session before changing the vault."
                case .refusedWhileSessionActive:
                    inlineError = Self.refusalMessage(for: model)
                }
            } catch {
                inlineError = error.localizedDescription
            }
        }
    }

    private func showCollision(at url: URL) {
        inlineError =
            "“\(url.lastPathComponent)” has a file where its Tasks/ or "
            + "Logs/ folder should be. Nothing was changed."
    }

    /// The per-condition refusal wording (issue #45): wider than #26's
    /// session-only onboarding string — names the remedy for whichever
    /// condition of the pinned chain currently holds, in the chain's
    /// check order. The pure model derivation, asserted by the model
    /// tests without AppKit.
    private static func refusalMessage(for model: AppModel) -> String {
        AppModel.vaultSwitchRefusalMessage(
            isSessionActive: model.isSessionActive, appPhase: model.appPhase)
    }

    private static func missingFoldersDescription(
        _ outcome: VaultStructureValidator.ValidationOutcome
    ) -> String {
        switch outcome {
        case .missingTasks: "its Tasks/ folder"
        case .missingLogs: "its Logs/ folder"
        case .bothMissing: "its Tasks/ and Logs/ folders"
        case .valid, .nameCollision:
            // Unreachable from the consent UI (only mismatch pre-checks
            // open it); fail toward the honest empty description.
            "anything"
        }
    }
}


/// The vault sheets use the same header, dividers, and action row as the
/// approved workspace panels.
struct VaultSettingsPanel<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(WorkspaceTypography.font(21, emphasized: true))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Divider()
            content
            Divider()
            HStack {
                Spacer()
                footer
            }
        }
        .font(WorkspaceTypography.font(14))
        .controlSize(.regular)
        .padding(24)
        .frame(width: 468)
        .background(DesignTokens.background)
    }
}
