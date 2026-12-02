import SwiftUI

struct AppUpdateCommands: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        Menu("Software Updates") {
            Button("Check for Updates…", action: updates.check)
                .disabled(!updates.canCheck)
            Divider()
            Toggle("Automatically Check for Updates", isOn: Binding(
                get: { updates.checksAutomatically }, set: updates.setAutomaticChecks))
            Toggle("Automatically Install Updates", isOn: Binding(
                get: { updates.installsAutomatically }, set: updates.setAutomaticInstalls))
                .disabled(!updates.checksAutomatically)
        }
    }
}
