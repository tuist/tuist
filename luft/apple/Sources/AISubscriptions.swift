import SwiftUI

/// One of the person's AI subscriptions, as `ai_subscriptions` lists it: its
/// provider, the name the person gave it, and the account it signed in as
/// when the server knows it. A person may have several of one provider.
struct AISubscription: Identifiable, Equatable {
    let id: String
    let provider: String
    let name: String?
    let account: String?
    let runsThreads: Bool

    init(_ json: [String: Any]) {
        id = json["id"] as? String ?? ""
        provider = json["provider"] as? String ?? ""
        name = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        account = (json["account"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        runsThreads = json["runs_threads"] as? Bool ?? false
    }

    /// The provider's name, such as ChatGPT.
    var type: String {
        Self.type(provider)
    }

    static func type(_ provider: String) -> String {
        switch provider {
        case "claude": "Claude"
        case "chatgpt": "ChatGPT"
        default: provider
        }
    }

    /// The name the person gave it, or its type.
    var title: String {
        name ?? type
    }

    /// Which session this is: the account, or for a Claude token, which names
    /// none, the kind of credential.
    var session: String {
        account ?? String(localized: provider == "claude" ? "Subscription Token" : "Connected")
    }

    /// The row's second line: the session, after the type once a name hides it.
    var detail: String {
        name == nil ? session : "\(type) · \(session)"
    }
}

/// What `ai_subscriptions` answers: the subscriptions and the providers one
/// can be added for.
struct AISubscriptionList: Equatable {
    let subscriptions: [AISubscription]
    let available: [String]

    init(_ data: [String: Any]) {
        subscriptions = (data["subscriptions"] as? [[String: Any]] ?? []).map(AISubscription.init)
        available = (data["available"] as? [[String: Any]] ?? []).compactMap { $0["provider"] as? String }
    }
}

/// A pending ChatGPT device sign-in from `start_chatgpt_login`.
private struct ChatGPTLogin {
    let id: String
    let userCode: String
    let verificationURL: URL
    let interval: Int
}

/// Profile's AI subscriptions, which threads run on: one row per
/// subscription, which opens its details to rename or disconnect it, then a
/// menu to add another. The list is live: it follows the `ai_subscriptions`
/// socket, so a change on another device shows here too. Model routing
/// follows it beside the list, since routes pick from the subscriptions, and
/// shows only while a ChatGPT one is connected.
struct AISubscriptionsSection: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    @Binding var sheet: SettingsSheet?
    @State private var list: AISubscriptionList?
    @State private var unavailable = false
    /// Nil until loaded, or when the server doesn't offer routing.
    @State private var routing: ModelRouting?
    @State private var busy: String?
    #if os(macOS)
        @State private var selected: AISubscription?
    #endif

    var body: some View {
        Section {
            rows
        } header: {
            Text("AI Subscriptions")
        } footer: {
            explanation
        }
        .task { await client.live("ai_subscriptions", profileID: profileID) { await reload() } }
        #if os(macOS)
            .sheet(item: $selected) { details($0) }
        #endif
        if let routing, routing.available {
            ModelRoutingSection(client: client, routes: routing.routes) { self.routing = $0 }
        }
    }

    @ViewBuilder private var rows: some View {
        if let list {
            ForEach(list.subscriptions) { row($0) }
            if !list.available.isEmpty {
                addMenu(list.available)
            }
        } else if unavailable {
            Text("AI subscriptions are not available for this account.")
                .foregroundStyle(.secondary)
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private var explanation: Text {
        Text(
            "Threads run on a ChatGPT subscription, the first you connected unless Model Routing picks another. Claude subscriptions can be saved, but Claude doesn't allow them to run Luft threads yet."
        )
    }

    @ViewBuilder private func row(_ subscription: AISubscription) -> some View {
        #if os(macOS)
            // A sheet opens from a push button, not a row with a navigation chevron.
            LabeledContent {
                Button("Details…") { selected = subscription }
                    .accessibilityLabel(Text("Details for \(subscription.title)"))
            } label: {
                Text(verbatim: subscription.title)
                Text(verbatim: subscription.detail)
            }
        #else
            NavigationLink { details(subscription) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: subscription.title)
                    Text(verbatim: subscription.detail)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        #endif
    }

    private func details(_ subscription: AISubscription) -> some View {
        AISubscriptionDetails(
            subscription: list?.subscriptions.first(where: { $0.id == subscription.id }) ?? subscription,
            busy: busy == subscription.id,
            rename: { await rename(subscription, $0) },
            disconnect: { await disconnect(subscription) }
        )
    }

    /// Each choice opens a sheet to finish connecting.
    @ViewBuilder private func addMenu(_ available: [String]) -> some View {
        if let busy, available.contains(busy) {
            LabeledContent("Add Subscription") { ProgressView() }
        } else {
            #if os(iOS)
                Menu {
                    ForEach(available, id: \.self) { provider in
                        Button("\(AISubscription.type(provider))…") { Task { await connect(provider) } }
                    }
                } label: {
                    // The whole row opens the menu, like a button row does.
                    Text("Add Subscription")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
            #else
                // Trailing push buttons, like Add Account… in System Settings ▸ Internet Accounts.
                // A grouped form draws a Menu as a borderless pop-up row, so each provider
                // gets its own button.
                HStack {
                    Spacer()
                    ForEach(available, id: \.self) { provider in
                        Button("Add \(AISubscription.type(provider))…") { Task { await connect(provider) } }
                    }
                }
            #endif
        }
    }

    private func reload() async {
        async let routed: Void = reloadRouting()
        do {
            list = try await AISubscriptionList(client.call("ai_subscriptions", profileID: profileID))
            unavailable = false
        } catch {
            if list == nil {
                unavailable = true
            }
        }
        await routed
    }

    /// Keeps the routing shown when this fails: either the server doesn't
    /// offer it, so it stays hidden, or the failure is passing.
    private func reloadRouting() async {
        if let data = try? await client.call("model_routing", profileID: profileID) {
            routing = ModelRouting(data)
        }
    }

    private func connect(_ provider: String) async {
        if provider == "claude" {
            sheet = SettingsSheet {
                ClaudeTokenSheet(client: client) { list = $0 }
                    .environment(\.settingsProfileID, profileID)
            }
            return
        }
        busy = provider
        defer { busy = nil }
        do {
            let data = try await client.call("start_chatgpt_login", profileID: profileID)
            guard let id = data["login_id"] as? String,
                  let code = data["user_code"] as? String,
                  let url = URL(string: data["verification_url"] as? String ?? "")
            else { return }
            let login = ChatGPTLogin(id: id, userCode: code, verificationURL: url, interval: data["interval"] as? Int ?? 5)
            sheet = SettingsSheet {
                ChatGPTLoginSheet(client: client, login: login) { Task { await reload() } }
                    .environment(\.settingsProfileID, profileID)
            }
        } catch {
            client.error = error.localizedDescription
        }
    }

    private func rename(_ subscription: AISubscription, _ name: String) async {
        do {
            list = try await AISubscriptionList(client.call(
                "rename_ai_subscription",
                ["id": subscription.id, "name": name],
                profileID: profileID
            ))
        } catch {
            client.error = error.localizedDescription
        }
    }

    private func disconnect(_ subscription: AISubscription) async -> Bool {
        busy = subscription.id
        defer { busy = nil }
        do {
            list = try await AISubscriptionList(client.call(
                "disconnect_ai_subscription",
                ["id": subscription.id],
                profileID: profileID
            ))
            // Disconnecting the last ChatGPT subscription hides routing.
            await reloadRouting()
            return true
        } catch {
            client.error = error.localizedDescription
            return false
        }
    }
}

/// One subscription: its name, which the person edits, its type and session,
/// and Disconnect.
private struct AISubscriptionDetails: View {
    let subscription: AISubscription
    let busy: Bool
    let rename: (String) async -> Void
    let disconnect: () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var confirmingDisconnect = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        content
            .onAppear { name = subscription.name ?? "" }
            // Saves when the field loses focus or the details close, as Settings does.
            .onChange(of: nameFocused) { _, focused in
                if !focused { save() }
            }
            .onDisappear { save() }
            .confirmationDialog(
                "Disconnect \(subscription.title)?",
                isPresented: $confirmingDisconnect,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive) {
                    Task {
                        if await disconnect() {
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Threads stop running on this subscription until you connect it again.")
            }
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: subscription.title).font(.headline)
                Form {
                    nameField
                    information
                }
                .formStyle(.columns)
                HStack {
                    Button("Disconnect…", role: .destructive) { confirmingDisconnect = true }
                    Spacer()
                    if busy {
                        ProgressView().controlSize(.small)
                    }
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .disabled(busy)
            }
            .padding(24)
            .frame(width: 480)
        #else
            Form {
                Section {
                    nameField
                } footer: {
                    Text("Shown in place of \(subscription.type) so you can tell your subscriptions apart.")
                }
                .listRowBackground(Noora.backgroundTertiary)
                Section {
                    information
                }
                .listRowBackground(Noora.backgroundTertiary)
                Section {
                    Button("Disconnect…", role: .destructive) { confirmingDisconnect = true }
                        .disabled(busy)
                }
                .listRowBackground(Noora.backgroundTertiary)
            }
            .scrollContentBackground(.hidden)
            .background(Noora.backgroundPrimary)
            .navigationTitle(subscription.title)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var nameField: some View {
        TextField("Name", text: $name, prompt: Text(verbatim: subscription.type))
            .focused($nameFocused)
            .submitLabel(.done)
            .onSubmit(save)
            .onChange(of: name) { _, value in
                if value.count > 60 { name = String(value.prefix(60)) }
            }
    }

    @ViewBuilder private var information: some View {
        LabeledContent("Type", value: subscription.type)
        LabeledContent("Account") {
            Text(verbatim: subscription.session).textSelection(.enabled)
        }
        if subscription.provider == "chatgpt" {
            LabeledContent("Threads", value: String(localized: subscription.runsThreads ? "Run Here" : "Not Used"))
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (subscription.name ?? "") else { return }
        Task { await rename(trimmed) }
    }
}

/// Saves the token `claude setup-token` prints.
private struct ClaudeTokenSheet: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    let connected: (AISubscriptionList) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        #if os(macOS)
            // A macOS sheet titles itself in its content and keeps its buttons
            // at the bottom; a navigation stack would add an empty toolbar band.
            form
                .formStyle(.grouped)
                .frame(width: 460)
                .fixedSize(horizontal: false, vertical: true)
        #else
            NavigationStack {
                form
                    .navigationTitle("Connect Claude")
                    .navigationBarTitleDisplayMode(.inline)
            }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                // A pasted CLI token, not a login: no password AutoFill.
                SecureField("Subscription Token", text: $token)
                    .autocorrectionDisabled()
            } header: {
                #if os(macOS)
                    Text("Connect Claude").font(.headline).foregroundStyle(.primary)
                #endif
            } footer: {
                Text(
                    "Run `claude setup-token` in a terminal, sign in, and paste the token it prints. It is not an Anthropic API key."
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Section { Text(verbatim: error).foregroundStyle(Noora.labelDestructive) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Connect") { Task { await save() } }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let data = try await client.call("connect_claude", ["token": token], profileID: profileID)
            connected(AISubscriptionList(data))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Shows the code the person enters at OpenAI and polls until the sign-in
/// connects, expires or is cancelled.
private struct ChatGPTLoginSheet: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    let login: ChatGPTLogin
    let finished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        Group {
            #if os(macOS)
                // A macOS dialog: title, what to do, the code, then Cancel and the default action.
                VStack(alignment: .leading, spacing: 16) {
                    Text("Connect ChatGPT")
                        .font(.headline)
                    Text("Open OpenAI, sign in with your ChatGPT account and enter this code. Luft connects as soon as you approve it.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        code
                        copyButton
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help(copied ? "Copied" : "Copy Code")
                    }
                    .frame(maxWidth: .infinity)
                    if let error {
                        Text(verbatim: error).foregroundStyle(Noora.labelDestructive)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for approval…").foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Cancel", action: cancel)
                            .keyboardShortcut(.cancelAction)
                        Button("Open OpenAI…") { openURL(login.verificationURL) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
                .frame(width: 420)
                .fixedSize(horizontal: false, vertical: true)
            #else
                NavigationStack {
                    form
                        .navigationTitle("Connect ChatGPT")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                        }
                }
            #endif
        }
        .task { await poll() }
    }

    private var form: some View {
        Form {
            Section {
                code.frame(maxWidth: .infinity)
                copyButton
                Button("Open OpenAI") { openURL(login.verificationURL) }
            } footer: {
                Text(
                    "Open OpenAI, sign in with your ChatGPT account and enter this code. Luft connects as soon as you approve it."
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                if let error {
                    Text(verbatim: error).foregroundStyle(Noora.labelDestructive)
                } else {
                    LabeledContent("Waiting for Approval") { ProgressView().controlSize(.small) }
                }
            }
        }
    }

    private var code: some View {
        Text(verbatim: login.userCode)
            .font(.system(.title, design: .monospaced).weight(.semibold))
            .textSelection(.enabled)
    }

    private var copyButton: some View {
        Button {
            copy(login.userCode)
            copied = true
        } label: {
            if copied {
                Label("Copied", systemImage: "checkmark")
            } else {
                Label("Copy Code", systemImage: "doc.on.doc")
            }
        }
        .sensoryFeedback(.success, trigger: copied) { _, copied in copied }
        // Back to Copy Code a moment later, so copying again shows again.
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func cancel() {
        Task {
            _ = try? await client.call("cancel_chatgpt_login", ["login_id": login.id], profileID: profileID)
        }
        dismiss()
    }

    private func poll() async {
        while !Task.isCancelled, error == nil {
            try? await Task.sleep(for: .seconds(max(login.interval, 1)))
            guard !Task.isCancelled else { return }
            do {
                let data = try await client.call("poll_chatgpt_login", ["login_id": login.id], profileID: profileID)
                switch data["status"] as? String {
                case "connected":
                    finished()
                    dismiss()
                    return
                case "failed":
                    error = String(localized: "The sign-in expired or was refused. Cancel and connect again.")
                default:
                    break
                }
            } catch {
                // Offline for a moment: keep polling.
            }
        }
    }

    private func copy(_ text: String) {
        #if os(iOS)
            UIPasteboard.general.string = text
        #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
