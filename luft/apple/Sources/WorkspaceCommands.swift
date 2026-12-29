import SwiftUI

/// The menu bar's commands on macOS and iPadOS, so New, the sections, the account and the
/// thread filter are listed and discoverable instead of living only in toolbars.
struct WorkspaceCommands: Commands {
    @FocusedValue(\.selectTab) private var selectTab
    @FocusedValue(\.compose) private var compose
    @FocusedValue(\.newThread) private var newThread
    @FocusedValue(\.commandPalette) private var commandPalette
    @FocusedValue(\.find) private var find
    @FocusedBinding(\.showArchivedThreads) private var showArchivedThreads
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    #if os(macOS)
        @FocusedValue(\.accountMenu) private var accountMenu
        @Environment(\.openSettings) private var openSettings
        @AppStorage("settings-pane") private var settingsPane = "app"
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // ⌘N starts a thread, or a lounge or message in those lists, as in Mail and Messages.
            // Elsewhere, such as Home, it opens a new thread.
            let action = compose ?? newThread
            Button(action?.title ?? "New Thread") { action?.perform() }
                .keyboardShortcut("n")
                .disabled(action == nil)
            if supportsMultipleWindows {
                Button("New Window") { openWindow(id: WorkspaceCommands.window) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
            }
        }
        #if os(macOS)
            // Settings live in the app menu, not among the workspace's sections. The Settings scene
            // adds Settings… after these commands, so `after: .appSettings` would land above it;
            // anchoring on Services keeps Account Settings… just below Settings….
            CommandGroup(before: .systemServices) {
                Button("Account Settings…") {
                    settingsPane = "accounts"
                    openSettings()
                }
                Divider()
            }
        #endif
        // The open list's search field, as in Mail and Notes.
        CommandGroup(after: .textEditing) {
            Button("Find…") { find?.perform() }
                .keyboardShortcut("f")
                .disabled(find == nil)
        }
        SidebarCommands()
        CommandGroup(before: .sidebar) {
            // ⌘K, as in Slack and the Tuist dashboard.
            Button("Jump To…") { commandPalette?.perform() }
                .keyboardShortcut("k")
                .disabled(commandPalette == nil)
            Divider()
            ForEach(Array(Self.sections.enumerated()), id: \.offset) { index, tab in
                Button(tab.title) { selectTab?.perform(tab) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .disabled(selectTab == nil)
            }
            Divider()
            Toggle("Show Archived Threads", isOn: Binding(
                get: { showArchivedThreads ?? false },
                set: { showArchivedThreads = $0 }
            ))
            .disabled(showArchivedThreads == nil)
            Divider()
        }
        ThreadCommands()
        #if os(macOS)
            // Workspace switching and account actions, also in the sidebar's footer menu.
            CommandMenu("Account") {
                if let accountMenu {
                    ForEach(accountMenu.accounts) { account in
                        Toggle(isOn: Binding(
                            get: { account.selected },
                            set: { if $0 { accountMenu.select(account) } }
                        )) {
                            Text(verbatim: account.name)
                        }
                        .disabled(account.rejected)
                    }
                    Divider()
                }
                Button("Add Account…") { accountMenu?.add() }
                    .disabled(accountMenu == nil)
                Divider()
                Button("Sign Out") { accountMenu?.signOut() }
                    .disabled(accountMenu == nil)
            }
        #endif
    }

    static let window = "workspace"

    #if os(macOS)
        /// Settings open from the app menu (⌘, and Account Settings…).
        private static let sections: [AppNavigation.Tab] = [.home, .threads, .lounges, .dms]
    #else
        private static let sections: [AppNavigation.Tab] = [.home, .threads, .lounges, .dms, .profile]
    #endif
}

extension AppNavigation.Tab {
    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .threads: "Threads"
        case .lounges: "Lounges"
        case .dms: "DMs"
        case .profile:
            #if os(macOS)
                "Account Settings…"
            #else
                "Settings"
            #endif
        }
    }
}

struct SelectTabAction {
    let perform: (AppNavigation.Tab) -> Void
}

/// Starts a thread, a lounge or a direct conversation, depending on the list that is open.
struct ComposeAction {
    let title: LocalizedStringKey
    let perform: () -> Void
}

/// The window's accounts and account actions, for the Account menu.
struct AccountMenuAction {
    let accounts: [AppAccount]
    let select: (AppAccount) -> Void
    let add: () -> Void
    let signOut: () -> Void
}

private struct SelectTabKey: FocusedValueKey {
    typealias Value = SelectTabAction
}

private struct ComposeKey: FocusedValueKey {
    typealias Value = ComposeAction
}

private struct NewThreadKey: FocusedValueKey {
    typealias Value = ComposeAction
}

private struct AccountMenuKey: FocusedValueKey {
    typealias Value = AccountMenuAction
}

private struct ShowArchivedThreadsKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var selectTab: SelectTabAction? {
        get { self[SelectTabKey.self] }
        set { self[SelectTabKey.self] = newValue }
    }

    var compose: ComposeAction? {
        get { self[ComposeKey.self] }
        set { self[ComposeKey.self] = newValue }
    }

    /// New Thread from anywhere in a signed-in window, for ⌘N where the open section has nothing to compose.
    var newThread: ComposeAction? {
        get { self[NewThreadKey.self] }
        set { self[NewThreadKey.self] = newValue }
    }

    var accountMenu: AccountMenuAction? {
        get { self[AccountMenuKey.self] }
        set { self[AccountMenuKey.self] = newValue }
    }

    /// The Threads list's Active/Archived filter, while Threads is open.
    var showArchivedThreads: Binding<Bool>? {
        get { self[ShowArchivedThreadsKey.self] }
        set { self[ShowArchivedThreadsKey.self] = newValue }
    }
}
