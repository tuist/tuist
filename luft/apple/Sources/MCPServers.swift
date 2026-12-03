import SwiftUI

/// An MCP server, as `mcp_servers` returns it.
struct MCPServer: Identifiable, Equatable {
    let id: String
    let name: String
    let url: String
    let connected: Bool
    let requiresSignIn: Bool

    init(_ json: [String: Any]) {
        id = json["id"] as? String ?? ""
        name = json["name"] as? String ?? ""
        url = json["url"] as? String ?? ""
        connected = json["connected"] as? Bool ?? false
        requiresSignIn = json["auth_method"] as? String != "none"
    }
}

/// MCP servers whose tools threads can use: the person's own when
/// `accountHandle` is nil, otherwise the organization's, which only its
/// admins change (the core reports when someone else tries).
struct MCPServersSection: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    let accountHandle: String?
    @Binding var sheet: SettingsSheet?
    @State private var addedServer: MCPServer?
    @State private var selectedServer: MCPServer?
    @State private var servers: [MCPServer]?
    @State private var unavailable = false
    @State private var busy: String?

    var body: some View {
        Group {
            #if os(macOS)
                VStack(alignment: .leading, spacing: 12) {
                    rows
                    explanation.font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            #else
                Section {
                    rows
                } header: {
                    if let accountHandle {
                        Text("MCP Servers for \(accountHandle)")
                    } else {
                        Text("MCP Servers")
                    }
                } footer: {
                    explanation
                }
            #endif
        }
        .task(id: accountHandle) { await reload() }
        #if os(macOS)
            .sheet(item: $selectedServer) { server in
                details(server)
            }
        #endif
            .onChange(of: sheet == nil) { _, dismissed in
                guard dismissed else { return }
                guard let server = addedServer else { return }
                addedServer = nil
                Task {
                    await reload()
                    if server.requiresSignIn, !server.connected {
                        await authorize(server)
                    }
                }
            }
    }

    private var arguments: [String: Any] {
        accountHandle.map { ["account_handle": $0] } ?? [:]
    }

    @ViewBuilder private var rows: some View {
        if let servers {
            ForEach(servers) { row($0) }
            Button("Add Server") {
                sheet = SettingsSheet {
                    AddMCPServerSheet(client: client, accountHandle: accountHandle) { addedServer = $0 }
                        .environment(\.settingsProfileID, profileID)
                }
            }
        } else if unavailable {
            Text("MCP servers are not available for this account.")
                .foregroundStyle(.secondary)
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private var explanation: Text {
        if accountHandle == nil {
            Text("Threads you write in can use the tools of your servers.")
        } else {
            Text("Every thread in this organization can use the tools of its servers. Only admins can change them.")
        }
    }

    @ViewBuilder
    private func row(_ server: MCPServer) -> some View {
        #if os(macOS)
            Button { selectedServer = server } label: {
                HStack {
                    Text(verbatim: server.name)
                    Spacer()
                    Text(server.connected ? "Connected" : "Not connected")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        #else
            NavigationLink { details(server) } label: { serverLabel(server) }
        #endif
    }

    private func serverLabel(_ server: MCPServer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: server.name)
            Text(server.connected ? "Connected" : "Not connected")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func details(_ server: MCPServer) -> some View {
        MCPServerDetails(
            server: servers?.first(where: { $0.id == server.id }) ?? server,
            busy: busy == server.id,
            authorize: { await authorize(server) },
            remove: { await remove(server) }
        )
    }

    private func reload() async {
        do {
            let data = try await client.call("mcp_servers", arguments, profileID: profileID)
            servers = (data["servers"] as? [[String: Any]] ?? []).map(MCPServer.init)
            unavailable = false
        } catch {
            if servers == nil {
                unavailable = true
            }
        }
    }

    private func authorize(_ server: MCPServer) async {
        busy = server.id
        defer { busy = nil }
        do {
            try await client.authorizeMCPServer(server.id, accountHandle: accountHandle, profileID: profileID)
            await reload()
        } catch {
            client.error = error.localizedDescription
        }
    }

    private func remove(_ server: MCPServer) async -> Bool {
        busy = server.id
        defer { busy = nil }
        do {
            _ = try await client.call("remove_mcp_server", arguments.merging(["id": server.id]) { $1 }, profileID: profileID)
            await reload()
            return true
        } catch {
            client.error = error.localizedDescription
            return false
        }
    }
}

private struct MCPServerDetails: View {
    let server: MCPServer
    let busy: Bool
    let authorize: () async -> Void
    let remove: () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingRemoval = false

    var body: some View {
        content
            .alert("Remove Server?", isPresented: $confirmingRemoval) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    Task {
                        if await remove() {
                            dismiss()
                        }
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: server.name).font(.headline)
                Form {
                    information
                }
                .formStyle(.columns)
                HStack {
                    if server.requiresSignIn {
                        Button(server.connected ? "Sign In Again" : "Sign In") { Task { await authorize() } }
                    }
                    Button("Remove Server", role: .destructive) { confirmingRemoval = true }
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
                    information
                }
                .listRowBackground(Noora.backgroundTertiary)
                if server.requiresSignIn {
                    Section {
                        Button(server.connected ? "Sign In Again" : "Sign In") { Task { await authorize() } }
                            .disabled(busy)
                    }
                    .listRowBackground(Noora.backgroundTertiary)
                }
                Section {
                    Button("Remove Server", role: .destructive) { confirmingRemoval = true }
                        .disabled(busy)
                }
                .listRowBackground(Noora.backgroundTertiary)
            }
            .scrollContentBackground(.hidden)
            .background(Noora.backgroundPrimary)
            .navigationTitle(server.name)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        #endif
    }

    @ViewBuilder
    private var information: some View {
        LabeledContent("Server URL") {
            Text(verbatim: server.url).textSelection(.enabled)
        }
        LabeledContent("Status", value: String(localized: server.connected ? "Connected" : "Not connected"))
    }
}

/// Adds a server by its HTTPS URL, then signs in to it.
private struct AddMCPServerSheet: View {
    let client: AppClient
    @Environment(\.settingsProfileID) private var profileID
    let accountHandle: String?
    let added: (MCPServer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var urlFocused: Bool

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 20) {
                Text("Add MCP Server")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Server URL")
                    TextField("Server URL", text: $url, prompt: Text(verbatim: "https://example.com/mcp"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .focused($urlFocused)
                        .disabled(saving)
                    Text("Luft detects the server’s name and how to connect. If sign-in is needed, it opens in your browser.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if saving {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(saving)
                    Button("Add") { Task { await save() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(24)
            .frame(width: 440)
            .task { urlFocused = true }
        #else
            NavigationStack {
                Form {
                    Section {
                        TextField("Server URL", text: $url, prompt: Text(verbatim: "https://example.com/mcp"))
                            .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        #endif
                    } footer: {
                        Text("Luft detects the server’s name and how to connect. If sign-in is needed, it opens in your browser.")
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(.red) }
                    }
                }
                .navigationTitle("Add MCP Server")
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) {
                            if saving {
                                ProgressView()
                            } else {
                                Button("Add") { Task { await save() } }
                                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
            }
        #endif
    }

    private func save() async {
        saving = true
        defer { saving = false }
        var arguments: [String: Any] = ["url": url]
        if let accountHandle {
            arguments["account_handle"] = accountHandle
        }
        do {
            let data = try await client.call("add_mcp_server", arguments, profileID: profileID)
            if let server = data["server"] as? [String: Any] {
                added(MCPServer(server))
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
