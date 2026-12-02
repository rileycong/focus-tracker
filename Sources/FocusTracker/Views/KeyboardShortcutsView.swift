import SwiftUI
import AppKit

struct KeyboardShortcutsView: View {
    let bindings: AppKeyboardBindings
    @Environment(\.dismiss) private var dismiss
    @FocusState private var listFocused: Bool
    @State private var selected = AppKeyboardCommand.newTask
    @State private var recording: AppKeyboardCommand?
    @State private var message: String?

    private static let navigationCommands: [AppKeyboardCommand] = [.focusWorkspaceSidebar]
    private static let taskCommands: [AppKeyboardCommand] = [
        .newTask, .addSubtask, .edit, .complete, .moveUp, .moveDown, .delete
    ]
    private static let sessionCommands: [AppKeyboardCommand] = [
        .startSession, .startSelectedSession, .logPastSession, .pauseResume, .endSessionOrBreak, .toggleMini
    ]
    private static let commands = taskCommands + sessionCommands + navigationCommands

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            Text("Keyboard Shortcuts").font(DesignTokens.sheetHeaderFont)
            Text(message ?? (recording == nil ? "↑↓ Select · Return to bind" : "Press a shortcut · Esc cancels · Delete clears"))
                .font(DesignTokens.annotationFont)
                .foregroundStyle(message == nil ? Color.secondary : DesignTokens.warning)
                .accessibilityIdentifier("shortcuts.hint")
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
                        commandGroup("Tasks", commands: Self.taskCommands)
                        commandGroup("Session", commands: Self.sessionCommands)
                        commandGroup("Navigation", commands: Self.navigationCommands)
                        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
                            fixedShortcut("Show List", "⌘V+L")
                            fixedShortcut("Show Board", "⌘V+B")
                        }
                        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
                            heading("Vault")
                            HStack {
                                Text("Change vault")
                                Spacer()
                                Text("⇧⌘V").foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, DesignTokens.spacingS)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .accessibilityLabel("Editable shortcuts")
                .onChange(of: selected) { _, command in proxy.scrollTo(command) }
                .task { listFocused = true }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    guard listFocused, recording == nil, press.modifiers.isEmpty else { return .ignored }
                    let offset = press.key == .upArrow ? -1 : 1
                    guard let index = Self.commands.firstIndex(of: selected),
                          Self.commands.indices.contains(index + offset) else { return .handled }
                    selected = Self.commands[index + offset]
                    return .handled
                }
                .background {
                    WindowKeyMonitor(handle: handleKey)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            Text("Tab navigation · System Settings → Keyboard")
                .font(DesignTokens.annotationFont)
                .foregroundStyle(.secondary)
            HStack {
                Button("Restore Defaults") {
                    bindings.resetAll()
                    stopRecording()
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(DesignTokens.spacingL)
        .frame(width: 475, height: 520)
    }

    private func commandGroup(_ title: String, commands: [AppKeyboardCommand]) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
            heading(title)
            ForEach(commands) { command in
                let label = recording == command ? "Recording…" : bindings.binding(for: command)?.label ?? "None"
                Button {
                    startRecording(command)
                } label: {
                    HStack {
                        Text(command.shortTitle)
                        Spacer()
                        Text(label).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DesignTokens.spacingS)
                    .padding(.vertical, DesignTokens.spacingXS)
                    .contentShape(Rectangle())
                    .overlay {
                        if selected == command && listFocused {
                            RoundedRectangle(cornerRadius: DesignTokens.cornerRadius)
                                .strokeBorder(DesignTokens.focusRing, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .buttonStyle(.plain)
                .focusable(false)
                .id(command)
                .accessibilityLabel("Change shortcut for \(command.shortTitle)")
                .accessibilityValue(label)
                .accessibilityAddTraits(selected == command && listFocused ? .isSelected : [])
                .contextMenu {
                    Button("Clear") {
                        stopRecording()
                        message = bindings.assign(nil, to: command)
                    }
                    .disabled(bindings.binding(for: command) == nil)
                    Button("Reset") {
                        stopRecording()
                        message = bindings.reset(command)
                    }
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
    }

    private func fixedShortcut(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(keys).foregroundStyle(.secondary)
        }
        .padding(.horizontal, DesignTokens.spacingS)
    }

    private func startRecording(_ command: AppKeyboardCommand) {
        selected = command
        listFocused = true
        recording = command
        message = nil
    }

    private func stopRecording() {
        recording = nil
        message = nil
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard let recording else {
            guard listFocused, isReturn, modifiers.isEmpty else { return false }
            if !event.isARepeat { startRecording(selected) }
            return true
        }
        if event.isARepeat { return true }
        switch event.keyCode {
        case 48:
            stopRecording()
            return false
        case 53:
            stopRecording()
            return true
        case 51, 117:
            if modifiers.isEmpty {
                message = bindings.assign(nil, to: recording)
                if message == nil { stopRecording() }
                return true
            }
        default:
            break
        }

        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        let binding: AppKeyBinding
        if isReturn {
            binding = AppKeyBinding(key: .return, flags)
        } else if let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1 {
            binding = AppKeyBinding(characters, flags)
        } else {
            return false
        }
        message = bindings.assign(binding, to: recording)
        if message == nil { stopRecording() }
        return true
    }
}

/// Captures a shortcut before the app menu interprets its key equivalent.
struct WindowKeyMonitor: NSViewRepresentable {
    var events: NSEvent.EventTypeMask = .keyDown
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.events = events
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stop()
    }

    final class MonitorView: NSView {
        var events: NSEvent.EventTypeMask = .keyDown
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                guard let self, let window, window.isKeyWindow, event.window === window,
                      handle?(event) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
