import SwiftUI

/// A screen opened from the workspace's navigation list.
enum WorkspaceRoute: Hashable {
    case thread(String)
    /// A lounge, or a DM in the DMs stack.
    case lounge(String)
    case list(AppNavigation.Tab)
}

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
    /// Whether Start conversation shows. `ThreadsView` decides from the core's `navigation.compose`;
    /// the sheet lives here so rebuilding the signed-in views for a new generation keeps it and its draft.
    @State private var startingConversation = false
    /// Whether the ⌘K palette is over the window.
    @State private var showingPalette = false
    /// The lists' data, kept while their tabs come and go.
    @State private var inboxes = Inboxes()
    /// The conversation open in each tab, shown at once like `tab`. Reading the core's state
    /// directly would undo a pick, then redo it, until the core caught up.
    @State private var openConversations: [AppNavigation.Tab: String] = [:]
    /// The latest pick sent for each tab; until it lands, the core's older state doesn't move it.
    @State private var conversationRequests: [AppNavigation.Tab: UUID] = [:]
    #if os(iOS)
        @State private var preferredColumn = NavigationSplitViewColumn.detail
        @State private var showingSidebar = false
        @State private var sidebarDragOffset: CGFloat?
        @GestureState private var sidebarGestureActive = false
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        @Environment(\.layoutDirection) private var layoutDirection
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                #if os(macOS)
                    // On the Mac, a source-list sidebar takes the place of the tab bar. Conversations
                    // follow Mail and Messages: sidebar, list, then the selected conversation, so the
                    // list stays in view with its selection while a conversation is open.
                    Group {
                        if tab == .ops || tab == .home {
                            NavigationSplitView {
                                sidebar
                            } detail: {
                                NavigationStack {
                                    if tab == .home {
                                        HomeView(client: client)
                                    } else {
                                        OpsView(client: client)
                                    }
                                }
                                .id(tab)
                            }
                        } else {
                            NavigationSplitView {
                                sidebar
                            } content: {
                                conversationList
                                    .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 440)
                            } detail: {
                                openConversation
                            }
                        }
                    }
                    .id(client.view.generation)
                #else
                    Group {
                        if horizontalSizeClass == .compact {
                            workspaceDrawer
                        } else {
                            workspaceSplitView
                        }
                    }
                    .id(client.view.generation)
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 520)
        #endif
        .onChange(of: tab) { _, tab in
            if tab != client.view.navigation.tab {
                Task { await client.perform("select_tab", ["tab": tab.rawValue]) }
            }
        }
        // Deep links, notification taps and profile switches change the tab in the core.
        // Settings opens the same way as its toolbar button: a window on the Mac, a sheet on iOS.
        .onChange(of: client.view.navigation.tab, initial: true) { _, coreTab in
            #if os(macOS)
                if coreTab == .profile {
                    settingsPane = "account"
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
            #if os(macOS)
                if selected == .profile {
                    settingsPane = "account"
                    openSettings()
                } else {
                    tab = selected
                }
            #else
                if selected == .profile {
                    showingProfile = true
                } else {
                    tab = selected
                }
            #endif
        })
        .focusedSceneValue(\.commandPalette, client.view.active == nil ? nil : CommandPaletteAction {
            #if os(iOS)
                if horizontalSizeClass == .compact {
                    setSidebar(true)
                    showingPalette = true
                    return
                }
                preferredColumn = .sidebar
            #endif
            showingPalette.toggle()
        })
        #if os(macOS)
        .overlay(alignment: .top) {
            if showingPalette, client.view.active != nil {
                ZStack(alignment: .top) {
                    // Clicking outside closes it, like Spotlight.
                    Color.black.opacity(0.12)
                        .ignoresSafeArea()
                        .onTapGesture { showingPalette = false }
                        .accessibilityHidden(true)
                    CommandPalette(client: client, close: { showingPalette = false })
                        .padding(.top, 72)
                        .padding(.horizontal, 16)
                }
            }
        }
        #endif
        // Another account has other threads and lounges.
        .onChange(of: client.view.generation) { _, _ in showingPalette = false }
        .tint(Noora.primary)
        // Omarchy themes have one appearance; system controls and bars follow it.
        .preferredColorScheme(Themes.shared.selected.appearance)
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
            guard scenePhase == .active, client.view.active != nil, client.homeOnline else { return }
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
        .sheet(isPresented: $startingConversation, onDismiss: {
            // Cancel and swipe-down leave the core's Start conversation route.
            if client.view.navigation.compose != nil {
                Task { await client.perform("navigation_back") }
            }
        }) {
            NavigationStack {
                StartConversationView(
                    client: client, input: client.view.navigation.compose == "dictation" ? .voice : .text
                )
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #endif
        }
        .sheet(isPresented: Binding(
            get: { addingProfile && !showingProfile },
            set: { addingProfile = $0 }
        )) { addProfileSheet }
        #if os(iOS)
            .sheet(isPresented: $showingProfile) {
                NavigationStack {
                    IOSSettingsView(client: client, updater: updater, addingProfile: $addingProfile)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showingProfile = false } }
                        }
                }
                .sheet(isPresented: $addingProfile) { addProfileSheet }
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
                #if os(iOS)
                    // A sign-in or account switch can land on Settings in the same update.
                    showingProfile = client.view.navigation.tab == .profile
                #else
                    showingProfile = false
                #endif
            }
            .onChange(of: client.view.navigation.revision) { _, _ in
                addingProfile = false
            }
            .modifier(ErrorAlert(client: client, hidden: showingProfile))
        #if os(macOS)
            .modifier(ConnectGitHubPrompt(client: client))
        #endif
            // A newer preview found at launch or on returning: suggest it once; Profile keeps the Update row.
            .alert("New version available", isPresented: $updater.suggesting) {
                Button("Update") { Task { await updater.install() } }
                Button("Later", role: .cancel) {}
            } message: {
                Text("Update Luft to stay on the latest preview.")
            }
    }

    /// The Lounges or DMs list, and the conversation the core says is open in it.
    private func loungesStack(_ tab: AppNavigation.Tab) -> some View {
        NavigationStack(path: Binding(
            get: { openConversations[tab].map { [WorkspaceRoute.lounge($0)] } ?? [] },
            set: { routes in
                if case let .lounge(id) = routes.last {
                    show(id, in: tab)
                } else {
                    show(nil, in: tab)
                }
            }
        )) {
            LoungesView(client: client, tab: tab.rawValue, inbox: inboxes.lounges(client.view.generation))
                .navigationDestination(for: WorkspaceRoute.self) { destination($0) }
        }
    }

    #if os(macOS)
        private var sidebar: some View {
            List(selection: $tab) {
                if SettingsNavigationPreview.requested {
                    Text("Local settings preview")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Label("Home", systemImage: "house").tag(AppNavigation.Tab.home)
                Label("Threads", systemImage: "bubble.left.and.bubble.right").tag(AppNavigation.Tab.threads)
                Label("Lounges", systemImage: "number").tag(AppNavigation.Tab.lounges)
                Label("DMs", systemImage: "bubble.left.and.text.bubble.right").tag(AppNavigation.Tab.dms)
                Label("Ops", systemImage: "square.stack.3d.up").tag(AppNavigation.Tab.ops)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                profilesMenu
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 280)
        }

        /// The conversation open in this tab.
        private var openID: String? {
            openConversations[tab]
        }

        /// The list's selection is the open conversation: picking a row navigates like a
        /// link does, and links and notifications select their row.
        private var selection: Binding<String?> {
            Binding(get: { openID }, set: { show($0, in: tab) })
        }

        @ViewBuilder private var conversationList: some View {
            switch tab {
            case .threads:
                ThreadsView(
                    client: client, starting: $startingConversation,
                    inbox: inboxes.threads(client.view.generation), selection: selection
                )
            case .lounges, .dms:
                LoungesView(
                    client: client, tab: tab.rawValue,
                    inbox: inboxes.lounges(client.view.generation), selection: selection
                )
            case .home, .profile, .ops: EmptyView()
            }
        }

        @ViewBuilder private var openConversation: some View {
            if let id = openID {
                NavigationStack { destination(tab == .threads ? .thread(id) : .lounge(id)) }
            } else {
                ContentUnavailableView(
                    tab == .threads ? "No Thread Selected" : "No Conversation Selected",
                    systemImage: tab == .threads ? "bubble.left.and.bubble.right" : "bubble.left.and.text.bubble.right"
                )
            }
        }
    #else
        private var workspaceDrawer: some View {
            GeometryReader { geometry in
                let width = geometry.size.width - 64
                let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
                let offset = sidebarDragOffset ?? (showingSidebar ? width : 0)
                let progress = offset / width
                let canGoBack = (tab == .lounges || tab == .dms) && openConversations[tab] != nil
                ZStack(alignment: .leading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Group {
                            if showingPalette {
                                Text("Search").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            } else {
                                Menu {
                                    workspaceAccounts
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(verbatim: client.view.accounts.first(where: \.selected)?.name ?? "Luft")
                                            .font(.title2.bold())
                                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                                    }
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)

                        ThreadsView(
                            client: client, starting: .constant(false), inbox: inboxes.threads(client.view.generation),
                            searchPresented: $showingPalette, open: { open($0) },
                            drawerSettings: { showingProfile = true },
                            drawerNewConversation: {
                                setSidebar(false)
                                client.startConversation()
                            }
                        )
                    }
                    .frame(width: width)
                    .accessibilityHidden(!showingSidebar)
                    .allowsHitTesting(showingSidebar)
                    .accessibilityAction(.escape) { setSidebar(false) }

                    destinationStack(tab)
                        .frame(width: geometry.size.width)
                        .background(Noora.backgroundPrimary.ignoresSafeArea())
                        .scrollDisabled(showingSidebar || sidebarDragOffset != nil)
                        .allowsHitTesting(!showingSidebar)
                        .accessibilityHidden(showingSidebar)
                        .overlay {
                            Color.black.opacity(0.08 * progress).ignoresSafeArea().allowsHitTesting(false)
                        }
                        // A mask that ignores the safe area keeps backgrounds under the status bar and home indicator.
                        .mask { RoundedRectangle(cornerRadius: 28 * progress).ignoresSafeArea() }
                        .shadow(color: .black.opacity(0.16 * progress), radius: 16)
                        .offset(x: offset * direction)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                .overlay(alignment: .leading) {
                    if !showingSidebar, !canGoBack {
                        // Reserve the edge swipe before the detail's scroll view sees the touch.
                        Color.clear.frame(width: 24).contentShape(Rectangle())
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .trailing) {
                    if showingSidebar {
                        Color.clear.frame(width: 64).contentShape(Rectangle())
                            .onTapGesture { setSidebar(false) }
                            .accessibilityLabel("Close sidebar")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { setSidebar(false) }
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 10)
                    .updating($sidebarGestureActive) { _, active, _ in active = true }
                    .onChanged { gesture in
                        let travel = gesture.translation.width * direction
                        if sidebarDragOffset == nil {
                            let edge = direction > 0 ? gesture.startLocation.x : geometry.size.width - gesture.startLocation.x
                            guard abs(travel) > abs(gesture.translation.height),
                                  showingSidebar ? travel < 0 : (!canGoBack && edge < 24 && travel > 0)
                            else { return }
                        }
                        sidebarDragOffset = min(width, max(0, (showingSidebar ? width : 0) + travel))
                    }
                    .onEnded { gesture in
                        guard let sidebarDragOffset else { return }
                        let distance = abs(sidebarDragOffset - (showingSidebar ? width : 0))
                        let projected = (showingSidebar ? width : 0) + gesture.predictedEndTranslation.width * direction
                        setSidebar((distance >= 64 ? projected : sidebarDragOffset) > width / 2)
                    })
                .onChange(of: sidebarGestureActive) { _, active in
                    if !active, sidebarDragOffset != nil { setSidebar(showingSidebar) }
                }
            }
            .background(Noora.backgroundPrimary.ignoresSafeArea())
            .onChange(of: client.view.navigation.revision) { _, _ in setSidebar(false) }
            .onChange(of: client.view.generation) { _, _ in setSidebar(false) }
        }

        private func setSidebar(_ visible: Bool) {
            guard showingSidebar != visible || sidebarDragOffset != nil else { return }
            if !visible { showingPalette = false }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                showingSidebar = visible
                sidebarDragOffset = nil
            }
        }

        /// Regular widths keep the system's two-column layout.
        private var workspaceSplitView: some View {
            NavigationSplitView(preferredCompactColumn: $preferredColumn) {
                ThreadsView(
                    client: client, starting: .constant(false), inbox: inboxes.threads(client.view.generation),
                    searchPresented: $showingPalette,
                    persistentSelection: horizontalSizeClass == .regular,
                    open: { open($0) }
                )
                .navigationTitle(Text(verbatim: client.view.accounts.first(where: \.selected)?.name ?? "Luft"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbarTitleMenu { workspaceAccounts }
                .toolbar {
                    profileButton
                    ToolbarItemGroup(placement: .bottomBar) {
                        Spacer()
                        if inboxes.threads(client.view.generation).available {
                            Button("New conversation", systemImage: "square.and.pencil") { client.startConversation() }
                                .keyboardShortcut("n", modifiers: .command)
                        }
                    }
                }
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 440)
            } detail: {
                destinationStack(tab)
            }
            .onChange(of: client.view.navigation.revision) { _, _ in
                preferredColumn = .detail
            }
        }

        /// Each destination uses the system's navigation stack and Back gesture.
        private func destinationStack(_ tab: AppNavigation.Tab) -> some View {
            NavigationStack(path: Binding<[WorkspaceRoute]>(
                get: {
                    guard tab == .lounges || tab == .dms else { return [] }
                    return openConversations[tab].map { [WorkspaceRoute.lounge($0)] } ?? []
                },
                set: { routes in
                    if case let .lounge(id) = routes.last {
                        show(id, in: tab)
                    } else {
                        show(nil, in: tab)
                    }
                }
            )) {
                Group {
                    switch tab {
                    case .threads: threadsRoot
                    default: destination(.list(tab))
                    }
                }
                .toolbar {
                    if horizontalSizeClass == .compact {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Open sidebar", systemImage: "sidebar.leading") { setSidebar(true) }
                        }
                    }
                }
                .navigationDestination(for: WorkspaceRoute.self) { destination($0) }
            }
        }

        /// The open thread, or a new chat when none is.
        @ViewBuilder private var threadsRoot: some View {
            let navigation = client.view.navigation
            if let id = navigation.thread_id {
                ConversationView(client: client, id: id).id(id)
            } else {
                // A new chat; the core's Start conversation route (`compose`) raises its keyboard or dictation.
                StartConversationView(client: client, input: navigation.compose.map { $0 == "dictation" ? .voice : .text })
            }
        }

        private var profileButton: some ToolbarContent {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showingProfile = true }
                    .accessibilityIdentifier("settings")
            }
        }

        /// A sidebar selection reveals the detail once the core publishes the destination.
        private func open(_ route: WorkspaceRoute) {
            let url: String
            switch route {
            case let .thread(id): url = "/threads/\(id)"
            case let .lounge(id): url = "/\(client.view.navigation.tab.rawValue)/\(id)"
            // Lounges and DMs open at their list, not a conversation left open there.
            case let .list(tab): url = "/\(tab.rawValue)"
            }
            // Selecting the current route need not advance the core's revision.
            if url == client.view.navigation.path { setSidebar(false) }
            Task { await client.perform("navigate", ["url": url]) }
        }
    #endif

    @ViewBuilder private func destination(_ route: WorkspaceRoute) -> some View {
        switch route {
        case let .thread(id): ConversationView(client: client, id: id).id(id)
        case let .lounge(id):
            LoungeConversationView(client: client, id: id, listedTitle: listedLoungeTitle(id)).id(id)
        // iOS shows Settings as a sheet instead.
        case .list(.profile): ProfileView(client: client, updater: updater, addingProfile: $addingProfile)
        case .list(.ops): OpsView(client: client)
        case .list(.home): HomeView(client: client)
        case let .list(tab): LoungesView(client: client, tab: tab.rawValue, inbox: inboxes.lounges(client.view.generation))
        }
    }

    /// Opens a conversation in a tab, or closes it with nil: here at once, then in the core.
    private func show(_ id: String?, in tab: AppNavigation.Tab) {
        guard id != openConversations[tab] else { return }
        openConversations[tab] = id
        let request = UUID()
        conversationRequests[tab] = request
        Task {
            if let id {
                await client.perform("navigate", ["url": "/\(tab.rawValue)/\(id)"])
            } else if client.view.navigation.tab == tab {
                await client.perform("navigation_back")
            }
            // Landed or failed: from now on the tab shows what the core says.
            if conversationRequests[tab] == request {
                conversationRequests[tab] = nil
                followCore(tab)
            }
        }
    }

    /// Shows the core's open conversation in a tab, unless a newer pick made here is still on its way.
    private func followCore(_ tab: AppNavigation.Tab) {
        guard conversationRequests[tab] == nil else { return }
        let navigation = client.view.navigation
        openConversations[tab] = switch tab {
        case .threads: navigation.thread_id
        case .lounges: navigation.lounge_id
        case .dms: navigation.dm_id
        case .home, .profile, .ops: nil
        }
    }

    private func listedLoungeTitle(_ id: String) -> String? {
        let page = inboxes.lounges(client.view.generation).page
        return (page?.lounges ?? []).first { $0.id == id }?.title ?? (page?.directs ?? []).first { $0.id == id }?.title
    }

    /// Shared workspace choices for the Mac footer and the iOS navigation title.
    private var workspaceAccounts: some View {
        ForEach(client.view.accounts) { account in
            Toggle(isOn: Binding(
                get: { account.selected },
                set: {
                    if $0 {
                        Task { await client.perform(
                            "select_organization", ["id": account.profile_id, "name": account.name]
                        ) }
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
                    settingsPane = "account"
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

    /// The organization the active profile works in, when it isn't the personal account.
    private var selectedOrganization: AppAccount? {
        guard let active = client.view.active, !active.rejected else { return nil }
        return client.view.accounts.first { $0.profile_id == active.id && $0.selected && !$0.personal }
    }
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

/// The selected organization's settings, apart from the person's own in Profile.
struct OrganizationSettingsView: View {
    let client: AppClient
    let handle: String
    @Environment(\.settingsProfileID) private var profileID
    @State private var sheet: SettingsSheet?

    var body: some View {
        Form {
            #if os(iOS)
                Section {
                    LabeledContent("Organization", value: "@\(handle)")
                }
                .listRowBackground(Noora.backgroundTertiary)
            #endif
            Section {
                Button {
                    sheet = SettingsSheet {
                        SavedPromptsView(client: client, accountHandle: handle)
                            .environment(\.settingsProfileID, profileID)
                    }
                } label: {
                    Label("Saved Prompts", systemImage: "text.badge.star")
                        .foregroundStyle(Noora.labelPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                #if os(macOS)
                .buttonStyle(.plain)
                #endif
                .accessibilityIdentifier("manage-saved-prompts")
                NavigationLink {
                    Form {
                        MCPServersSection(client: client, accountHandle: handle, sheet: $sheet)
                            .environment(\.settingsProfileID, profileID)
                            .listRowBackground(Noora.backgroundTertiary)
                    }
                    #if os(macOS)
                    .formStyle(.grouped)
                    #endif
                    .scrollContentBackground(.hidden)
                    .background(Noora.backgroundPrimary)
                    .navigationTitle("MCP Servers")
                } label: {
                    Label("MCP Servers", systemImage: "server.rack")
                }
                .accessibilityIdentifier("organization-mcp-servers")
            }
            .listRowBackground(Noora.backgroundTertiary)
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .scrollContentBackground(.hidden)
        .background(Noora.backgroundPrimary)
        .sheet(item: $sheet) { $0.content }
        .navigationTitle("Organization Settings")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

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
        @Binding var addingProfile: Bool

        var body: some View {
            Form {
                Section {
                    NavigationLink {
                        Form {
                            AppPreferencesSections(client: client, updater: updater)
                            Section {
                                Link("Terms of Service", destination: URL(string: "https://tuist.dev/terms")!)
                                Link("Privacy Policy", destination: URL(string: "https://tuist.dev/privacy")!)
                                Link("Get help", destination: URL(string: "mailto:contact@tuist.dev")!)
                            }
                        }
                        .navigationTitle("App")
                    } label: { Label("App", systemImage: "app.badge") }
                        .accessibilityIdentifier("settings-app")
                } footer: { Text("Preferences for this device.") }

                Section {
                    NavigationLink {
                        accounts
                    } label: { Label("Account", systemImage: "person.crop.circle") }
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
                            ProfileView(client: client, updater: updater, addingProfile: $addingProfile)
                                .environment(\.settingsProfileID, profile.id)
                                .id(profile.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: profile.email ?? profile.handle ?? profile.server)
                                Text(verbatim: profile.server).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("Add Account…", systemImage: "person.badge.plus") { addingProfile = true }
                }
            }
            .navigationTitle("Account")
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

/// The shipping app's Profile page (`app/Sources/TuistProfile/ProfileView.swift`).
/// Switching accounts and adding profiles live in the account menu: Profile's
/// navigation bar on iOS and the sidebar footer on macOS.
struct ProfileView: View {
    let client: AppClient
    let updater: PreviewUpdater
    @Environment(\.settingsProfileID) private var profileID
    @Binding var addingProfile: Bool
    @State private var confirmingDelete = false
    @State private var sheet: SettingsSheet?

    var body: some View {
        Form {
            // Group passes the theme's row surface to every section.
            Group { sections }.listRowBackground(Noora.backgroundTertiary)
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        // Grouped rows on the theme's surfaces, like the Threads list.
        .scrollContentBackground(.hidden)
        .background(Noora.backgroundPrimary)
        .sheet(item: $sheet) { $0.content }
        #if os(macOS)
            .navigationTitle("Your Account")
        #else
            .navigationTitle("Account")
        #endif
            .alert("Delete Account", isPresented: $confirmingDelete) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    Task {
                        do { _ = try await client.call("delete_account", profileID: profileID) }
                        catch { client.error = error.localizedDescription }
                    }
                }
            } message: {
                Text("Are you sure you want to delete your account? This action cannot be undone.")
            }
    }

    @ViewBuilder private var sections: some View {
        if let account = profileID == nil ? client.view.active : client.view.profiles.first(where: { $0.id == profileID }) {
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
                    Label(
                        "Your session has expired. Sign in again to keep using this profile.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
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

        #if os(macOS)
            Section {
                Link(destination: URL(string: "https://tuist.dev/terms")!) { ExternalLinkLabel(title: "Terms of Service") }
                Link(destination: URL(string: "https://tuist.dev/privacy")!) { ExternalLinkLabel(title: "Privacy Policy") }
            }

            Section {
                Link(destination: URL(string: "mailto:contact@tuist.dev")!) { ExternalLinkLabel(title: "Get help") }
            }
        #endif

        #if os(macOS)
            // System Settings puts account actions in trailing push buttons.
            Section {
                HStack {
                    Button("Add Account…") { addingProfile = true }
                    Button("Delete Account…", role: .destructive) { confirmingDelete = true }
                    Spacer()
                    Button("Sign Out") { Task { await PushNotifications.shared.signOut(profileID: profileID) } }
                }
            }
        #else
            Section {
                Button("Sign out") { Task { await PushNotifications.shared.signOut(profileID: profileID) } }
                    .frame(maxWidth: .infinity)
            }

            Section {
                Button("Delete account", role: .destructive) { confirmingDelete = true }
                    .frame(maxWidth: .infinity)
            }
        #endif
    }
}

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
                Button("Retry") { reload += 1 }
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
        content.alert("Something went wrong", isPresented: Binding(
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
        Section {
            ThemePicker()
        } footer: {
            Text("Tuist follows the system appearance. Other themes have their own.")
        }
        if client.view.active != nil, PushNotifications.environment != nil {
            NotificationsSection(client: client)
        }
        Section {
            // Previews share one version; the build number tells them apart.
            LabeledContent("App version", value: "\(Self.version) (\(Self.build))")
            PreviewUpdateRow(updater: updater)
        }
    }
}

/// Collections and Releases: what the person operates, apart from their Profile.
private struct OpsView: View {
    let client: AppClient

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    CollectionsView(client: client)
                } label: {
                    Label("Collections", systemImage: "rectangle.stack")
                }
                NavigationLink {
                    ReleasesView(client: client)
                } label: {
                    Label("Releases", systemImage: "shippingbox")
                }
            }
            .listRowBackground(Noora.backgroundTertiary)
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .scrollContentBackground(.hidden)
        .background(Noora.backgroundPrimary)
        .navigationTitle("Ops")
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

private struct ExternalLinkLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        LabeledContent {
            Image(systemName: "arrow.up.forward").foregroundStyle(.tertiary)
        } label: {
            Text(title).foregroundStyle(.primary)
        }
    }
}
