import SwiftUI

struct AppThread: Decodable, Identifiable {
    let id: String
    let title: String?
    let goal: String?
    let repository: String?
    /// `queued`, `running`, `completed`, `failed`, `outcome_unknown` or nil, decided by the Rust core.
    let state: String?
    /// `in_progress`, `recent`, `snoozed` or `archived`, decided by the Rust core.
    let section: String
    /// Set while the person snoozed it, decided by the Rust core.
    var snooze: AppSnooze?

    var working: Bool {
        state == "queued" || state == "running"
    }
}

private struct Freshness: Decodable {
    /// `live`, `cached`, `queued` or `never_loaded`, decided by the Rust core.
    let state: String
}

private struct ThreadPage: Decodable {
    let freshness: Freshness?
    let available: Bool
    /// Why threads are unavailable: `disabled`, or `sign_in_required` (the session predates Luft's first-party client).
    let reason: String?
    let threads: [AppThread]
    let next_cursor: String?
}

extension AppClient {
    /// Opens Start conversation through the core's `/threads/new` route.
    func startConversation() {
        Task {
            // A request the sheet never showed leaves `compose` set; navigating to it again
            // would not change it, so leave it first.
            if view.navigation.compose != nil {
                await perform("navigation_back")
            }
            await perform("navigate", ["url": "/threads/new"])
        }
    }
}

/// The threads inbox: Active and Archived, with running threads first and
/// snoozed ones last, out of the way until they matter again.
struct ThreadsView: View {
    let client: AppClient
    /// Start conversation, presented by `AppWorkspace`.
    @Binding var starting: Bool
    /// The inbox, owned by `AppWorkspace` so it outlives this view: switching
    /// tabs shows it as it was instead of an empty list and a spinner.
    let inbox: ThreadInbox
    /// The Mac's open thread: the list is the middle column of a split view, as in Mail.
    var selection: Binding<String?> = .constant(nil)
    /// Native iOS search, also opened by the workspace's keyboard shortcut.
    var searchPresented: Binding<Bool> = .constant(false)
    /// The containing split view has room to keep its detail visible.
    var persistentSelection = false
    /// Reveals the selected destination in the adaptive split view.
    var open: (WorkspaceRoute) -> Void = { _ in }
    #if os(iOS)
        var drawerSettings: (() -> Void)?
        var drawerNewConversation: (() -> Void)?
        @FocusState private var searchFocused: Bool
    #endif
    @State private var showingArchived = false
    #if os(iOS)
        @State private var query = ""
        @State private var searchResults: [PaletteItem]?
        @State private var searchError: String?
    #endif

    private var threads: [AppThread] {
        inbox.threads
    }

    private var nextCursor: String? {
        inbox.nextCursor
    }

    private var loaded: Bool {
        inbox.loaded
    }

    private var available: Bool {
        inbox.available
    }

    private var signInRequired: Bool {
        inbox.signInRequired
    }

    private var loading: Task<Void, Never>? {
        inbox.loading
    }

    private var error: String? {
        inbox.error
    }

    @State private var snoozeChoices = SnoozeChoices()
    /// The thread whose snooze choices show, after a swipe.
    @State private var snoozing: AppThread?
    /// The thread a custom time is being picked for.
    @State private var customSnooze: AppThread?
    /// The thread waiting for the person to confirm archiving it.
    @State private var archiving: AppThread?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var iconWidth = 20.0

    var body: some View {
        Group {
            #if os(iOS)
                searchLayout
            #else
                list.listStyle(.sidebar)
            #endif
        }
        #if os(macOS)
            .scrollContentBackground(.hidden)
            .background(Noora.backgroundPrimary)
        #endif
        #if os(macOS)
        // The list holds only threads here, so the state centers in the column.
        .overlay { placeholder }
        #endif
        #if os(iOS)
        .task(id: query) {
            guard searchPresented.wrappedValue else { return }
            await search()
        }
        .task(id: searchPresented.wrappedValue) {
            guard searchPresented.wrappedValue else { return }
            await search()
            _ = try? await client.call("lounges")
            await search()
        }
        #else
        .navigationTitle(showingArchived ? Text("Archived Threads") : Text("Threads"))
        .toolbar {
            if available {
                ToolbarItem(placement: .primaryAction) { archivePicker }
                ToolbarItem(placement: .primaryAction) {
                    Button("Start conversation", systemImage: "square.and.pencil") { startConversation() }
                        .keyboardShortcut("n", modifiers: .command)
                        .help("Start conversation")
                }
            }
        }
        #endif
        .refreshable { await reload() }
        .task { await snoozeChoices.follow(client) }
        // Dialog buttons take the presenting view's tint; the choices read as plain text.
        .background {
            Color.clear.confirmationDialog(
                "Snooze", isPresented: Binding(get: { snoozing != nil }, set: {
                    if !$0 {
                        snoozing = nil
                    }
                }),
                titleVisibility: .visible, presenting: snoozing
            ) { thread in
                SnoozeButtons(
                    choices: snoozeChoices,
                    working: thread.working,
                    snoozed: thread.snooze != nil,
                    inline: true,
                    snooze: { snooze(thread, until: $0) },
                    custom: { customSnooze = thread }
                )
            } message: { thread in
                Text(verbatim: thread.title ?? thread.goal ?? "")
            }
            .tint(Noora.labelPrimary)
        }
        .sheet(item: $customSnooze) { thread in
            CustomSnoozeView { snooze(thread, until: $0) }
        }
        .alert(
            "Archive Thread?", isPresented: Binding(get: { archiving != nil }, set: {
                if !$0 {
                    archiving = nil
                }
            }),
            presenting: archiving
        ) { thread in
            Button("Cancel", role: .cancel) {}
            Button("Archive", role: .destructive) { archive(thread) }
        } message: { thread in
            Text(thread.working
                ? "Its run stops. You can find it under Archived."
                : "You can find it under Archived.")
        }
        .task(id: InboxFollowKey(
            profile: client.view.active_profile_id,
            active: scenePhase == .active,
            followable: available && !signInRequired
        )) {
            // Render what's on the device first, then bring it up to date. Coming back
            // to the tab or the app keeps what it showed and only refreshes it.
            guard scenePhase == .active else { return }
            // Background refresh may have updated the store while this view stayed alive.
            await inbox.fetch(client, operation: "cached_threads", cursor: nil)
            await reload()
            // Then follow the inbox while the app is in front: a thread that starts working,
            // answers or finishes changes its row and section without a pull to refresh.
            // Where threads are off or need a new sign-in, there is nothing to follow.
            guard scenePhase == .active, available, !signInRequired else { return }
            // This task is cancelled on leaving the inbox; an in-flight GET may
            // finish warming SQLite, but never holds up navigation or local reads.
            let prefetch = Task { await client.prefetchThreads() }
            defer { prefetch.cancel() }
            // The server starts the Live Activity for work that begins meanwhile, so these
            // refreshes leave it alone: one the person dismissed stays dismissed.
            await client.live("inbox") { await inbox.reload(client, announce: false) }
        }
        // The core opens Start conversation (`navigation.compose`) and closes it on any other navigation.
        .onChange(of: client.view.navigation.compose, initial: true) { previous, compose in
            showStartConversation()
            // Closing it, after starting a thread or not, can change the inbox.
            if previous != nil, compose == nil {
                Task { await reload() }
            }
        }
        .onChange(of: available) { _, _ in showStartConversation() }
        // Signing in again keeps the profile's ID, so reload once the browser closes.
        .onChange(of: client.signingIn) { _, signingIn in
            if !signingIn, signInRequired {
                Task { await reload() }
            }
        }
    }

    #if os(iOS)
        @ViewBuilder private var searchLayout: some View {
            if let drawerSettings {
                list
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .overlay {
                        if emptyDrawerSearch {
                            ContentUnavailableView("Search workspace", systemImage: "magnifyingglass")
                                .allowsHitTesting(false)
                        }
                    }
                    .bottomGlassBar {
                        Group {
                            if #available(iOS 26, *) {
                                GlassEffectContainer(spacing: 8) { drawerControls(settings: drawerSettings) }
                            } else {
                                drawerControls(settings: drawerSettings)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: searchFocused) { _, focused in
                        if focused { searchPresented.wrappedValue = true }
                    }
                    .onChange(of: searchPresented.wrappedValue) { _, presented in
                        searchFocused = presented
                        if !presented { query = "" }
                    }
            } else {
                list
                    .listStyle(.sidebar)
                    .searchable(
                        text: $query, isPresented: searchPresented,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search")
                    )
            }
        }

        private func drawerControls(settings: @escaping () -> Void) -> some View {
            HStack(spacing: 8) {
                Button(action: settings) {
                    Label("Settings", systemImage: "gearshape")
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .interactiveGlass(in: Circle())
                .accessibilityIdentifier("settings")
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Search", text: $query)
                        .focused($searchFocused)
                        .accessibilityLabel("Search")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if searchPresented.wrappedValue {
                        Button { searchPresented.wrappedValue = false } label: {
                            Label("Cancel", systemImage: "xmark")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, searchPresented.wrappedValue ? 0 : 14)
                .frame(minHeight: 44)
                .glass(in: Capsule())
                if available, let drawerNewConversation {
                    Button(action: drawerNewConversation) {
                        Label("New conversation", systemImage: "square.and.pencil")
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .interactiveGlass(in: Circle())
                    .keyboardShortcut("n", modifiers: .command)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
        }

        private var emptyDrawerSearch: Bool {
            drawerSettings != nil && searchPresented.wrappedValue && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    #endif

    private var list: some View {
        #if os(macOS)
            List(selection: selection) { rows }
        #else
            // Only a persistent, two-column sidebar needs to mark the visible detail.
            // On iPhone these rows are push actions, not a saved selection.
            List(selection: persistentSelection ? Binding<WorkspaceRoute?>(
                get: {
                    if client.view.navigation.tab == .threads, let id = client.view.navigation.thread_id {
                        return .thread(id)
                    }
                    return .list(client.view.navigation.tab)
                },
                set: {
                    if let route = $0 {
                        open(route)
                    }
                }
            ) : nil) {
                if emptyDrawerSearch {
                    EmptyView()
                } else if searchPresented.wrappedValue || !query.isEmpty {
                    searchRows
                } else {
                    rows
                }
            }
        #endif
    }

    @ViewBuilder private var rows: some View {
        #if os(iOS)
            // Top-level destinations precede the account's conversation history.
            Section("Workspace") {
                sidebarLink("Home", systemImage: "house", to: .list(.home))
                sidebarLink("Lounges", systemImage: "number", to: .list(.lounges))
                sidebarLink("DMs", systemImage: "bubble.left.and.text.bubble.right", to: .list(.dms))
                sidebarLink("Ops", systemImage: "square.stack.3d.up", to: .list(.ops))
            }
            threadRows
            #if targetEnvironment(simulator)
                if SettingsNavigationPreview.requested {
                    Text("Simulated settings — no account or connection")
                        .font(.caption).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            #endif
        #else
            threadRows
        #endif
    }

    @ViewBuilder private var threadRows: some View {
        #if os(iOS)
            if visible.isEmpty {
                Section { placeholder } header: { threadsHeader }
            }
        #endif
        if let error {
            Section {
                Text(verbatim: error).foregroundStyle(.secondary)
                Button("Try again") { Task { await reload() } }
            }
        }
        if !showingArchived {
            let inProgress = visible.filter { $0.section == "in_progress" }
            let recent = visible.filter { $0.section == "recent" }
            section("In progress", inProgress, first: true)
            section("Recent", recent, first: inProgress.isEmpty)
            // Out of the way, still a scroll away.
            section("Snoozed", visible.filter { $0.section == "snoozed" }, first: inProgress.isEmpty && recent.isEmpty)
        } else {
            section("Archived", visible, first: true)
        }
        if nextCursor != nil {
            Button("Load more threads") { Task { await loadMore() } }.disabled(loading != nil)
        }
    }

    /// Loading, empty and unavailable states, in place of the threads.
    @ViewBuilder private var placeholder: some View {
        if error == nil {
            if !loaded {
                ProgressView()
            } else if signInRequired {
                ContentUnavailableView {
                    Label("Sign in again to use threads", systemImage: "person.badge.key")
                } description: {
                    Text("Your session is from an earlier version of Luft.")
                } actions: {
                    if let server = client.view.active?.server {
                        Button("Sign In Again") { Task { await client.signIn(server: server, provider: "tuist") } }
                            .buttonStyle(.borderedProminent)
                            .disabled(client.signingIn)
                    }
                }
            } else if !available {
                ContentUnavailableView(
                    "Threads aren't available yet",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Threads aren't enabled for this account or server.")
                )
            } else if visible.isEmpty, nextCursor == nil {
                if showingArchived {
                    ContentUnavailableView(
                        "All clear, nothing archived",
                        systemImage: "archivebox",
                        description: Text("Archived threads will live here. You can come back to them anytime.")
                    )
                } else {
                    ContentUnavailableView {
                        Label("Big things start here", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Ask a question, explore an idea, or solve a problem with Tuist.")
                    } actions: {
                        Button("Start conversation") { startConversation() }.prominentGlassButtonStyle()
                    }
                }
            }
        }
    }

    private func startConversation() {
        client.startConversation()
    }

    /// Shows Start conversation while the core asks for it. When threads are unavailable,
    /// a request (say, from a shortcut) can't be shown, so it leaves the route instead of keeping it.
    private func showStartConversation() {
        guard client.view.navigation.compose != nil else {
            starting = false
            return
        }
        if available {
            starting = true
        } else {
            starting = false
            Task { await client.perform("navigation_back") }
        }
    }

    #if os(iOS)
        @ViewBuilder private var searchRows: some View {
            if let searchError {
                Text(verbatim: searchError).foregroundStyle(.secondary)
                Button("Try again") { Task { await search() } }
            } else if let searchResults {
                if searchResults.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(searchResults, id: \.url) { item in
                        // Keep the query and results so Back restores the search context.
                        Button {
                            if item.id == "new_conversation" {
                                client.startConversation()
                            } else {
                                Task { await client.perform("navigate", ["url": item.url]) }
                            }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: item.title ?? String(localized: "Untitled"))
                                        .foregroundStyle(.primary)
                                    Text(item.kindLabel).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: item.icon) }
                        }
                        .badge(item.unread ?? 0)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }

        private func search() async {
            let query = query
            searchResults = nil
            searchError = nil
            guard !emptyDrawerSearch else { return }
            do {
                let results = try await client.searchWorkspace(query)
                guard !Task.isCancelled, searchPresented.wrappedValue, query == self.query else { return }
                searchResults = results
            } catch {
                guard !Task.isCancelled, searchPresented.wrappedValue, query == self.query else { return }
                searchError = error.localizedDescription
            }
        }

        private func sidebarLink(_ title: LocalizedStringKey, systemImage: String, to route: WorkspaceRoute) -> some View {
            let selected = drawerSettings != nil && route == .list(client.view.navigation.tab)
            return Button { open(route) } label: {
                Label(title, systemImage: systemImage)
            }
            .listRowBackground(selected ? Color.primary.opacity(0.08) : Color.clear)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .tag(route)
        }

        private var threadsHeader: some View {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading))
                : AnyLayout(HStackLayout())
            return layout {
                Text("Threads")
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }
                if available {
                    archivePicker
                }
            }
        }

    #endif

    @ViewBuilder private var archivePicker: some View {
        #if os(iOS)
            Menu {
                Picker("Threads", selection: $showingArchived) {
                    Text("Active").tag(false)
                    Text("Archived").tag(true)
                }
            } label: {
                Label(showingArchived ? "Archived" : "Active", systemImage: "line.3.horizontal.decrease")
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Filter threads")
            .accessibilityValue(showingArchived ? Text("Archived") : Text("Active"))
            .accessibilityIdentifier("thread-filter")
        #else
            Menu {
                Picker("Show threads", selection: $showingArchived) {
                    Text("Unarchived").tag(false)
                    Text("Archived").tag(true)
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter threads", systemImage: "line.3.horizontal.decrease")
            }
            .help(showingArchived ? Text("Showing archived threads") : Text("Showing unarchived threads"))
            .accessibilityLabel("Filter threads")
            .accessibilityValue(showingArchived ? Text("Archived") : Text("Unarchived"))
            .accessibilityIdentifier("thread-filter")
        #endif
    }

    private var visible: [AppThread] {
        threads.filter { ($0.section == "archived") == showingArchived }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ values: [AppThread], first: Bool) -> some View {
        if !values.isEmpty {
            #if os(iOS)
                Section {
                    ForEach(values) { thread in
                        snoozable(thread) {
                            let selected = drawerSettings != nil && client.view.navigation.thread_id == thread.id
                            Button { open(.thread(thread.id)) } label: { row(thread) }
                                .listRowBackground(selected ? Color.primary.opacity(0.08) : Color.clear)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .tag(WorkspaceRoute.thread(thread.id))
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 8) {
                        if first {
                            threadsHeader
                        }
                        Text(title).font(.caption).fontWeight(.regular)
                    }
                }
            #else
                Section(title) {
                    ForEach(values) { thread in
                        snoozable(thread) {
                            // A list of conversations, as in Mail, not a data table: no row fills
                            // or rules, only the system's selection.
                            row(thread)
                                .tag(thread.id)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
                .listSectionSeparator(.hidden)
            #endif
        }
    }

    /// A thread's row, snoozed or woken with a swipe or from its context menu,
    /// where it can also be archived once the person confirms, or restored.
    private func snoozable(_ thread: AppThread, @ViewBuilder _ row: () -> some View) -> some View {
        row()
            .swipeActions(edge: .leading) { snoozeAction(thread) }
            .contextMenu {
                if thread.section != "archived" {
                    Menu("Snooze", systemImage: "moon.zzz") {
                        SnoozeButtons(
                            choices: snoozeChoices,
                            working: thread.working,
                            snoozed: thread.snooze != nil,
                            snooze: { snooze(thread, until: $0) },
                            custom: { customSnooze = thread }
                        )
                    }
                    Divider()
                    Button("Archive", systemImage: "archivebox", role: .destructive) { archiving = thread }
                } else {
                    Button("Restore", systemImage: "tray.and.arrow.up") { archive(thread, archived: false) }
                }
            }
    }

    @ViewBuilder private func snoozeAction(_ thread: AppThread) -> some View {
        if thread.snooze != nil {
            Button("Wake", systemImage: "sun.max") { snooze(thread, until: nil) }.tint(.orange)
        } else if thread.section != "archived" {
            Button("Snooze", systemImage: "moon.zzz") { snoozing = thread }.tint(.indigo)
        }
    }

    /// Snoozes or wakes a thread, then shows the inbox as the core sorts it now.
    private func snooze(_ thread: AppThread, until: String?) {
        Task {
            do {
                _ = try await client.snooze(thread.id, until: until)
                await reload()
            } catch {
                client.error = error.localizedDescription
            }
        }
    }

    /// Archives or restores a thread, then shows the inbox as the core sorts it now.
    private func archive(_ thread: AppThread, archived: Bool = true) {
        Task {
            do {
                _ = try await client.conversation("archive_thread", ["id": thread.id, "archived": archived])
                await reload()
            } catch {
                client.error = error.localizedDescription
            }
        }
    }

    private func row(_ thread: AppThread) -> some View {
        let detail = [thread.repository, thread.snooze?.label ?? statusLabel(thread.state)]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        return HStack(alignment: .center, spacing: 12) {
            Group {
                if thread.working, thread.section == "in_progress" {
                    WorkingIndicator()
                        .frame(width: iconWidth, height: 22)
                } else {
                    Image(systemName: thread.section == "archived" ? "archivebox"
                        : thread.section == "snoozed" ? "moon.zzz" : "bubble.left")
                    #if os(iOS)
                        .foregroundStyle(.secondary)
                    #endif
                        .frame(width: iconWidth)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: thread.title ?? thread.goal ?? "").font(.body.weight(.medium))
                // Titles wrap at accessibility sizes instead of hiding behind an ellipsis.
                #if os(iOS)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                #else
                    .lineLimit(2)
                #endif
                #if os(iOS)
                .foregroundStyle(.primary)
                #endif
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        // The Mac's middle column leaves more room for conversation previews.
        #if os(macOS)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        #else
        .padding(.vertical, 2)
        #endif
    }

    private func statusLabel(_ state: String?) -> String? {
        switch state {
        case "queued": String(localized: "Queued")
        case "running": String(localized: "Running")
        case "completed": String(localized: "Ready to review")
        case "failed": String(localized: "Needs attention")
        case "workspace_unavailable": String(localized: "Workspace unavailable")
        case "resuming_workspace": String(localized: "Resuming workspace")
        case "outcome_unknown": String(localized: "Outcome unknown")
        default: nil
        }
    }

    private func reload() async {
        await inbox.reload(client)
    }

    private func loadMore() async {
        await inbox.loadMore(client)
    }
}

/// What restarts the inbox's loading and following: another profile, the app coming to the
/// front or leaving it, and threads becoming available.
private struct InboxFollowKey: Equatable {
    let profile: String?
    let active: Bool
    let followable: Bool
}

/// The selected account's threads, for `ThreadsView`. One per signed-in generation.
@MainActor @Observable
final class ThreadInbox {
    private(set) var threads: [AppThread] = []
    private(set) var nextCursor: String?
    private(set) var loaded = false
    private(set) var available = true
    private(set) var signInRequired = false
    private(set) var loading: Task<Void, Never>?
    var error: String?

    /// Refreshes the list; the core keeps the pages loaded after the first. A refresh
    /// supersedes a load in flight rather than being dropped. `announce` starts the
    /// Live Activity when a thread is working.
    func reload(_ client: AppClient, announce: Bool = true) async {
        loading?.cancel()
        await run(client, cursor: nil, announce: announce)
    }

    func loadMore(_ client: AppClient) async {
        guard loading == nil, let cursor = nextCursor else { return }
        await run(client, cursor: cursor, announce: true)
    }

    private func run(_ client: AppClient, cursor: String?, announce: Bool) async {
        let task = Task { await fetch(client, operation: "threads", cursor: cursor, announce: announce) }
        loading = task
        await task.value
        if loading == task {
            loading = nil
        }
    }

    func fetch(_ client: AppClient, operation: String, cursor: String?, announce: Bool = true) async {
        let generation = client.view.generation
        do {
            let data = try await client.call(operation, cursor.map { ["cursor": $0] } ?? [:])
            let page = try JSONDecoder().decode(ThreadPage.self, from: JSONSerialization.data(withJSONObject: data))
            // A newer load, or another account, owns the list now.
            guard !Task.isCancelled, generation == client.view.generation else { return }
            // The core returns the whole stored inbox, with queued threads, for every page.
            threads = page.threads
            nextCursor = page.next_cursor
            available = page.available
            signInRequired = page.reason == "sign_in_required"
            error = nil
            // An inbox never loaded on this device isn't empty, only unknown yet.
            if page.freshness?.state != "never_loaded" {
                loaded = true
            }
            // Only what the server just said: a cached inbox can show threads that finished since.
            if announce, operation == "threads", page.freshness?.state == "live",
               page.threads.contains(where: { $0.section == "in_progress" })
            {
                ThreadLiveActivity.shared.threadsWorking()
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            loaded = true
        }
    }
}
