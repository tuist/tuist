#if os(macOS)
    import SwiftUI

    /// The app menu's Check for Updates… and the Help menu's links, where Mac apps keep them.
    struct AppMenuCommands: Commands {
        let updater: PreviewUpdater

        var body: some Commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CommandGroup(replacing: .help) {
                Link("Get Help", destination: URL(string: "mailto:contact@tuist.dev")!)
                Divider()
                Link("Terms of Service", destination: URL(string: "https://tuist.dev/terms")!)
                Link("Privacy Policy", destination: URL(string: "https://tuist.dev/privacy")!)
            }
        }
    }

    /// Checks now and shows the result in Settings ▸ General, which keeps the Update button.
    private struct CheckForUpdatesButton: View {
        let updater: PreviewUpdater
        @Environment(\.openSettings) private var openSettings

        var body: some View {
            Button("Check for Updates…") {
                UserDefaults.standard.set("general", forKey: "settings-pane")
                openSettings()
                Task { await updater.check(userInitiated: true) }
            }
            .disabled(!updater.available || updater.checking)
        }
    }
#endif
