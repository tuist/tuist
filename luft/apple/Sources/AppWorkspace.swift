import SwiftUI

struct AppWorkspace: View {
    @State private var client: AppClient
    @Bindable var updater: PreviewUpdater
    @State private var addingProfile = false
    @State private var showingProfile = false
    /// The selected tab, shown as soon as the person picks it. The core's
    /// `navigation.tab` stays the source of truth; waiting for its answer
    /// would make the tab view render the old tab for a frame.
    @State private var tab = AppNavigation.Tab.home
    @ObservedObject private var shortcuts = ShortcutInbox.shared
    /// Whether workspace search shows: the ⌘K palette over the Mac's window, the sidebar's search on iOS.
    @State private var showingPalette = false
    /// The lists' data, kept while their tabs come and go.
    @State private var inboxes = Inboxes()
    /// The conversation open in each tab, shown at once like `tab`. Reading the core's state
    /// directly would undo a pick, then redo it, until the core caught up.
    @State private var openConversations: [AppNavigation.Tab: String] = [:]
    /// The latest pick sent for each tab; until it lands, the core's older state doesn't move it.
    @State private var conversationRequests: [AppNavigation.Tab: UUID] = [:]
    /// The plugin showing instead of the tab, by id. The core has no plugin route yet, so any
    /// navigation this view didn't send itself, such as a link or New Thread, closes it.
    @State private var openPlugin: String?
    /// Navigation sent from here and not answered yet, and the revision the last answer landed on.
    @State private var sending = 0
    @State private var sentRevision: UInt64 = 0
    @AppStorage("plugins-expanded") private var pluginsExpanded = true
    /// Which columns show. Every section shares one split view, so hiding the sidebar lasts
    /// across sections and account switches.
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// The column a collapsed split view (iPhone, narrow iPad windows) shows on top.
    @State private var preferredColumn = NavigationSplitViewColumn.content
    #if os(iOS)
        @State private var searchQuery = ""
        @State private var searchResults: [PaletteItem]?
        @State private var searchError: String?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #elseif os(macOS)
        @Environment(\.openSettings) private var openSettings
        @AppStorage("settings-pane") private var settingsPane = "app"
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init(client: AppClient, updater: PreviewUpdater) {
        _client = State(initialValue: client)
        self.updater = updater
    }

    var body: some View {
        Group {
            if !client.booted {
                // Saved profiles are still loading; showing the login screen
                // now would flash it before a signed-in workspace.
                Color.clear
            } else if client.view.active == nil {
                LogInView(client: client)
            } else {
                // Sections in the sidebar, the section's list beside it and the open thread or
                // conversation in the detail, as in Mail, so the list keeps its selection in view.
                // Home has no list. A compact width collapses the columns into one stack
                // with system Back navigation.
                NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredColumn) {
                    sidebar
                } content: {
                    contentColumn
                } detail: {
                    detailColumn
                    #if os(macOS)
                        // Home and the empty states share the lists' and conversations' surface.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Noora.backgroundPrimary)
                    #endif
                }
                // Here rather than on the sidebar, which leaves the screen on iPhone while a plugin shows.
                .task(id: "\(scenePhase == .active)/\(client.homeOnline)") {
                    guard scenePhase == .active else { return }
                    await client.followPlugins()
                }
                .onChange(of: client.plugins) { _, _ in
                    // Someone deleted the open plugin.
                    guard openPlugin != nil, plugin == nil else { return }
                    openPlugin = nil
                    if compact { preferredColumn = .sidebar }
                }
                // On the Mac, Jump To lives in the View menu (⌘K); the toolbar keeps one
                // search field, the open list's.
                .id(client.view.generation)
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 520)
        // While the palette is open, VoiceOver stays in it.
        .accessibilityHidden(showingPalette && client.view.active != nil)
        #endif
        .onChange(of: tab) { _, tab in
            if tab != client.view.navigation.tab {
                Task { await send("select_tab", ["tab": tab.rawValue]) }
            }
        }
        // Deep links, notification taps and profile switches change the tab in the core.
        // Settings opens the same way as its toolbar button: a window on the Mac, a sheet on iOS.
        .onChange(of: client.view.navigation.tab, initial: true) { _, coreTab in
            #if os(macOS)
                if coreTab == .profile {
                    settingsPane = "accounts"
                    openSettings()
                } else {
                    tab = coreTab
                }
            #else
                if coreTab == .profile {
                    showingProfile = true
                } else {
                    tab = coreTab
                }
            #endif
        }
        // Deep links, notification taps and Back change the open conversations in the core too.
        .onChange(of: client.view.navigation.thread_id, initial: true) { _, _ in followCore(.threads) }
        .onChange(of: client.view.navigation.lounge_id, initial: true) { _, _ in followCore(.lounges) }
        .onChange(of: client.view.navigation.dm_id, initial: true) { _, _ in followCore(.dms) }
        .focusedSceneValue(\.selectTab, client.view.active == nil ? nil : SelectTabAction { selected in
            if selected != .profile { openPlugin = nil }
            #if os(macOS)
                if selected == .profile {
                    settingsPane = "accounts"
                    openSettings()
                } else {
                    tab = selected
                }
            #else
                if selected == .profile {
                    showingProfile = true
                } else {
                    tab = selected
                    preferredColumn = .content
                }
            #endif
        })
        .focusedSceneValue(\.commandPalette, client.view.active == nil ? nil : CommandPaletteAction {
            #if os(iOS)
                revealSearch()
            #else
                showingPalette.toggle()
            #endif
        })
        #if os(macOS)
        .focusedSceneValue(\.accountMenu, client.view.active == nil ? nil : AccountMenuAction(
            accounts: client.view.accounts,
            select: { select($0) },
            add: { addingProfile = true },
            signOut: { Task { await PushNotifications.shared.signOut() } }
        ))
        .overlay(alignment: .top) {
            if showingPalette, client.view.active != nil {
                ZStack(alignment: .top) {
                    // Clicking outside closes it, like Spotlight.
                    Color.black.opacity(0.12)
                        .ignoresSafeArea()
                        .onTapGesture { showingPalette = false }
                        .accessibilityHidden(true)
                    CommandPalette(client: client, openPlugin: { openPlugin = $0 }, close: { showingPalette = false })
                        .padding(.top, 72)
                        .padding(.horizontal, 16)
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        #endif
        // Another account has other threads and lounges.
        .onChange(of: client.view.generation) { _, _ in showingPalette = false }
        #if os(iOS)
        // Links, notifications and search reveal the destination the core opened.
        .onChange(of: client.view.navigation.revision, initial: true) { _, _ in revealCoreDestination() }
        .onChange(of: preferredColumn) { _, column in
            // Back from a thread, a conversation or a new chat leaves it in the core too.
            guard horizontalSizeClass == .compact, column != .detail else { return }
            if openConversations[tab] != nil {
                show(nil, in: tab)
            } else if tab == .threads, client.view.navigation.compose != nil {
                Task { await client.perform("navigation_back") }
            }
        }
        #endif
        .brandTint()
        .task { await client.start() }
        .onOpenURL { url in Task { await client.openURL(url) } }
        // App Shortcuts route like links; the core holds them until sign-in.
        .onChange(of: shortcuts.path, initial: true) { _, path in
            guard let path else { return }
            shortcuts.path = nil
            Task { await client.perform("navigate", ["url": path]) }
        }
        // Memberships fill the account menu; a failed refresh keeps the saved ones quietly.
        .task(id: client.view.profiles.map(\.id)) {
            if !client.view.profiles.isEmpty {
                _ = try? await client.call("organizations")
            }
        }
        .task(id: client.view.active?.id) { await updater.check() }
        // Notifications reach the active profile when it has them on; switching moves them to the new one.
        .task(id: client.view.active?.id) {
            ThreadLiveActivity.shared.profileChanged()
            guard client.view.active != nil else { return }
            await PushNotifications.shared.refresh()
            await PushNotifications.shared.sync()
        }
        // Prepare and refresh the briefing independently of which screen is open.
        .task(id: "\(client.view.generation)/\(scenePhase == .active)/\(client.homeOnline)/\(client.homeRefresh)") {
            guard scenePhase == .active, client.view.active != nil else { return }
            await client.followHome()
        }
        // Keeps the person online in their organization while the app is in front.
        .task(id: PresenceKey(generation: client.view.generation, active: scenePhase == .active)) {
            guard scenePhase == .active, client.view.active != nil else {
                _ = try? await client.call("presence_disconnect")
                return
            }
            while !Task.isCancelled {
                _ = try? await client.call("presence")
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await updater.check() }
                Task {
                    await PushNotifications.shared.refresh()
                    await PushNotifications.shared.sync()
                }
                // Send what was written offline, such as threads started on a plane.
                Task { _ = try? await client.call("flush_outbox") }
            }
            #if os(iOS)
                if phase == .background, client.view.active != nil {
                    BackgroundSync.schedule()
                }
            #endif
        }
        .sheet(isPresented: Binding(
            get: { addingProfile && !showingProfile },
            set: { addingProfile = $0 }
        )) { addProfileSheet }
        #if os(iOS)
            .sheet(isPresented: $showingProfile) {
                NavigationStack {
                    // Adding an account pushes sign-in inside this sheet instead of stacking another sheet.
                    IOSSettingsView(client: client, updater: updater)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { CloseButton { showingProfile = false } }
                        }
                }
                // iOS presents alerts from the frontmost sheet, which a link to Settings opens first.
                .modifier(ConnectGitHubPrompt(client: client))
                .modifier(ErrorAlert(client: client))
            }
            // Leave the core's Settings route as soon as the sheet starts closing, so a link
            // that arrives during the animation opens it again instead of being lost.
            .onChange(of: showingProfile) { _, shown in
                if !shown, client.view.navigation.tab == .profile {
                    Task { await client.perform("select_tab", ["tab": tab.rawValue]) }
                }
            }
        #endif
            .onChange(of: client.view.generation) { _, _ in
                addingProfile = false
                openPlugin = nil
                #if os(iOS)
                    // A sign-in or account switch can land on Settings in the same update.
                    showingProfile = client.view.navigation.tab == .profile
                #else
                    showingProfile = false
                #endif
            }
            .onChange(of: client.view.navigation.revision) { _, revision in
                addingProfile = false
                if sending == 0, revision != sentRevision { openPlugin = nil }
            }
            .modifier(ErrorAlert(client: client, hidden: showingProfile))
        #if os(macOS)
            .modifier(ConnectGitHubPrompt(client: client))
        #endif
    }

    /// The workspace's sections. Account switching sits in the Mac's footer menu and the
    /// iOS navigation title's menu.
    private var sidebar: some View {
        sidebarList
            // On the sidebar because the body is at the type checker's limit; it shows whenever signed in.
            .focusedSceneValue(\.newThread, newThreadAction)
    }

    private var sidebarList: some View {
        List(selection: Binding<SidebarItem?>(
            get: {
                #if os(iOS)
                    // Back on iPhone deselects the section row, as in Settings and Mail.
                    if horizontalSizeClass == .compact, preferredColumn == .sidebar { return nil }
                #endif
                return plugin.map { .plugin($0.id) } ?? .section(tab)
            },
            set: { selected in
                switch selected {
                case let .section(selected):
                    openPlugin = nil
                    tab = selected
                case let .plugin(id): openPlugin = id
                case nil: return
                }
                #if os(iOS)
                    preferredColumn = .content
                #endif
            }
        )) {
            #if os(iOS)
                if showingPalette {
                    searchRows
                } else {
                    sectionRows
                }
            #else
                sectionRows
            #endif
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                // A newer preview waits here instead of interrupting with an alert.
                if updater.update != nil {
                    updateButton.buttonStyle(.borderless)
                }
                profilesMenu
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 280)
        #else
        .listStyle(.sidebar)
        .searchable(
            text: $searchQuery, isPresented: $showingPalette,
            placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search")
        )
        .task(id: searchQuery) {
            guard showingPalette else { return }
            await search()
        }
        .task(id: showingPalette) {
            guard showingPalette else { return }
            await search()
            // Lounges and DMs come from the last `lounges` answer; refresh it so they can be found.
            _ = try? await client.call("lounges")
            await search()
        }
        .navigationTitle(Text(verbatim: client.view.accounts.first(where: \.selected)?.name ?? String(localized: "Workspace")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { workspaceAccounts }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showingProfile = true }
                    .accessibilityIdentifier("settings")
            }
        }
        #endif
    }

    @ViewBuilder private var sectionRows: some View {
        #if os(macOS)
            if SettingsNavigationPreview.requested {
                Text("Local settings preview")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Label("Home", systemImage: "house").tag(SidebarItem.section(.home))
            Label("Threads", systemImage: "bubble.left.and.bubble.right").tag(SidebarItem.section(.threads))
            Label("Lounges", systemImage: "number").tag(SidebarItem.section(.lounges))
            Label("DMs", systemImage: "bubble.left.and.text.bubble.right").tag(SidebarItem.section(.dms))
            pluginRows
        #else
            NavigationLink(value: SidebarItem.section(.home)) { Label("Home", systemImage: "house") }
            NavigationLink(value: SidebarItem.section(.threads)) { Label("Threads", systemImage: "bubble.left.and.bubble.right") }
            NavigationLink(value: SidebarItem.section(.lounges)) { Label("Lounges", systemImage: "number") }
            NavigationLink(value: SidebarItem.section(.dms)) { Label("DMs", systemImage: "bubble.left.and.text.bubble.right") }
            pluginRows
            if updater.update != nil {
                // A newer preview waits here instead of interrupting with an alert.
                Section { updateButton }
            }
            #if targetEnvironment(simulator)
                if SettingsNavigationPreview.requested {
                    Text("Simulated settings — no account or connection")
                        .font(.caption).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            #endif
        #endif
    }

    /// An organization can have dozens, so the group collapses and stays that way.
    @ViewBuilder private var pluginRows: some View {
        if !client.plugins.isEmpty {
            Section(isExpanded: $pluginsExpanded) {
                ForEach(client.plugins) { plugin in
                    let label = Label { Text(verbatim: plugin.name) } icon: { Image(systemName: plugin.symbol) }
                    #if os(macOS)
                        // The narrow column can cut a long name short.
                        label.lineLimit(1).help(Text(verbatim: plugin.name)).tag(SidebarItem.plugin(plugin.id))
                    #else
                        NavigationLink(value: SidebarItem.plugin(plugin.id)) { label }
                    #endif
                }
            } header: {
                Text("Plugins")
            }
        }
    }

    /// The open plugin, while the organization still has it.
    private var plugin: AppPlugin? {
        openPlugin.flatMap { id in client.plugins.first { $0.id == id } }
    }

    /// Plugins have no screen of their own yet, so say how to change one.
    private func pluginPage(_ plugin: AppPlugin) -> some View {
        ContentUnavailableView {
            Label("Nothing Here Yet", systemImage: plugin.symbol)
        } description: {
            Text("This plugin only has a name and an icon. Ask in a thread to change or delete it.")
        } actions: {
            Button("New Thread") { client.startConversation() }
        }
        .navigationTitle(Text(verbatim: plugin.name))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var updateButton: some View {
        Button { Task { await updater.install() } } label: {
            Label(updater.installing ? "Updating…" : "Update Available", systemImage: "arrow.down.circle")
        }
        .disabled(updater.installing)
        .help("Install the latest preview of Luft")
        .accessibilityIdentifier("update-available")
    }

    /// The section's list: threads, lounges or DMs. Home has none, so the
    /// column stays out of the way beside them.
    @ViewBuilder private var contentColumn: some View {
        Group {
            if let plugin {
                if compact {
                    pluginPage(plugin)
                } else {
                    emptyContentColumn
                }
            } else {
                sectionColumn
            }
        }
        .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 440)
        #if os(iOS)
            .toolbar {
                // Home has no list to search, so it offers the sidebar's search, one Back away on
                // iPhone. The other sections search their own list.
                if compact, plugin == nil, tab == .home {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Search", systemImage: "magnifyingglass") { revealSearch() }
                    }
                }
            }
        #endif
    }

    @ViewBuilder private var sectionColumn: some View {
        switch tab {
        case .threads:
            // A new thread opens in the detail column, as a new conversation does in Messages.
            ThreadsView(
                client: client, compact: compact,
                inbox: inboxes.threads(client.view.generation), selection: selection
            )
        case .lounges, .dms:
            LoungesView(
                client: client, tab: tab.rawValue, compact: compact,
                inbox: inboxes.lounges(client.view.generation), selection: selection
            )
        case .home, .profile:
            #if os(iOS)
                if horizontalSizeClass == .compact {
                    sectionPage
                } else {
                    emptyContentColumn
                }
            #else
                emptyContentColumn
            #endif
        }
    }

    private var compact: Bool {
        #if os(iOS)
            horizontalSizeClass == .compact
        #else
            false
        #endif
    }

    private var emptyContentColumn: some View {
        Color.clear
            .navigationSplitViewColumnWidth(0)
            // The window keeps the section's name instead of falling back to the app's.
            .navigationTitle(plugin.map { Text(verbatim: $0.name) } ?? Text(tab.title))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var detailColumn: some View {
        if let plugin, !compact {
            NavigationStack { pluginPage(plugin) }.id(plugin.id)
        } else {
            sectionDetail
        }
    }

    @ViewBuilder private var sectionDetail: some View {
        switch tab {
        case .threads, .lounges, .dms:
            openConversation
        case .home, .profile:
            #if os(iOS)
                if horizontalSizeClass == .compact {
                    Color.clear
                } else {
                    NavigationStack { sectionPage }.id(tab)
                }
            #else
                NavigationStack { sectionPage }.id(tab)
            #endif
        }
    }

    @ViewBuilder private var sectionPage: some View {
        switch tab {
        case .home: HomeView(client: client)
        case .threads, .lounges, .dms, .profile: EmptyView()
        }
    }

    /// The list's selection is the open conversation: picking a row navigates like a
    /// link does, and links and notifications select their row.
    private var selection: Binding<String?> {
        Binding(get: { openConversations[tab] }, set: { show($0, in: tab) })
    }

    @ViewBuilder private var openConversation: some View {
        if let id = openConversations[tab] {
            NavigationStack {
                if tab == .threads {
                    ConversationView(client: client, id: id).id(id)
                } else {
                    LoungeConversationView(client: client, id: id, listedTitle: listedLoungeTitle(id)).id(id)
                }
            }
        } else if tab == .threads {
            #if os(iOS)
                // A new chat; the core's Start conversation route (`compose`) raises its keyboard or dictation.
                NavigationStack {
                    StartConversationView(
                        client: client, input: client.view.navigation.compose.map { $0 == "dictation" ? .voice : .text }
                    )
                }
            #else
                if let compose = client.view.navigation.compose {
                    NavigationStack {
                        StartConversationView(client: client, input: compose == "dictation" ? .voice : .text)
                    }
                } else {
                    ContentUnavailableView("No Thread Selected", systemImage: "bubble.left.and.bubble.right")
                }
            #endif
        } else {
            ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.text.bubble.right")
        }
    }

    #if os(iOS)
        /// Shows the column for what the core has open: the thread, conversation or new chat,
        /// otherwise the section's list.
        private func revealCoreDestination() {
            let navigation = client.view.navigation
            let open = switch navigation.tab {
            case .threads: navigation.thread_id != nil || navigation.compose != nil
            case .lounges: navigation.lounge_id != nil
            case .dms: navigation.dm_id != nil
            case .home, .profile: false
            }
            if navigation.tab != .profile {
                preferredColumn = open ? .detail : .content
            }
        }

        /// Search sits at the top of the sidebar; ⌘K and the Search button reveal it.
        private func revealSearch() {
            if horizontalSizeClass == .compact {
                preferredColumn = .sidebar
            } else {
                columnVisibility = .all
            }
            showingPalette = true
        }

        @ViewBuilder private var searchRows: some View {
            if let searchError {
                Text(verbatim: searchError).foregroundStyle(.secondary)
                Button("Try Again") { Task { await search() } }
            } else if let searchResults {
                if searchResults.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(searchResults, id: \.key) { item in
                        // Keep the query and results so Back restores the search context.
                        Button {
                            if item.id == "new_conversation" {
                                client.startConversation()
                            } else if item.kind == "plugin" {
                                openPlugin = item.id
                                preferredColumn = .content
                            } else if let url = item.url {
                                Task { await client.perform("navigate", ["url": url]) }
                            }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: item.title ?? String(localized: "Untitled"))
                                        .foregroundStyle(.primary)
                                    Text(item.kindLabel).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: item.symbol) }
                        }
                        .badge(item.unread ?? 0)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }

        private func search() async {
            let query = searchQuery
            searchResults = nil
            searchError = nil
            do {
                let results = try await client.searchWorkspace(query)
                guard !Task.isCancelled, showingPalette, query == searchQuery else { return }
                searchResults = results
            } catch {
                guard !Task.isCancelled, showingPalette, query == searchQuery else { return }
                searchError = error.localizedDescription
            }
        }
    #endif

    /// Opens a conversation in a tab, or closes it with nil: here at once, then in the core.
    private func show(_ id: String?, in tab: AppNavigation.Tab) {
        guard id != openConversations[tab] else { return }
        openConversations[tab] = id
        let request = UUID()
        conversationRequests[tab] = request
        Task {
            if let id {
                await send("navigate", ["url": "/\(tab.rawValue)/\(id)"])
            } else if client.view.navigation.tab == tab {
                await send("navigation_back")
            }
            // Landed or failed: from now on the tab shows what the core says.
            if conversationRequests[tab] == request {
                conversationRequests[tab] = nil
                followCore(tab)
            }
        }
    }

    /// Navigates for a pick made here. Its answer can land after the person has gone on to a plugin.
    private func send(_ operation: String, _ args: [String: Any] = [:]) async {
        sending += 1
        await client.perform(operation, args)
        sentRevision = client.view.navigation.revision
        sending -= 1
    }

    /// Shows the core's open conversation in a tab, unless a newer pick made here is still on its way.
    private func followCore(_ tab: AppNavigation.Tab) {
        guard conversationRequests[tab] == nil else { return }
        let navigation = client.view.navigation
        openConversations[tab] = switch tab {
        case .threads: navigation.thread_id
        case .lounges: navigation.lounge_id
        case .dms: navigation.dm_id
        case .home, .profile: nil
        }
    }

    private func listedLoungeTitle(_ id: String) -> String? {
        let page = inboxes.lounges(client.view.generation).page
        return (page?.lounges ?? []).first { $0.id == id }?.title ?? (page?.directs ?? []).first { $0.id == id }?.title
    }

    /// Switches the workspace to a personal account or organization.
    private func select(_ account: AppAccount) {
        Task { await client.perform("select_organization", ["id": account.profile_id, "name": account.name]) }
    }

    /// Shared workspace choices for the Mac footer and the iOS navigation title.
    private var workspaceAccounts: some View {
        ForEach(client.view.accounts) { account in
            Toggle(isOn: Binding(
                get: { account.selected },
                set: {
                    if $0 {
                        select(account)
                    }
                }
            )) {
                Text(verbatim: account.name)
                Text(verbatim: account.personal ? account.server : "@\(account.handle) · \(account.server)")
            }
            .disabled(account.rejected)
        }
    }

    private var profilesMenu: some View {
        Menu {
            workspaceAccounts
            #if os(macOS)
                Divider()
                Button("Add Account…", systemImage: "person.badge.plus") { addingProfile = true }
                Button("Account Settings…", systemImage: "person.crop.circle") {
                    settingsPane = "accounts"
                    openSettings()
                }
                .accessibilityIdentifier("personal-settings")
                Divider()
                Button("Sign Out") { Task { await PushNotifications.shared.signOut() } }
            #endif
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selectedOrganization == nil ? "person.crop.circle" : "building.2")
                Text(verbatim: client.view.accounts.first(where: \.selected)?.name ?? "")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Switch workspace")
        .accessibilityValue(client.view.accounts.first(where: \.selected)?.name ?? "")
        .accessibilityIdentifier("workspace-accounts")
        .help("Switch workspace")
    }

    private var addProfileSheet: some View {
        NavigationStack {
            LogInView(client: client)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { Task { await client.cancelSignIn(); addingProfile = false } }
                    }
                }
                .onDisappear { Task { await client.cancelSignIn() } }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 640)
        #endif
    }

    /// ⌘N from sections with nothing of their own to compose, such as Home.
    private var newThreadAction: ComposeAction? {
        guard client.view.active != nil else { return nil }
        return ComposeAction(title: "New Thread") {
            Task { await client.perform("navigate", ["url": "/threads/new"]) }
        }
    }

    /// The organization the active profile works in, when it isn't the personal account.
    private var selectedOrganization: AppAccount? {
        guard let active = client.view.active, !active.rejected else { return nil }
        return client.view.accounts.first { $0.profile_id == active.id && $0.selected && !$0.personal }
    }
}

/// What the sidebar selects.
private enum SidebarItem: Hashable {
    case section(AppNavigation.Tab)
    case plugin(String)
}

/// A sheet a settings section opens. The settings form presents it rather than the section:
/// a sheet attached inside the form's lazy rows closes when the rows reload, as they do while
/// the sections load on the first visit.
struct SettingsSheet: Identifiable {
    let id = UUID()
    let content: AnyView

    init(@ViewBuilder _ content: () -> some View) {
        self.content = AnyView(content())
    }
}

#if os(iOS)
/// The selected organization's settings, apart from the person's own in Profile.
private struct OrganizationSettingsView: View {
    let client: AppClient
    let handle: String
    @Environment(\.settingsProfileID) private var profileID
    @State private var sheet: SettingsSheet?

    var body: some View {
        Form {
            Section {
                LabeledContent("Organization", value: "@\(handle)")
            }
            Section {
                // Pushed like MCP Servers, instead of a sheet over the Settings sheet.
                NavigationLink {
                    SavedPromptsView(client: client, accountHandle: handle, embedded: true)
                        .environment(\.settingsProfileID, profileID)
                } label: {
                    Label("Saved Prompts", systemImage: "text.badge.star")
                }
                .accessibilityIdentifier("manage-saved-prompts")
                NavigationLink {
                    Form {
                        MCPServersSection(client: client, accountHandle: handle, sheet: $sheet)
                            .environment(\.settingsProfileID, profileID)
                    }
                    .navigationTitle("MCP Servers")
                } label: {
                    Label("MCP Servers", systemImage: "server.rack")
                }
                .accessibilityIdentifier("organization-mcp-servers")
            }
        }
        .sheet(item: $sheet) { $0.content }
        .navigationTitle("Organization Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

/// The lists' data for one signed-in generation. Another account or organization starts
/// empty ones as it renders, so a list never shows the previous account's rows.
@MainActor private final class Inboxes {
    private var generation: UInt64?
    private var threadInbox = ThreadInbox()
    private var loungeInbox = LoungeInbox()

    func threads(_ generation: UInt64) -> ThreadInbox {
        reset(generation)
        return threadInbox
    }

    func lounges(_ generation: UInt64) -> LoungeInbox {
        reset(generation)
        return loungeInbox
    }

    private func reset(_ generation: UInt64) {
        guard generation != self.generation else { return }
        self.generation = generation
        threadInbox = ThreadInbox()
        loungeInbox = LoungeInbox()
    }
}

private struct PresenceKey: Equatable {
    let generation: UInt64
    let active: Bool
}

private struct SettingsProfileKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsProfileID: String? {
        get { self[SettingsProfileKey.self] }
        set { self[SettingsProfileKey.self] = newValue }
    }
}

#if os(iOS)
    /// Settings push within their own sheet, without replacing the workspace's navigation.
    struct IOSSettingsView: View {
        let client: AppClient
        let updater: PreviewUpdater

        var body: some View {
            Form {
                Section {
                    NavigationLink {
                        Form {
                            AppPreferencesSections(client: client, updater: updater)
                            Section {
                                Link("Terms of Service", destination: URL(string: "https://tuist.dev/terms")!)
                                Link("Privacy Policy", destination: URL(string: "https://tuist.dev/privacy")!)
                                Link("Get Help", destination: URL(string: "mailto:contact@tuist.dev")!)
                            }
                        }
                        .navigationTitle("App")
                    } label: { Label("App", systemImage: "app.badge") }
                        .accessibilityIdentifier("settings-app")
                } footer: { Text("Preferences for this device.") }

                Section {
                    NavigationLink {
                        accounts
                    } label: { Label("Accounts", systemImage: "person.crop.circle") }
                        .accessibilityIdentifier("settings-account")
                } footer: { Text("Personal settings that follow your account.") }

                Section {
                    NavigationLink {
                        organizations
                    } label: { Label("Organizations", systemImage: "building.2") }
                        .accessibilityIdentifier("settings-organizations")
                } footer: { Text("Shared settings for your organizations.") }
            }
            .navigationTitle("Settings")
        }

        private var accounts: some View {
            Form {
                if client.view.profiles.isEmpty {
                    ContentUnavailableView(
                        "No Account", systemImage: "person.crop.circle",
                        description: Text("Add an account to configure your personal settings.")
                    )
                }
                Section {
                    ForEach(client.view.profiles) { profile in
                        NavigationLink {
                            ProfileView(client: client)
                                .environment(\.settingsProfileID, profile.id)
                                .id(profile.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: profile.email ?? profile.handle ?? profile.server)
                                Text(verbatim: profile.server).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    // Sign-in pushes inside the Settings sheet instead of stacking another sheet.
                    NavigationLink {
                        LogInView(client: client)
                            .onDisappear { Task { await client.cancelSignIn() } }
                    } label: {
                        Label("Add Account", systemImage: "person.badge.plus")
                    }
                    .accessibilityIdentifier("add-account")
                }
            }
            .navigationTitle("Accounts")
        }

        private var organizations: some View {
            Group {
                if client.view.accounts.contains(where: { !$0.personal }) {
                    List {
                        ForEach(client.view.accounts) { organization in
                            if !organization.personal {
                                NavigationLink {
                                    OrganizationSettingsView(client: client, handle: organization.name)
                                        .environment(\.settingsProfileID, organization.profile_id)
                                        .id(organization.id)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: organization.name)
                                        Text(verbatim: "@\(organization.handle) · \(organization.server)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .disabled(organization.rejected)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No Organizations", systemImage: "building.2",
                        description: Text("Organizations from your signed-in accounts appear here.")
                    )
                }
            }
            .navigationTitle("Organizations")
        }
    }
#endif

struct ActivityDetailsSetting: View {
    @AppStorage private var technicalDetails: Bool

    static func key(_ profileID: String?) -> String {
        "technical-activity-details/\(profileID ?? "signed-out")"
    }

    init(profileID: String) {
        _technicalDetails = AppStorage(wrappedValue: false, Self.key(profileID))
    }

    var body: some View {
        Toggle("Show technical activity details", isOn: $technicalDetails)
    }
}

#if os(iOS)
/// One account's settings, pushed from Settings ▸ Accounts. The Mac's are in `SettingsView`.
private struct ProfileView: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    @State private var confirmingDelete = false
    @State private var sheet: SettingsSheet?

    var body: some View {
        Form {
            sections
        }
        .sheet(item: $sheet) { $0.content }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
            .alert(
                Text("Delete \(deletedHandle)?"), isPresented: $confirmingDelete
            ) {
                Button("Cancel", role: .cancel) {}
                Button("Delete Account", role: .destructive) {
                    Task {
                        do { _ = try await client.call("delete_account", profileID: profileID) }
                        catch { client.error = error.localizedDescription }
                    }
                }
            } message: {
                Text("The account and its data are deleted right away. This can’t be undone.")
            }
    }

    /// The account this page edits: the active one, or the one Settings opened.
    private var account: AppProfile? {
        profileID == nil ? client.view.active : client.view.profiles.first { $0.id == profileID }
    }

    private var deletedHandle: String {
        account?.handle ?? account?.email ?? ""
    }

    @ViewBuilder private var sections: some View {
        if let account {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 72))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                    Text(verbatim: "@\(account.handle ?? account.email ?? "")")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            if account.rejected {
                // The server refused this profile's session; signing in again replaces it.
                Section {
                    // Words stay readable in the secondary label color; only the symbol carries the tint.
                    Label {
                        Text("Your session has expired. Sign in again to keep using this profile.")
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Button("Sign In Again") {
                        Task { await client.signIn(server: account.server, provider: "tuist") }
                    }
                    .disabled(client.signingIn)
                }
            }

            Section {
                LabeledContent("Email", value: account.email ?? "")
                LabeledContent(
                    "Server",
                    value: account.server.hasSuffix("/")
                        ? String(account.server.dropLast()) : account.server
                )
                ActivityDetailsSetting(profileID: account.id).id(account.id)
            }

            if !account.rejected {
                GitHubConnectionSection(client: client, account: account).id(account.id)
            }

            // Organization-owned servers have a separate destination in the navigation list.
            if !account.rejected {
                AISubscriptionsSection(client: client, sheet: $sheet)
                MCPServersSection(client: client, accountHandle: nil, sheet: $sheet)
            }
        }

            Section {
                Button("Sign Out") { Task { await PushNotifications.shared.signOut(profileID: profileID) } }
                    .frame(maxWidth: .infinity)
            }

            Section {
                Button("Delete Account…", role: .destructive) { confirmingDelete = true }
                    .frame(maxWidth: .infinity)
            }
    }
}
#endif

/// The GitHub account Tuist checks this profile's repository access with.
/// Visible data stays fresh: it reloads whenever a browser flow ends.
private struct GitHubConnectionSection: View {
    let client: AppClient
    let account: AppProfile
    @State private var login: String?
    @State private var loaded = false
    @State private var failed = false
    @State private var reload = 0
    @State private var confirmingDisconnect = false
    @State private var disconnecting = false

    var body: some View {
        Section {
            if failed {
                LabeledContent("GitHub", value: String(localized: "Couldn't load"))
                Button("Try Again") { reload += 1 }
            } else {
                if let login {
                    LabeledContent("GitHub", value: "@\(login)")
                    Button("Disconnect GitHub", role: .destructive) { confirmingDisconnect = true }
                        .disabled(disconnecting)
                }
                Button(login == nil ? "Connect GitHub" : "Connect Another GitHub Account") {
                    Task { await client.signIn(server: account.server, provider: "github", profileID: account.id) }
                }
                .disabled(client.signingIn || !loaded)
            }
        } footer: {
            Text("Threads check repository access as your GitHub account. Any GitHub account you control works, including one you sign in to another Tuist account with.")
        }
        .confirmationDialog(
            "Disconnect @\(login ?? "")?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect GitHub", role: .destructive) { Task { await disconnect() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Threads lose access to repositories this GitHub account reaches until you connect it again.")
        }
        .task(id: LoadKey(signingIn: client.signingIn, reload: reload)) {
            guard !client.signingIn else { return }
            await load()
        }
    }

    private struct LoadKey: Equatable {
        let signingIn: Bool
        let reload: Int
    }

    private func load() async {
        do {
            let data = try await client.call("github_connection", profileID: account.id)
            login = (data["connected"] as? Bool == true) ? data["login"] as? String : nil
            failed = false
            loaded = true
        } catch {
            failed = true
        }
    }

    private func disconnect() async {
        disconnecting = true
        defer { disconnecting = false }
        do {
            _ = try await client.call("disconnect_github", profileID: account.id)
            login = nil
        } catch {
            client.error = error.localizedDescription
        }
    }
}

/// `/profile/github`, such as an agent's link for a missing GitHub identity, asks before the
/// browser opens, so no link starts a sign-in by itself. Dismissing it returns to Profile.
private struct ConnectGitHubPrompt: ViewModifier {
    let client: AppClient

    func body(content: Content) -> some View {
        content.alert("Connect GitHub", isPresented: Binding(
            get: { client.view.navigation.connect_github && client.view.active != nil },
            set: { shown in
                guard !shown, client.view.navigation.connect_github else { return }
                Task { await client.perform("navigate", ["url": "/profile"]) }
            }
        )) {
            Button("Connect GitHub") {
                guard let active = client.view.active else { return }
                Task { await client.signIn(server: active.server, provider: "github", profileID: active.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Threads check repository access as your GitHub account. Any GitHub account you control works, including one you sign in to another Tuist account with.")
        }
    }
}

/// The core's last error. `hidden` defers it while another presentation shows it instead.
private struct ErrorAlert: ViewModifier {
    let client: AppClient
    var hidden = false

    func body(content: Content) -> some View {
        content.alert("Something Went Wrong", isPresented: Binding(
            get: { client.error != nil && !hidden }, set: {
                // Hiding it hands the error to the other presentation instead of dropping it.
                if !$0, !hidden {
                    client.error = nil
                }
            }
        )) {
            Button("OK") { client.error = nil }
        } message: { Text(verbatim: client.error ?? "") }
    }
}

/// Preferences for this app and device, independent of the selected workspace.
struct AppPreferencesSections: View {
    let client: AppClient
    let updater: PreviewUpdater
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    var body: some View {
        #if os(iOS)
            Section {
                ThemePicker()
            } footer: {
                Text("Themes follow the system appearance.")
            }
        #endif
        if client.view.active != nil, PushNotifications.environment != nil {
            NotificationsSection(client: client)
        }
        Section {
            // Previews share one version; the build number tells them apart.
            LabeledContent("App Version", value: "\(Self.version) (\(Self.build))")
            PreviewUpdateRow(updater: updater)
        }
    }
}

/// The shipping app's opt-in (`app/Sources/TuistNotifications/NotificationsView.swift`):
/// notifications stay off until the person turns them on for the active profile.
private struct NotificationsSection: View {
    let client: AppClient
    @Environment(\.openURL) private var openURL
    private var push: PushNotifications {
        .shared
    }

    var body: some View {
        Section {
            #if os(iOS)
                if let account = client.view.active {
                    LabeledContent("Account", value: account.email ?? account.handle ?? account.server)
                }
            #endif
            Toggle("Notifications on This Device", isOn: Binding(
                get: { push.isEnabled },
                set: { isOn in
                    Task {
                        do { try await push.setEnabled(isOn) }
                        catch { client.error = error.localizedDescription }
                    }
                }
            ))
            .disabled(push.permission == .unknown || push.pendingEnabled != nil)
            #if os(iOS)
                LiveActivitiesToggle()
            #endif
        } footer: {
            Text("Get notified on this device when a thread you started finishes.")
        }

        if push.permission == .denied {
            Section {
                Button("Turn On in Settings") {
                    #if os(iOS)
                        let settings = UIApplication.openNotificationSettingsURLString
                    #else
                        let settings = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                    #endif
                    if let url = URL(string: settings) {
                        openURL(url)
                    }
                }
            } footer: {
                Text("Notifications are turned off for Luft in Settings.")
            }
        }
    }
}
