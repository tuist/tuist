import SwiftUI

/// One app for iOS and macOS. Only the Info.plist differs between the bundles.
@main
struct LuftApp: App {
    // Delivers the APNs token and the notification tap that launched the app.
    #if os(iOS)
        @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #else
        @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif

    /// Account and update state shared by workspace windows and the Mac's Settings window.
    @State private var client = AppClient.shared
    @State private var updater = PreviewUpdater(client: AppClient.shared)

    var body: some Scene {
        WindowGroup(id: WorkspaceCommands.window) {
            #if targetEnvironment(simulator)
                if ModuleBuilderPreview.requested {
                    ModuleBuilderPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftHomePreview") {
                    NavigationStack { HomeView(client: client, preview: homePreviewState) }
                } else if ProcessInfo.processInfo.arguments.contains("-LuftComposerPreview") {
                    ComposerPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftShipPreview") {
                    ShipScreenPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftWorkspaceRecoveryPreview") {
                    WorkspaceRecoveryPreview()
                } else if WorkspacePreview.requested {
                    WorkspacePreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftToolPreview") {
                    ToolPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftCardPreview") ||
                    ProcessInfo.processInfo.arguments.contains("-LuftDecisionPreview")
                {
                    CardPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftSandboxPreview") {
                    SandboxReadyPreview()
                } else {
                    AppWorkspace(client: client, updater: updater)
                }
            #elseif os(macOS)
                if ProcessInfo.processInfo.arguments.contains("-LuftHomePreview") {
                    NavigationStack { HomeView(client: client, preview: homePreviewState) }
                } else if ProcessInfo.processInfo.arguments.contains("-LuftShipPreview") {
                    ShipScreenPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftWorkspaceRecoveryPreview") {
                    WorkspaceRecoveryPreview()
                } else if ProcessInfo.processInfo.arguments.contains("-LuftCardPreview") ||
                    ProcessInfo.processInfo.arguments.contains("-LuftDecisionPreview")
                {
                    CardPreview()
                } else {
                    AppWorkspace(client: client, updater: updater)
                }
            #else
                AppWorkspace(client: client, updater: updater)
            #endif
        }
        .commands { WorkspaceCommands() }
        #if os(macOS)
            .defaultSize(width: 960, height: 640)
        #endif
        #if os(macOS)
            // Luft ▸ Settings… (⌘,): app, account and organization preferences.
            Settings { SettingsView(client: client, updater: updater) }
                .defaultSize(width: 800, height: 600)
                .windowResizability(.contentMinSize)
        #endif
    }

    private var homePreviewState: String {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-LuftHomeState"), args.indices.contains(index + 1) else { return "ready" }
        return args[index + 1]
    }
}
