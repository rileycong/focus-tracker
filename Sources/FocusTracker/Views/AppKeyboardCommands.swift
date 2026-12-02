import SwiftUI

enum AppKeyboardCommand: String, CaseIterable, Identifiable {
    case newTask, addSubtask, edit, startSession, startSelectedSession, logPastSession
    case focusWorkspaceSidebar
    case complete, moveUp, moveDown, pauseResume, endSessionOrBreak, toggleMini, delete

    var id: Self { self }

    var title: String {
        switch self {
        case .newTask: "New Task…"
        case .focusWorkspaceSidebar: "Focus Sidebar"
        case .addSubtask: "Add Subtask…"
        case .edit: "Edit Selected Item…"
        case .startSession: "Start Session…"
        case .startSelectedSession: "Start Session for Selection…"
        case .logPastSession: "Log Past Session…"
        case .complete: "Complete Selected Item…"
        case .moveUp: "Move Selected Item Up"
        case .moveDown: "Move Selected Item Down"
        case .pauseResume: "Pause or Resume Session"
        case .endSessionOrBreak: "End Session or Break"
        case .toggleMini: "Toggle Mini Timer"
        case .delete: "Delete Selected Item…"
        }
    }

    var shortTitle: String {
        switch self {
        case .newTask: "New task"
        case .focusWorkspaceSidebar: "Focus sidebar"
        case .addSubtask: "Add subtask"
        case .edit: "Edit task"
        case .complete: "Complete task"
        case .moveUp: "Move up"
        case .moveDown: "Move down"
        case .delete: "Delete task"
        case .startSession: "Start session"
        case .startSelectedSession: "Start for selection"
        case .logPastSession: "Log past session"
        case .pauseResume: "Pause / resume"
        case .endSessionOrBreak: "End session / break"
        case .toggleMini: "Toggle mini timer"
        }
    }

    var defaultBinding: AppKeyBinding? {
        switch self {
        case .newTask: AppKeyBinding("n")
        case .focusWorkspaceSidebar: AppKeyBinding("e", [.command, .shift])
        case .addSubtask: AppKeyBinding("n", [.command, .shift])
        case .edit: AppKeyBinding("e")
        case .startSession: AppKeyBinding(key: .return)
        case .startSelectedSession: AppKeyBinding(key: .return, [.command, .shift])
        case .logPastSession: AppKeyBinding("l", [.command, .shift])
        case .complete: AppKeyBinding("d", [.command, .shift])
        case .moveUp: AppKeyBinding(key: .upArrow, [.command, .shift])
        case .moveDown: AppKeyBinding(key: .downArrow, [.command, .shift])
        case .pauseResume: AppKeyBinding("p", [.command, .option])
        case .endSessionOrBreak: AppKeyBinding("e", [.command, .option])
        case .toggleMini: AppKeyBinding("m", [.command, .shift])
        case .delete: nil
        }
    }
}

struct AppKeyBinding: Codable, Equatable {
    let key: String
    let modifierBits: Int

    init(_ key: String, _ modifiers: EventModifiers = .command) {
        self.key = key
        modifierBits = modifiers.rawValue
    }

    init(key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
        self.init(String(key.character).lowercased(), modifiers)
    }

    var shortcut: KeyboardShortcut? {
        guard key.count == 1, let character = key.first else { return nil }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }

    private var modifiers: EventModifiers { EventModifiers(rawValue: modifierBits) }

    var label: String {
        let symbols: [(EventModifiers, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
        ]
        let prefix = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined()
        let names: [KeyEquivalent: String] = [
            .return: "↩", .upArrow: "↑", .downArrow: "↓", .leftArrow: "←",
            .rightArrow: "→", .delete: "⌫", .deleteForward: "⌦", .space: "Space",
            .home: "↖", .end: "↘", .pageUp: "⇞", .pageDown: "⇟"
        ]
        return prefix + (shortcut.flatMap { names[$0.key] } ?? key.uppercased())
    }

    var isAssignable: Bool {
        guard shortcut != nil, modifiers.contains(.command), key != "\t", key != "\u{1B}" else {
            return false
        }
        // Leave standard app, editing, window, and existing Vault key equivalents in place.
        let reserved: [AppKeyBinding] = [
            .init(","), .init("a"), .init("c"), .init("f"), .init("g"), .init("h"),
            .init("m"), .init("o"), .init("p"), .init("q"), .init("s"), .init("v"),
            .init("w"), .init("x"), .init("z"), .init(" "), .init(key: .leftArrow),
            .init(" ", [.command, .option]), .init(" ", [.command, .control]),
            .init("h", [.command, .option]), .init("m", [.command, .option]),
            .init("c", [.command, .option]), .init("v", [.command, .option]),
            .init("q", [.command, .shift]), .init("s", [.command, .shift]),
            .init("v", [.command, .shift]), .init("w", [.command, .shift]),
            .init("z", [.command, .shift]), .init("f", [.command, .control])
        ]
        return !reserved.contains(self)
    }
}

@MainActor
@Observable
final class AppKeyboardBindings {
    private struct CustomBinding: Codable {
        let binding: AppKeyBinding?
    }

    private let defaults: UserDefaults
    private let storageKey = "keyboard.commandBindings"
    private var overrides: [String: CustomBinding]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let stored = try? JSONDecoder().decode([String: CustomBinding].self, from: data) {
            overrides = stored
        } else {
            overrides = [:]
        }
    }

    func binding(for command: AppKeyboardCommand) -> AppKeyBinding? {
        if let custom = overrides[command.rawValue] { return custom.binding }
        if command == .focusWorkspaceSidebar,
           let binding = command.defaultBinding,
           overrides.values.contains(where: { $0.binding == binding }) {
            return nil
        }
        return command.defaultBinding
    }

    func conflict(for binding: AppKeyBinding, excluding command: AppKeyboardCommand) -> AppKeyboardCommand? {
        AppKeyboardCommand.allCases.first { $0 != command && self.binding(for: $0) == binding }
    }

    func assign(_ binding: AppKeyBinding?, to command: AppKeyboardCommand) -> String? {
        if let binding {
            guard binding.isAssignable else { return "Choose an available combination that includes Command." }
            if let other = conflict(for: binding, excluding: command) {
                return "\(binding.label) is already assigned to \(other.title)"
            }
        }
        overrides[command.rawValue] = CustomBinding(binding: binding)
        save()
        return nil
    }

    func reset(_ command: AppKeyboardCommand) -> String? {
        if let binding = command.defaultBinding,
           let other = conflict(for: binding, excluding: command) {
            return "\(binding.label) is already assigned to \(other.title)"
        }
        overrides.removeValue(forKey: command.rawValue)
        save()
        return nil
    }

    func resetAll() {
        overrides.removeAll()
        save()
    }

    private func save() {
        if overrides.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

extension FocusedValues {
    @Entry var appKeyboardActions: [AppKeyboardCommand: () -> Void]?
}

struct FocusTrackerKeyboardMenu: Commands {
    let bindings: AppKeyboardBindings
    let blocked: Bool
    @FocusedValue(\.appKeyboardActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            command(.newTask)
        }
        CommandMenu("Tasks") {
            command(.addSubtask)
            command(.edit)
            command(.complete)
            Divider()
            command(.moveUp)
            command(.moveDown)
            command(.delete)
        }
        CommandMenu("Session") {
            command(.startSession)
            command(.startSelectedSession)
            command(.logPastSession)
            Divider()
            command(.pauseResume)
            command(.endSessionOrBreak)
            command(.toggleMini)
        }
    }

    private func command(_ command: AppKeyboardCommand) -> some View {
        let action = blocked ? nil : actions?[command]
        return Button(command.title) { action?() }
            .keyboardShortcut(bindings.binding(for: command)?.shortcut)
            .disabled(action == nil)
    }
}
