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
    /// The open thread: the list is the middle column of a split view, as in Mail.
    /// Collapsed on iPhone, picking a row pushes the thread.
    var selection: Binding<String?> = .constant(nil)
    @State private var showingArchived = false
    /// The IDs the search field matched, or nil when it's empty.
    @State private var matches: Set<String>?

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
    /// The working thread waiting for the person to confirm stopping and archiving it.
    @State private var archiving: AppThread?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @ScaledMetric(relativeTo: .body) private var iconWidth = 20.0

    var body: some View {
        List(selection: selection) { threadRows }
        #if os(macOS)
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Noora.backgroundPrimary)
        #else
        .listStyle(.plain)
        #endif
        // The list holds only threads, so the state centers in the column.
        .overlay { placeholder }
        .navigationTitle(showingArchived ? Text("Archived Threads") : Text("Threads"))
        .toolbar {
            if available {
                #if os(macOS)
                    ToolbarItem(placement: .primaryAction) { archivePicker }
                    ToolbarItem(placement: .primaryAction) { newThreadButton }
                #else
                    ToolbarItem(placement: .topBarTrailing) { archivePicker }
                    if horizontalSizeClass == .compact {
                        // Compose sits at the bottom on iPhone, as in Mail and Notes.
                        ToolbarItemGroup(placement: .bottomBar) {
                            Spacer()
                            newThreadButton
                        }
                    } else {
                        ToolbarItem(placement: .primaryAction) { newThreadButton }
                    }
                #endif
            }
        }
        // File ▸ New Thread (⌘N) in the menu bar, the only place with the shortcut.
        .focusedSceneValue(\.compose, available && !signInRequired
            ? ComposeAction(title: "New Thread") { startConversation() } : nil)
        // View ▸ Show Archived Threads.
        .focusedSceneValue(\.showArchivedThreads, available ? $showingArchived : nil)
        .refreshable { await reload() }
        .listSearch(client, kind: "thread", matches: $matches)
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
        // Archiving is undone by Restore, so only a thread whose run it stops asks first.
        .alert(
            "Stop and Archive?", isPresented: Binding(get: { archiving != nil }, set: {
                if !$0 {
                    archiving = nil
                }
            }),
            presenting: archiving
        ) { thread in
            Button("Cancel", role: .cancel) {}
            Button("Stop and Archive") { archive(thread) }
        } message: { _ in
            Text("This thread is still working. Archiving it stops its run. You can find it under Archived.")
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

    private var newThreadButton: some View {
        Button("New Thread", systemImage: "square.and.pencil") { startConversation() }
            .help("New Thread")
    }

    @ViewBuilder private var threadRows: some View {
        if let error {
            Section {
                Text(verbatim: error).foregroundStyle(.secondary)
                Button("Try Again") { Task { await reload() } }
            }
        }
        if !showingArchived {
            let inProgress = visible.filter { $0.section == "in_progress" }
            let recent = visible.filter { $0.section == "recent" }
            section("In Progress", inProgress)
            section("Recent", recent)
            // Out of the way, still a scroll away.
            section("Snoozed", visible.filter { $0.section == "snoozed" })
        } else {
            section("Archived", visible)
        }
        if nextCursor != nil {
            Button("Load More Threads") { Task { await loadMore() } }.disabled(loading != nil)
        }
    }

    /// Loading, empty and unavailable states, in place of the threads.
    @ViewBuilder private var placeholder: some View {
        if error == nil {
            if !loaded {
                ProgressView()
            } else if signInRequired {
                ContentUnavailableView {
                    Label("Sign In Again to Use Threads", systemImage: "person.badge.key")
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
                    "Threads Aren’t Available Yet",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Threads aren't enabled for this account or server.")
                )
            } else if visible.isEmpty, nextCursor == nil {
                if showingArchived {
                    ContentUnavailableView(
                        "No Archived Threads",
                        systemImage: "archivebox",
                        description: Text("Archived threads will live here. You can come back to them anytime.")
                    )
                } else {
                    ContentUnavailableView {
                        Label("Big Things Start Here", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Ask a question, explore an idea, or solve a problem with Tuist.")
                    } actions: {
                        Button("New Thread") { startConversation() }.prominentGlassButtonStyle()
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

    @ViewBuilder private var archivePicker: some View {
        Menu {
            Picker("Show Threads", selection: $showingArchived) {
                Text("Active").tag(false)
                Text("Archived").tag(true)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Filter Threads", systemImage: showingArchived
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help(showingArchived ? Text("Showing archived threads") : Text("Showing active threads"))
        .accessibilityLabel("Filter Threads")
        .accessibilityValue(showingArchived ? Text("Archived") : Text("Active"))
        .accessibilityIdentifier("thread-filter")
    }

    private var visible: [AppThread] {
        threads.filter { ($0.section == "archived") == showingArchived && matches?.contains($0.id) != false }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ values: [AppThread]) -> some View {
        if !values.isEmpty {
            Section(title) {
                ForEach(values) { thread in
                    snoozable(thread) {
                        #if os(macOS)
                            // A list of conversations, as in Mail, not a data table: no row fills
                            // or rules, only the system's selection.
                            row(thread)
                                .tag(thread.id)
                                .listRowSeparator(.hidden)
                        #else
                            // The system's selection marks the open thread beside the list on iPad;
                            // on iPhone the row pushes it.
                            NavigationLink(value: thread.id) { row(thread) }
                        #endif
                    }
                }
            }
            #if os(macOS)
            .listSectionSeparator(.hidden)
            #endif
        }
    }

    /// A thread's row, snoozed or woken with a swipe or from its context menu,
    /// where it can also be archived or restored.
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
                    Button("Archive", systemImage: "archivebox") { requestArchive(thread) }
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

    /// Archives at once; Restore brings it back. Only stopping a working thread's run asks first.
    private func requestArchive(_ thread: AppThread) {
        if thread.working {
            archiving = thread
        } else {
            archive(thread)
        }
    }

    /// Snoozes or wakes a thread, then shows the inbox as the core sorts it now.
    /// A failure shows in the list, with Try Again, instead of an alert.
    private func snooze(_ thread: AppThread, until: String?) {
        Task {
            do {
                _ = try await client.snooze(thread.id, until: until)
                await reload()
            } catch {
                inbox.error = error.localizedDescription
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
                inbox.error = error.localizedDescription
            }
        }
    }

    private func row(_ thread: AppThread) -> some View {
        // A working thread always says so, even before the core reports its state.
        let status = thread.snooze?.label ?? statusLabel(thread.state)
            ?? (thread.working ? String(localized: "Running") : nil)
        let detail = [thread.repository, status]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        #if os(macOS)
            let alignment = VerticalAlignment.firstTextBaseline
        #else
            let alignment = VerticalAlignment.center
        #endif
        return HStack(alignment: alignment, spacing: 12) {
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
            #if os(macOS)
            // Centered on the title's line, as Mail's status icons are, whatever the row's height.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            #endif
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
