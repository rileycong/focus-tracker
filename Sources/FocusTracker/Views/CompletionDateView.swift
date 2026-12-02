import SwiftUI
import Foundation

enum CompletionDisplay {
    static let unknown = "Completion time not recorded"

    static func row(_ date: Date?) -> String {
        date.map { "Completed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? unknown
    }

    static func zone(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        return String(format: "%@ · UTC%@%02d:%02d", zone.identifier,
                      seconds < 0 ? "−" : "+", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
    }

    static func full(_ date: Date?) -> String {
        guard let date else { return unknown }
        return "Completed \(date.formatted(date: .complete, time: .complete)) · \(zone(.current, at: date))"
    }
}

/// Native date AND time. The zone is captured once per editor lifetime. The
/// optional binding is intentional: displaying an unknown date never records it.
struct CompletionDateField: View {
    @Binding var date: Date?
    @Binding var validationError: String?
    @State private var timeZone = TimeZone.current
    @State private var presentationNow = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            if let date {
                DatePicker("Completed at", selection: Binding(get: { date }, set: { proposed in
                    do {
                        self.date = try CompletionDateSelection.applyingNativeEdit(
                            proposed, replacing: self.date, timeZone: timeZone)
                        validationError = nil
                    } catch { validationError = "Completed at: \(error)" }
                }),
                           displayedComponents: [.date, .hourAndMinute])
                    .environment(\.timeZone, timeZone)
                    .datePickerStyle(.field)
                    .accessibilityIdentifier("completion.dateAndTime")
                    .accessibilityLabel("Completed at date and time")
                Text(CompletionDisplay.zone(timeZone, at: date))
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("completion.timeZone")
            } else {
                Text(CompletionDisplay.unknown)
                    .font(DesignTokens.annotationFont)
                Button("Record completion time") { date = presentationNow; validationError = nil }
                    .accessibilityIdentifier("completion.recordUnknown")
            }
            if let validationError {
                Text(validationError)
                    .foregroundStyle(DesignTokens.overdue)
                    .accessibilityIdentifier("completion.field.error")
            }
        }
    }
}

struct CompletionRowMetadata: View {
    let date: Date?
    var body: some View {
        Text(CompletionDisplay.row(date))
            .font(DesignTokens.tasksMetadataFont)
            .foregroundStyle(.secondary)
            .accessibilityLabel(CompletionDisplay.full(date))
            .help(CompletionDisplay.full(date))
    }
}

struct CompletionRequest: Identifiable {
    let id = UUID()
    let targetID: UUID
    let title: String
    let correcting: Bool
    let storedDate: Date?
    let context: UUID
    var expectedRow: OutlineRowID? = nil
    let presentedAt = Date()
}

struct CompletionDateSheet: View {
    let request: CompletionRequest
    let onSave: (Date) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var inputError: String?

    init(request: CompletionRequest, onSave: @escaping (Date) async throws -> Void) {
        self.request = request
        self.onSave = onSave
        _date = State(initialValue: request.storedDate ?? request.presentedAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            Text(request.correcting ? "Edit Completion Date" : "Complete Task")
                .font(DesignTokens.sheetHeaderFont)
            Text(request.title).accessibilityIdentifier("completion.title")
            if request.correcting && request.storedDate == nil {
                Text(CompletionDisplay.unknown).font(DesignTokens.annotationFont)
            }
            CompletionDateField(date: $date, validationError: $inputError).disabled(saving)
            if let errorMessage {
                Text("Completed at: \(errorMessage)")
                    .foregroundStyle(DesignTokens.overdue)
                    .accessibilityIdentifier("completion.error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(saving)
                    .accessibilityIdentifier("completion.cancel")
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction).disabled(saving || inputError != nil)
                    .accessibilityIdentifier("completion.save")
            }
        }
        .padding(DesignTokens.spacingL)
        .frame(width: 470)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving, inputError == nil, let date else { return }
        saving = true
        errorMessage = nil
        Task {
            do { try await onSave(date); dismiss() }
            catch { errorMessage = String(describing: error) }
            saving = false
        }
    }
}
