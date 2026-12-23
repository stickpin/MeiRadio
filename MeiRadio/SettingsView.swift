import SwiftUI

/// MeiRadio > Settings… (⌘,).
struct SettingsView: View {
    @AppStorage("keepWindowOnTop") private var keepOnTop = false
    @AppStorage(Updater.automaticKey) private var checkForUpdates = true

    var body: some View {
        Form {
            Toggle("Check for Updates Automatically", isOn: $checkForUpdates)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        // The player floats with "Keep Window on Top": so does this window, or it would open behind it.
        .background(WindowLevelSetter(floating: keepOnTop))
        .background(ViewAnchor(role: .settingsWindow))
    }
}
