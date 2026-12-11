import SwiftUI

/// One of the person's AI subscriptions, as `ai_subscriptions` returns it.
struct AISubscription: Identifiable, Equatable {
    let provider: String
    let connected: Bool
    let loginAvailable: Bool
    let runsThreads: Bool
    var id: String {
        provider
    }

    init(_ json: [String: Any]) {
        provider = json["provider"] as? String ?? ""
        connected = json["connected"] as? Bool ?? false
        loginAvailable = json["login_available"] as? Bool ?? true
        runsThreads = json["runs_threads"] as? Bool ?? false
    }

    var name: String {
        switch provider {
        case "claude": "Claude"
        case "chatgpt": "ChatGPT"
        default: provider
        }
    }
}

/// A pending ChatGPT device sign-in from `start_chatgpt_login`.
private struct ChatGPTLogin {
    let id: String
    let userCode: String
    let verificationURL: URL
    let interval: Int
}

/// Profile's AI subscriptions, which threads run on. The list is live: it
/// follows the `ai_subscriptions` socket, so connecting or disconnecting on
/// another device or on Tuist's settings page shows here too.
struct AISubscriptionsSection: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    @Binding var sheet: SettingsSheet?
    @State private var subscriptions: [AISubscription]?
    @State private var unavailable = false
    @State private var busy: String?
    @State private var disconnecting: AISubscription?

    var body: some View {
        Section {
            rows
        } header: {
            Text("AI Subscriptions")
        } footer: {
            explanation
        }
        .task { await client.live("ai_subscriptions", profileID: profileID) { await reload() } }
        .confirmationDialog(
            "Disconnect \(disconnecting?.name ?? "")?",
            isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
            titleVisibility: .visible,
            presenting: disconnecting
        ) { subscription in
            Button("Disconnect", role: .destructive) { Task { await disconnect(subscription) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Threads stop running on this subscription until you connect it again.")
        }
    }

    @ViewBuilder private var rows: some View {
        if let subscriptions {
            ForEach(subscriptions) { row($0) }
        } else if unavailable {
            Text("AI subscriptions are not available for this account.")
                .foregroundStyle(.secondary)
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private var explanation: Text {
        Text(
            "Threads run on your ChatGPT subscription. Claude subscriptions can be saved, but Claude doesn't allow them to run Luft threads yet."
        )
    }

    private func row(_ subscription: AISubscription) -> some View {
        LabeledContent { subscriptionAction(subscription) } label: { subscriptionLabel(subscription) }
    }

    /// The status stays in secondary text; only the symbol carries color.
    @ViewBuilder private func subscriptionLabel(_ subscription: AISubscription) -> some View {
        Text(verbatim: subscription.name)
        if subscription.connected {
            Text("\(Image(systemName: "checkmark.circle.fill").renderingMode(.original)) Connected")
        } else {
            Text("Not Connected")
        }
    }

    @ViewBuilder private func subscriptionAction(_ subscription: AISubscription) -> some View {
        if busy == subscription.provider {
            ProgressView()
        } else if subscription.connected {
            Button("Disconnect…") { disconnecting = subscription }
        } else if subscription.loginAvailable {
            // Both open a sheet to finish connecting.
            Button("Connect…") { Task { await connect(subscription) } }
        } else {
            Text("Unavailable").foregroundStyle(.secondary)
        }
    }

    private func reload() async {
        do {
            let data = try await client.call("ai_subscriptions", profileID: profileID)
            subscriptions = (data["subscriptions"] as? [[String: Any]] ?? []).map(AISubscription.init)
            unavailable = false
        } catch {
            if subscriptions == nil {
                unavailable = true
            }
        }
    }

    private func connect(_ subscription: AISubscription) async {
        if subscription.provider == "claude" {
            sheet = SettingsSheet {
                ClaudeTokenSheet(client: client) { subscriptions = $0 }
                    .environment(\.settingsProfileID, profileID)
            }
            return
        }
        busy = subscription.provider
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

    private func disconnect(_ subscription: AISubscription) async {
        busy = subscription.provider
        defer { busy = nil }
        do {
            let data = try await client.call(
                "disconnect_ai_subscription",
                ["provider": subscription.provider],
                profileID: profileID
            )
            subscriptions = (data["subscriptions"] as? [[String: Any]] ?? []).map(AISubscription.init)
        } catch {
            client.error = error.localizedDescription
        }
    }
}

/// Saves the token `claude setup-token` prints.
private struct ClaudeTokenSheet: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    let connected: ([AISubscription]) -> Void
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
            connected((data["subscriptions"] as? [[String: Any]] ?? []).map(AISubscription.init))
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
                // A macOS sheet titles itself in its content and keeps its buttons at the bottom.
                VStack(alignment: .leading, spacing: 0) {
                    Text("Connect ChatGPT")
                        .font(.headline)
                        .padding([.horizontal, .top], 20)
                    form.formStyle(.grouped)
                    HStack {
                        Spacer()
                        Button("Cancel", action: cancel)
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding([.horizontal, .bottom], 20)
                }
                .frame(width: 460)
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
                Text(verbatim: login.userCode)
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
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
