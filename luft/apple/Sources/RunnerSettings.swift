#if os(macOS)
    import AppKit
    import SwiftUI

    /// What `luft-runner status` and its other commands print.
    struct RunnerReport: Decodable, Equatable {
        struct Config: Decodable, Equatable {
            var name: String
            var folders: [String]
            var newProjectFolder: String
            var shareDisplay: Bool
            var allowTerminal: Bool
            var allowPortals: Bool
            var keepAwake: Bool
        }

        /// The server this runner connects to, when it has one.
        struct Link: Decodable, Equatable {
            var server: String
            var runnerId: String
        }

        struct Status: Decodable, Equatable {
            var activity: String
            var connection: String
            var server: String?
            var keepingAwake: Bool
            var screenRecording: Bool?
            var accessibility: Bool?
        }

        var installed: Bool
        var loaded: Bool
        var current: Bool
        var running: Bool
        var status: Status?
        var config: Config
        var connection: Link?
        var configError: String?
        var displaySupported: Bool
        var log: String
    }

    /// Drives the runner daemon bundled beside the app's executable. The daemon
    /// owns its configuration and service installation; this only runs its
    /// commands off the main thread and shows what they print.
    @MainActor @Observable
    final class RunnerController {
        private(set) var report: RunnerReport?
        var error: String?
        private(set) var busy = false

        nonisolated static let program = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("luft-runner")

        /// The pane's periodic refresh: it neither disables the pane nor
        /// replaces an error the person hasn't dismissed.
        func refresh() async {
            await run(["status"], quiet: true)
        }

        func reset() async {
            await run(["reset"])
        }

        func setEnabled(_ enabled: Bool) async {
            await run([enabled ? "install" : "uninstall"])
        }

        func set(_ key: String, _ value: String) async {
            await run(["set", key, value])
        }

        func set(_ key: String, _ value: Bool) async {
            await run(["set", key, value ? "true" : "false"])
        }

        func requestPermissions() async {
            await run(["request-permissions"])
        }

        /// Hands the runner its server and secret. The secret goes on stdin, so no
        /// other process sees it in an argument list; the daemon keeps it private.
        /// Returns whether the daemon now holds this runner's connection.
        func connect(server: String, runnerId: String, token: String) async -> Bool {
            await run(["connect", server, runnerId], input: Data((token + "\n").utf8))
            return report?.connection?.runnerId == runnerId
        }

        func disconnect() async {
            await run(["disconnect"])
        }

        private func run(_ arguments: [String], input: Data? = nil, quiet: Bool = false) async {
            guard let program = Self.program, FileManager.default.isExecutableFile(atPath: program.path) else {
                if !quiet {
                    error = String(localized: "This copy of Luft does not include the runner.")
                }
                return
            }
            if !quiet {
                busy = true
            }
            defer {
                if !quiet {
                    busy = false
                }
            }
            let output = await Task.detached { () -> Data? in
                let process = Process()
                process.executableURL = program
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                let stdin = Pipe()
                process.standardInput = input == nil ? FileHandle.nullDevice : stdin
                do { try process.run() } catch { return nil }
                if let input {
                    stdin.fileHandleForWriting.write(input)
                    try? stdin.fileHandleForWriting.close()
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return data
            }.value
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            // An unreadable config shows inline with Reset, not as an alert.
            if let output, let report = try? decoder.decode(RunnerReport.self, from: output) {
                self.report = report
            } else if quiet {
                return
            } else if let output, let failure = try? JSONDecoder().decode([String: String].self, from: output) {
                error = failure["error"]
            } else {
                error = String(localized: "The runner did not respond.")
            }
        }
    }

    /// Luft ▸ Settings…: toolbar panes, as in other Mac apps. Personal settings
    /// (Accounts) stay apart from those shared with an organization (Organizations).
    struct SettingsView: View {
        let client: AppClient
        let updater: PreviewUpdater
        @AppStorage("settings-pane") private var pane = "general"
        @State private var addingAccount = false

        private static let panes = ["general", "runner", "accounts", "organizations"]

        var body: some View {
            // Each pane has its content's size; the window resizes to it.
            TabView(selection: $pane) {
                Form { AppPreferencesSections(client: client, updater: updater) }
                    .formStyle(.grouped)
                    .frame(width: 520)
                    .fixedSize(horizontal: false, vertical: true)
                    .tabItem { Label("General", systemImage: "gearshape") }
                    .tag("general")
                RunnerSettingsView(client: client)
                    .frame(width: 620)
                    .frame(minHeight: 420, idealHeight: 640, maxHeight: .infinity)
                    .tabItem { Label("Runner", systemImage: "desktopcomputer") }
                    .tag("runner")
                AccountsSettingsView(client: client, addingAccount: $addingAccount)
                    .frame(width: 720, height: 500)
                    .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
                    .tag("accounts")
                OrganizationsSettingsView(client: client)
                    .frame(width: 720, height: 500)
                    .tabItem { Label("Organizations", systemImage: "building.2") }
                    .tag("organizations")
            }
            .navigationTitle(title)
            .tint(Color(nsColor: .controlAccentColor))
            .onAppear {
                // Earlier builds saved "app" and "account".
                switch pane {
                case "app": pane = "general"
                case "account": pane = "accounts"
                default:
                    if !Self.panes.contains(pane) {
                        pane = "general"
                    }
                }
            }
            .sheet(isPresented: $addingAccount) {
                // A Mac sheet keeps Cancel at its bottom, without a navigation bar.
                LogInView(client: client)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { addingAccount = false }
                        }
                    }
                    .frame(width: 480, height: 640)
                    .onDisappear { Task { await client.cancelSignIn() } }
            }
            .task { await client.start() }
            .task(id: client.view.profiles.map(\.id)) {
                if !client.view.profiles.isEmpty {
                    _ = try? await client.call("organizations")
                }
            }
        }

        private var title: Text {
            switch pane {
            case "runner": Text("Runner")
            case "accounts": Text("Accounts")
            case "organizations": Text("Organizations")
            default: Text("General")
            }
        }
    }

    /// A list or table with the + and − buttons a Mac attaches to its bottom edge.
    struct EditableListBox<Content: View>: View {
        let addLabel: LocalizedStringKey
        let add: () -> Void
        let removeLabel: LocalizedStringKey
        let canRemove: Bool
        let remove: () -> Void
        @ViewBuilder let content: Content

        var body: some View {
            VStack(spacing: 0) {
                content
                Divider()
                HStack(spacing: 0) {
                    Button(action: add) {
                        Image(systemName: "plus").frame(width: 24, height: 22).contentShape(Rectangle())
                    }
                    .help(Text(addLabel))
                    .accessibilityLabel(Text(addLabel))
                    Divider().frame(height: 14)
                    Button(action: remove) {
                        Image(systemName: "minus").frame(width: 24, height: 22).contentShape(Rectangle())
                    }
                    .disabled(!canRemove)
                    .help(Text(removeLabel))
                    .accessibilityLabel(Text(removeLabel))
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
        }
    }

    struct AccountsSettingsView: View {
        let client: AppClient
        @Binding var addingAccount: Bool
        @State private var selectedID: String?
        @State private var signingOut = false

        private var selected: AppProfile? {
            client.view.profiles.first { $0.id == selectedID } ?? client.view.active ?? client.view.profiles.first
        }

        var body: some View {
            if let selected {
                HStack(alignment: .top, spacing: 20) {
                    EditableListBox(
                        addLabel: "Add Account…", add: { addingAccount = true },
                        removeLabel: "Sign Out…", canRemove: true, remove: { signingOut = true }
                    ) {
                        List(selection: Binding<String?>(get: { selected.id }, set: { selectedID = $0 })) {
                            ForEach(client.view.profiles) { profile in
                                HStack(spacing: 8) {
                                    Image(systemName: "person.crop.circle")
                                        .font(.system(size: 26))
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: profile.handle ?? profile.email ?? profile.server)
                                        Text(verbatim: profile.email ?? profile.server)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                                .tag(profile.id)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Accounts")
                        .accessibilityIdentifier("settings-accounts")
                    }
                    .frame(width: 210)
                    AccountSettingsDetail(client: client, account: selected)
                        .environment(\.settingsProfileID, selected.id)
                        .id(selected.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(20)
                .alert("Sign Out of \(selected.displayName)?", isPresented: $signingOut) {
                    Button("Cancel", role: .cancel) {}
                    Button("Sign Out") {
                        Task { await PushNotifications.shared.signOut(profileID: selected.id) }
                    }
                } message: {
                    Text("You can sign in again anytime.")
                }
            } else {
                ContentUnavailableView {
                    Label("No Account", systemImage: "person.crop.circle")
                } description: {
                    Text("Add an account to configure your personal settings.")
                } actions: {
                    Button("Add Account…") { addingAccount = true }
                }
            }
        }
    }

    private extension AppProfile {
        /// "@handle", or the email or server of a profile without one.
        var displayName: String {
            handle.map { "@\($0)" } ?? email ?? server
        }
    }

    /// One account's settings in Mail's Accounts layout: a boxed tab view.
    private struct AccountSettingsDetail: View {
        let client: AppClient
        let account: AppProfile
        @State private var sheet: SettingsSheet?
        @State private var confirmingDelete = false

        var body: some View {
            // One grouped form with a section per area, as in System Settings, instead of
            // nested tabs: a Settings pane's own TabView already provides the top level.
            Form {
                information
                if account.rejected {
                    Section {
                        Text("Your session has expired. Sign in again to manage AI subscriptions and MCP servers.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    AISubscriptionsSection(client: client, sheet: $sheet)
                    ModelRoutingSection(client: client)
                    MCPServersSection(client: client, accountHandle: nil, sheet: $sheet)
                }
                Section {
                    LabeledContent("Threads") {
                        ActivityDetailsSetting(profileID: account.id).id(account.id)
                    }
                }
                // Last, after the settings, like account deletion in System Settings.
                Section {
                    HStack {
                        Spacer()
                        Button("Delete Account…", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .environment(\.settingsProfileID, account.id)
            .sheet(item: $sheet) { $0.content }
            .alert("Delete \(account.displayName)?", isPresented: $confirmingDelete) {
                Button("Cancel", role: .cancel) {}
                Button("Delete Account", role: .destructive) {
                    Task {
                        do { _ = try await client.call("delete_account", profileID: account.id) }
                        catch { client.error = error.localizedDescription }
                    }
                }
            } message: {
                Text(
                    "Tuist deletes the account with its projects and settings right away, and Luft signs it out of this Mac. This can’t be undone."
                )
            }
        }

        @ViewBuilder private var information: some View {
            Section("Account Information") {
                LabeledContent("Account", value: account.displayName)
                LabeledContent("Email", value: account.email ?? "")
                LabeledContent("Server", value: account.server)
                LabeledContent("Status") {
                    if account.rejected {
                        Label {
                            Text("Session Expired")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    } else {
                        Text("Signed In")
                    }
                }
                if account.rejected {
                    Button("Sign In Again") {
                        Task { await client.signIn(server: account.server, provider: "tuist") }
                    }
                    .disabled(client.signingIn)
                }
            }
            .textSelection(.enabled)
        }
    }

    /// Organization settings, grouped under the account each organization belongs to.
    struct OrganizationsSettingsView: View {
        let client: AppClient
        @State private var selectedID: String?
        @State private var sheet: SettingsSheet?

        private var groups: [(profile: AppProfile, organizations: [AppAccount])] {
            client.view.profiles.compactMap { profile in
                let organizations = client.view.accounts.filter { $0.profile_id == profile.id && !$0.personal }
                return organizations.isEmpty ? nil : (profile, organizations)
            }
        }

        private var selected: AppAccount? {
            let available = groups.flatMap(\.organizations).filter { !$0.rejected }
            return available.first { $0.id == selectedID }
                ?? available.first { $0.profile_id == client.view.active?.id }
                ?? available.first
        }

        var body: some View {
            if let selected {
                HStack(alignment: .top, spacing: 20) {
                    List(selection: Binding<String?>(get: { selected.id }, set: {
                        if let id = $0 {
                            selectedID = id
                        }
                    })) {
                        ForEach(groups, id: \.profile.id) { group in
                            Section {
                                ForEach(group.organizations) { organization in
                                    Label(organization.name, systemImage: "building.2")
                                        .tag(organization.id)
                                        .selectionDisabled(organization.rejected)
                                        .foregroundStyle(organization.rejected ? .secondary : .primary)
                                }
                            } header: {
                                Text(verbatim: group.profile.displayName)
                            }
                        }
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: false))
                    .accessibilityLabel("Organizations")
                    .accessibilityIdentifier("settings-organizations")
                    .frame(width: 210)
                    // Sections, not nested tabs, as in the Accounts pane.
                    Form {
                        Section("Saved Prompts") {
                            SavedPromptsView(client: client, accountHandle: selected.name, embedded: true)
                                .frame(height: 220)
                        }
                        MCPServersSection(client: client, accountHandle: selected.name, sheet: $sheet)
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .environment(\.settingsProfileID, selected.profile_id)
                    .id(selected.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(20)
                .sheet(item: $sheet) { $0.content }
            } else {
                ContentUnavailableView(
                    "No Organizations", systemImage: "building.2",
                    description: Text("Organizations from your signed-in accounts appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    struct RunnerSettingsView: View {
        let client: AppClient
        @State private var runner = RunnerController()
        @State private var connecting = false
        @State private var confirmingDisconnect = false
        @State private var name = ""
        @FocusState private var nameFocused: Bool

        var body: some View {
            ScrollViewReader { proxy in
                form
                    // Turning the runner on adds sections below; keep the
                    // toggle and its status in view rather than the end.
                    .onChange(of: runner.report?.installed) { previous, _ in
                        guard previous != nil else { return }
                        Task {
                            try? await Task.sleep(for: .milliseconds(50))
                            proxy.scrollTo("header", anchor: .top)
                        }
                    }
            }
        }

        private var form: some View {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "desktopcomputer")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Runner").font(.headline)
                            Text("Run threads on this Mac, and start and follow them from Luft on any of your devices.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .id("header")
                }

                if let report = runner.report {
                    service(report)
                    if let problem = report.configError {
                        Section {
                            LabeledContent {
                                Button("Reset Settings") { Task { await runner.reset() } }
                            } label: {
                                Label {
                                    Text("The runner’s settings can’t be read")
                                    Text(verbatim: problem)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                }
                            }
                        } footer: {
                            Text(
                                "Until they are fixed, the runner keeps the settings it last read, or shares nothing. Resetting shares only the projects folder, with everything else off."
                            )
                        }
                    }
                    if report.installed {
                        connection(report)
                        permissions(report.config, displaySupported: report.displaySupported)
                        folders(report.config)
                        if report.config.shareDisplay {
                            displayAccess(report)
                        }
                        Section("All Runners") {
                            Toggle(isOn: binding(report.config.keepAwake, "keep_awake")) {
                                Text("Keep This Mac Awake")
                                Text("While plugged in and the runner is on.")
                            }
                        }
                    }
                } else if runner.error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .formStyle(.grouped)
            .disabled(runner.busy)
            .alert(
                "Something Went Wrong",
                isPresented: Binding(get: { runner.error != nil }, set: {
                    if !$0 {
                        runner.error = nil
                    }
                })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: runner.error ?? "")
            }
            // The daemon writes a heartbeat every few seconds; follow it while the pane shows.
            .task {
                while !Task.isCancelled {
                    await runner.refresh()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            .onChange(of: runner.report?.config.name, initial: true) { _, value in name = value ?? "" }
        }

        private func binding(_ value: Bool, _ key: String) -> Binding<Bool> {
            Binding(get: { value }, set: { newValue in Task { await runner.set(key, newValue) } })
        }

        // MARK: Service

        private func service(_ report: RunnerReport) -> some View {
            Section {
                Toggle(isOn: Binding(
                    get: { report.installed },
                    set: { enabled in Task { await runner.setEnabled(enabled) } }
                )) {
                    Text("Run Threads on This Mac")
                    Text("Starts when you log in and keeps running when Luft is closed.")
                }
                if report.installed {
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Circle().fill(statusColor(report)).frame(width: 8, height: 8)
                            Text(statusText(report))
                        }
                    }
                    if !report.current {
                        LabeledContent {
                            Button("Use This Copy") { Task { await runner.setEnabled(true) } }
                        } label: {
                            Text("Installed from another copy of Luft")
                            Text("Use this copy so the runner updates with the app.")
                        }
                    }
                    LabeledContent("Runner Name") {
                        TextField("Runner Name", text: $name)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textFieldStyle(.plain)
                            .focused($nameFocused)
                            .onSubmit { saveName(report) }
                            // Like other Mac settings fields, leaving it saves it too.
                            .onChange(of: nameFocused) { _, focused in
                                if !focused {
                                    saveName(report)
                                }
                            }
                    }
                }
            }
        }

        // MARK: Connection

        /// Which account's threads run here. Registering creates the runner on
        /// the server for the active profile and hands its secret to the daemon.
        private func connection(_ report: RunnerReport) -> some View {
            Section("Connection") {
                if let link = report.connection {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Circle().fill(connectionColor(report)).frame(width: 8, height: 8)
                            Text(connectionText(report))
                        }
                    } label: {
                        Text("Tuist")
                        Text(verbatim: link.server)
                    }
                    if report.status?.connection == "unauthorized" {
                        LabeledContent {
                            Button("Connect Again") { Task { await connect(report) } }
                        } label: {
                            Text("Tuist no longer accepts this runner")
                            Text("It was removed, or its account lost access to threads.")
                        }
                    }
                    LabeledContent {
                        Button("Disconnect…") { confirmingDisconnect = true }
                            .confirmationDialog(
                                "Disconnect This Mac?",
                                isPresented: $confirmingDisconnect,
                                titleVisibility: .visible
                            ) {
                                Button("Disconnect", role: .destructive) { Task { await disconnect(link) } }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Threads stop running on this Mac until you connect it again.")
                            }
                    } label: {
                        Text("Disconnect This Mac")
                        Text("Tuist removes this runner. Its folders and settings stay on this Mac.")
                    }
                } else if let profile = client.view.active {
                    LabeledContent {
                        Button("Connect") { Task { await connect(report) } }
                            .disabled(connecting)
                    } label: {
                        Text(verbatim: profile.handle ?? profile.email ?? profile.server)
                        Text("Threads you start on any device can run on this Mac.")
                    }
                } else {
                    LabeledContent("Account") {
                        Text("Sign in to Luft to connect this Mac.").foregroundStyle(.secondary)
                    }
                }
            }
        }

        private func saveName(_ report: RunnerReport) {
            guard name != report.config.name else { return }
            Task { await runner.set("name", name) }
        }

        private func connect(_ report: RunnerReport) async {
            connecting = true
            defer { connecting = false }
            do {
                let created = try await client.call("register_runner", ["name": report.config.name, "platform": "macos"])
                guard let id = created["id"] as? String, let token = created["token"] as? String,
                      let server = created["server"] as? String
                else { throw AppClientError(message: String(localized: "Tuist did not register the runner.")) }
                if await !runner.connect(server: server, runnerId: id, token: token) {
                    // The daemon didn't take the secret, which is now gone:
                    // remove the registration rather than leave it unusable.
                    _ = try? await client.call("remove_runner", ["id": id])
                }
            } catch {
                runner.error = error.localizedDescription
            }
        }

        private func disconnect(_ link: RunnerReport.Link) async {
            // The daemon forgets it either way; say so when Tuist still has it.
            var removed = true
            do {
                _ = try await client.call("remove_runner", ["id": link.runnerId])
            } catch {
                removed = false
            }
            await runner.disconnect()
            if !removed {
                runner
                    .error =
                    String(
                        localized: "This Mac is disconnected, but Tuist still lists the runner. Remove it while signed in to the account that connected it."
                    )
            }
        }

        private func connectionText(_ report: RunnerReport) -> String {
            switch report.status?.connection {
            case "connected": String(localized: "Connected")
            case "unauthorized": String(localized: "Not Accepted")
            case "offline": String(localized: "Offline")
            default: report.running ? String(localized: "Connecting…") : String(localized: "Stopped")
            }
        }

        private func connectionColor(_ report: RunnerReport) -> Color {
            switch report.status?.connection {
            case "connected": .green
            case "unauthorized", "offline": .orange
            default: .secondary
            }
        }

        private func statusText(_ report: RunnerReport) -> String {
            guard report.running, let status = report.status else {
                return report.loaded ? String(localized: "Starting…") : String(localized: "Stopped")
            }
            return status.activity == "busy" ? String(localized: "Running · Busy") : String(localized: "Running · Idle")
        }

        private func statusColor(_ report: RunnerReport) -> Color {
            report.running ? .green : (report.loaded ? .orange : .secondary)
        }

        // MARK: Permissions

        /// Portals aren't offered: nothing on the server uses them yet.
        private func permissions(_ config: RunnerReport.Config, displaySupported: Bool) -> some View {
            Section("Permissions") {
                if displaySupported {
                    permissionToggle(
                        "Share This Mac’s Display",
                        detail: "Threads can see and control this Mac’s screen.",
                        systemImage: "rectangle.inset.filled.and.person.filled",
                        color: .indigo,
                        isOn: binding(config.shareDisplay, "share_display")
                    )
                }
                permissionToggle(
                    "Allow Terminal Access",
                    detail: "Threads can run commands in a shell on this Mac.",
                    systemImage: "apple.terminal",
                    color: .gray,
                    isOn: binding(config.allowTerminal, "allow_terminal")
                )
            }
        }

        private func permissionToggle(
            _ title: LocalizedStringKey,
            detail: LocalizedStringKey,
            systemImage: String,
            color: Color,
            isOn: Binding<Bool>
        ) -> some View {
            Toggle(isOn: isOn) {
                Label {
                    Text(title)
                    Text(detail)
                } icon: {
                    Image(systemName: systemImage)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(color.gradient, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }

        // MARK: Folders

        private func folders(_ config: RunnerReport.Config) -> some View {
            Section {
                ForEach(config.folders, id: \.self) { folder in
                    LabeledContent {
                        Menu {
                            Button("Show in Finder") { reveal(folder) }
                            Button("Use for New Projects") { Task { await runner.set("new_project_folder", folder) } }
                                .disabled(folder == config.newProjectFolder)
                            Divider()
                            Button("Remove", role: .destructive) { Task { await runner.set("remove_folder", folder) } }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Actions")
                        .accessibilityLabel(Text("Actions for \(displayName(folder))"))
                    } label: {
                        Label {
                            Text(verbatim: displayName(folder))
                            Text(verbatim: folder)
                        } icon: {
                            Image(systemName: folder == "~" ? "house" : "folder.fill")
                                .foregroundStyle(folder == "~" ? Color.secondary : Color.blue)
                        }
                    }
                }
                LabeledContent {
                    Menu("Change…") {
                        ForEach(config.folders, id: \.self) { folder in
                            Button {
                                Task { await runner.set("new_project_folder", folder) }
                            } label: {
                                Text(verbatim: folder)
                            }
                        }
                        Divider()
                        Button("Choose Folder…") {
                            if let folder = chooseFolder() {
                                Task { await runner.set("new_project_folder", folder) }
                            }
                        }
                    }
                    .fixedSize()
                } label: {
                    Label {
                        Text("New Project Folder")
                        Text(verbatim: config.newProjectFolder)
                    } icon: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
                LabeledContent("Logs") {
                    Button("Show Runner Log") { showLog() }
                }
            } header: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Folders")
                        Text("Threads started on any device can work in these.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                    }
                    Spacer()
                    Button {
                        if let folder = chooseFolder() {
                            Task { await runner.set("add_folder", folder) }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add Folder…")
                    .accessibilityLabel("Add Folder…")
                }
            }
        }

        private func expanded(_ folder: String) -> String {
            (folder as NSString).expandingTildeInPath
        }

        private func displayName(_ folder: String) -> String {
            folder == "~" ? String(localized: "Home Folder") : (expanded(folder) as NSString).lastPathComponent
        }

        private func reveal(_ folder: String) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded(folder))])
        }

        private func chooseFolder() -> String? {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = String(localized: "Choose")
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            return url.path
        }

        private func showLog() {
            guard let log = runner.report?.log else { return }
            let url = URL(fileURLWithPath: log)
            if FileManager.default.fileExists(atPath: log) {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
            }
        }

        // MARK: Display access

        private func displayAccess(_ report: RunnerReport) -> some View {
            Section {
                permissionRow(
                    "Screen Recording",
                    granted: report.status?.screenRecording,
                    pane: "Privacy_ScreenCapture"
                )
                permissionRow(
                    "Accessibility",
                    granted: report.status?.accessibility,
                    pane: "Privacy_Accessibility"
                )
            } footer: {
                Text(
                    "Anyone who can write to a thread running here can see and control this display. Allow both for luft-runner."
                )
            }
        }

        private func permissionRow(_ title: LocalizedStringKey, granted: Bool?, pane: String) -> some View {
            LabeledContent(title) {
                HStack {
                    switch granted {
                    case true?: Text("Allowed").foregroundStyle(.secondary)
                    case false?:
                        Label {
                            Text("Not Allowed").foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    case nil: Text("Unknown").foregroundStyle(.secondary)
                    }
                    if granted == false {
                        Button("Request") { Task { await runner.requestPermissions() } }
                    }
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }
#endif
