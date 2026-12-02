import SwiftUI
import Foundation

struct ManualSessionSheet: View {
    let model: AppModel
    let request: ManualSessionRequest
    @State private var form = ManualSessionFormState()
    @State private var editingEndpoint: ManualSessionFormState.Field?

    private var locked: Bool { model.manualSessionBusy || model.manualSessionLogSaved }
    private var currentValidation: ManualSessionFormState.ValidationError? {
        do {
            _ = try form.makeLog(sessionID: request.sessionID, taskID: request.targetID, now: .now,
                timeZone: request.timeZone)
            return nil
        } catch { return error }
    }
    private var ambiguityError: ManualSessionFormState.ValidationError? {
        if case .ambiguousLogTime = currentValidation { return currentValidation }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            Text("Log Past Session").font(DesignTokens.sheetHeaderFont)
            Text(request.path).accessibilityIdentifier("manual.context")
            Group {
                ManualSessionEndpoint(label: "Start", field: .start, date: $form.start,
                    editingEndpoint: $editingEndpoint, timeZone: request.timeZone)
                ManualSessionEndpoint(label: "Finish", field: .finish, date: $form.finish,
                    editingEndpoint: $editingEndpoint, timeZone: request.timeZone)
                Text(durationCaption).font(DesignTokens.annotationFont)
                    .accessibilityIdentifier("manual.duration")
                Text("Overlapping entries are counted separately.").font(DesignTokens.annotationFont)
                HStack {
                    Text("Completed task?")
                    choice("Yes", selected: form.completed == true) { form.completed = true }
                    choice("No", selected: form.completed == false) { form.completed = false }
                }
                rating("Focus", selection: $form.focus)
                rating("Energy", selection: $form.energy)
                TextField("Notes (optional)", text: $form.notes, axis: .vertical)
                    .lineLimit(2...3).accessibilityIdentifier("manual.notes")
            }.disabled(locked)
            if let error = ambiguityError {
                Text(ManualSessionFormState.errorMessage(error)).foregroundStyle(DesignTokens.overdue)
                    .accessibilityIdentifier("manual.ambiguity.error")
            }
            if let outcome = model.manualSessionOutcome {
                Text(message(outcome)).foregroundStyle(DesignTokens.overdue)
                    .accessibilityIdentifier("manual.error")
            }
            HStack {
                if model.manualSessionLogSaved {
                    Button("Reload task") { Task { _ = await model.reloadManualSessionTarget(request.id) } }
                        .accessibilityIdentifier("manual.reload").disabled(model.manualSessionBusy)
                    Spacer()
                    Button("Close (keep saved session)") { _ = model.closeManualSession(request.id) }
                        .accessibilityIdentifier("manual.close").disabled(model.manualSessionBusy)
                    Button("Retry completion") { submit() }
                        .accessibilityIdentifier("manual.retryCompletion").disabled(model.manualSessionBusy || !model.manualCompletionTargetAvailable)
                } else {
                    Spacer()
                    Button(editingEndpoint == nil ? "Cancel" : "Cancel Edit", role: .cancel) {
                        if editingEndpoint != nil { editingEndpoint = nil }
                        else { _ = model.cancelManualSession(request.id) }
                    }
                    .keyboardShortcut(.cancelAction).disabled(model.manualSessionBusy)
                    .accessibilityIdentifier("manual.cancel")
                    Button(appendFailed ? "Retry" : "Save Session") { submit() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.manualSessionBusy || editingEndpoint != nil || ambiguityError != nil)
                        .accessibilityIdentifier("manual.save")
                }
            }
        }
        .padding(DesignTokens.spacingL).frame(width: 560)
        .interactiveDismissDisabled(true)
        .onChange(of: form) { _, _ in model.clearManualSessionInputError() }
    }

    private var appendFailed: Bool {
        if case .logAppendFailed = model.manualSessionOutcome { return true }
        return false
    }

    private var durationCaption: String {
        guard let start = form.start, let finish = form.finish,
              start.timeIntervalSince1970.isFinite, finish.timeIntervalSince1970.isFinite,
              finish > start, finish.timeIntervalSince(start) < 315_537_897_600 else {
            return "Choose Start and Finish to calculate focus time."
        }
        return "\(Int((finish.timeIntervalSince(start) / 60).rounded(.toNearestOrAwayFromZero))) min focused (rounded to nearest minute); no pauses."
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action).tint(selected ? .accentColor : .secondary)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("manual.answer.\(title)")
    }

    private func rating(_ title: String, selection: Binding<Int?>) -> some View {
        HStack {
            Text("\(title) (required)")
            ForEach(1...5, id: \.self) { value in
                Button("\(value)") { selection.wrappedValue = value }
                    .tint(selection.wrappedValue == value ? .accentColor : .secondary)
                    .accessibilityLabel("\(title) \(value)")
                    .accessibilityIdentifier("manual.\(title.lowercased()).\(value)")
            }
        }
    }

    private func submit() {
        Task { _ = await model.submitManualSession(request.id, form: form) }
    }

    private func message(_ outcome: ManualSessionOutcome) -> String {
        switch outcome {
        case .completionFailedAfterLog(_, let error):
            return "Session saved; task completion was not saved. \(error)"
        case .logAppendFailed(let error): return "Session not saved. \(error)"
        case .validationFailed(let error): return "Session not saved. \(ManualSessionFormState.errorMessage(error))"
        case .refused(let error): return "\(model.manualSessionLogSaved ? "Session saved; task completion was not saved." : "Session not saved.") \(error)"
        case .targetFailed(let error): return "Session not saved. \(error)"
        case .reloaded(let title, let status): return "Reloaded task: \(title) — \(status.rawValue). Explicitly retry completion to continue."
        default: return String(describing: outcome)
        }
    }
}

private struct ManualSessionEndpoint: View {
    let label: String
    let field: ManualSessionFormState.Field
    @Binding var date: Date?
    @Binding var editingEndpoint: ManualSessionFormState.Field?
    let timeZone: TimeZone

    private var isEditing: Bool { editingEndpoint == field }

    private var summary: String {
        guard let date else { return "Choose date and time" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        var locale = Locale.Components(locale: format.locale)
        locale.hourCycle = .oneToTwelve
        format.locale = Locale(components: locale)
        format.calendar = calendar
        format.timeZone = timeZone
        return "\(date.formatted(format)) · \(CompletionDisplay.zone(timeZone, at: date))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
            LabeledContent(label) {
                Button {
                    editingEndpoint = isEditing ? nil : field
                } label: {
                    HStack {
                        Image(systemName: "calendar")
                        Text(summary)
                        Image(systemName: isEditing ? "chevron.up" : "chevron.down")
                            .font(DesignTokens.annotationFont)
                    }
                }
                .accessibilityLabel("\(label): \(summary)")
                .accessibilityIdentifier("manual.\(field.rawValue).dateAndTime")
            }
            if isEditing {
                ManualSessionEndpointPicker(label: label, field: field, date: date, timeZone: timeZone) {
                    date = $0
                    editingEndpoint = nil
                }
            }
        }
    }
}

private struct ManualSessionEndpointPicker: View {
    let label: String
    let field: ManualSessionFormState.Field
    let timeZone: TimeZone
    let onSelect: (Date) -> Void
    @State private var day: Date
    @State private var hour: Int
    @State private var minute: Int
    @State private var isAfternoon: Bool
    @State private var invalidTime = false

    // The calendar edits a civil date independently of the clock menus. UTC
    // here is only a component carrier, so the picker cannot normalize a gap
    // in the session's time zone before strict resolution.
    private static var civilCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    init(label: String, field: ManualSessionFormState.Field, date: Date?, timeZone: TimeZone,
         onSelect: @escaping (Date) -> Void) {
        self.label = label
        self.field = field
        self.timeZone = timeZone
        self.onSelect = onSelect
        var calendar = Self.civilCalendar
        calendar.timeZone = timeZone
        let local = calendar.dateComponents([.year, .month, .day, .hour, .minute],
                                            from: date ?? .now)
        let day = DateComponents(year: local.year, month: local.month, day: local.day)
        _day = State(initialValue: Self.civilCalendar.date(from: day) ?? .now)
        let clockHour = local.hour ?? 0
        _hour = State(initialValue: (clockHour + 11) % 12 + 1)
        _minute = State(initialValue: local.minute ?? 0)
        _isAfternoon = State(initialValue: clockHour >= 12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            DatePicker("\(label) date", selection: $day, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.graphical)
                .environment(\.calendar, Self.civilCalendar)
                .environment(\.timeZone, .gmt)
                .accessibilityIdentifier("manual.picker.date")
            HStack(spacing: DesignTokens.spacingS) {
                timeMenu("Hour", selection: $hour) {
                    ForEach(1...12, id: \.self) { Text("\($0)").tag($0) }
                }
                timeMenu("Minute", selection: $minute) {
                    ForEach(0..<60, id: \.self) { value in
                        Text(value.formatted(.number.precision(.integerLength(2)))).tag(value)
                    }
                }
                timeMenu("AM or PM", selection: $isAfternoon) {
                    Text("AM").tag(false)
                    Text("PM").tag(true)
                }
            }
            if invalidTime {
                Text("This time doesn’t exist on the selected date in \(timeZone.identifier). Choose another time.")
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(DesignTokens.overdue)
                    .accessibilityIdentifier("manual.picker.invalidTime")
            }
            Button("Set \(label)", action: selectTime)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("manual.picker.set")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(DesignTokens.spacingL)
        .frame(width: 260)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius))
        .onChange(of: day) { invalidTime = false }
        .onChange(of: hour) { invalidTime = false }
        .onChange(of: minute) { invalidTime = false }
        .onChange(of: isAfternoon) { invalidTime = false }
    }

    private func timeMenu<Value: Hashable, Content: View>(
        _ title: String, selection: Binding<Value>, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text(title).font(DesignTokens.annotationFont).accessibilityHidden(true)
            Picker(title, selection: selection, content: content)
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityIdentifier("manual.picker.\(title)")
        }
    }

    private func selectTime() {
        var local = Self.civilCalendar.dateComponents([.era, .year, .month, .day], from: day)
        guard local.era == 1 else { invalidTime = true; return }
        local.era = nil
        local.hour = hour % 12 + (isAfternoon ? 12 : 0)
        local.minute = minute
        local.second = 0
        do {
            onSelect(try ManualSessionFormState.resolve(local, field: field, timeZone: timeZone))
        } catch {
            invalidTime = true
        }
    }
}
