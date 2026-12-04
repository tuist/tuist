#if os(iOS) && targetEnvironment(simulator)
    import LuftCore
    import SwiftUI

    /// Signed-out, scripted prototype. All business state stays in the Rust rehearsal;
    /// nothing here grants rights, generates code or touches a production workspace.
    struct ModuleBuilderPreview: View {
        static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-LuftModuleBuilderPreview") }

        private enum Route: Hashable {
            case support
            case ticket(Int)
        }

        @State private var model = ModuleBuilderDemo()
        @State private var path: [Route] = []
        @State private var sidebar = false
        @State private var showNewTicket = false
        @State private var ticketTitle = ""
        @State private var ticketPriority = "Normal"
        @State private var showSample = false
        @State private var publish = false
        @State private var spaceView = "Inbox"
        @State private var loungeReply = ""
        @FocusState private var loungeComposing: Bool

        var body: some View {
            VStack(spacing: 0) {
                Label("Scripted demo · No AI or production data", systemImage: "testtube.2")
                    .font(.caption).foregroundStyle(Noora.labelSecondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 7)
                    .background(Noora.backgroundSecondary)
                NavigationStack(path: $path) {
                    ConversationView(client: AppClient.shared, id: "support-builder", openBuilderPreview: {
                        model.call("snapshot")
                        spaceView = "Inbox"
                        path.append(.support)
                    })
                    .toolbar { sidebarButton }
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .support: module
                        case let .ticket(id):
                            if let ticket = model.view.tickets.first(where: { $0.id == id }) { ticketDetail(ticket) }
                        }
                    }
                }
            }
            .tint(Noora.primary)
            .sheet(isPresented: $sidebar) { sidebarContent }
            .sheet(isPresented: $showNewTicket) { newTicket }
            .sheet(isPresented: $showSample) { sampleDetail }
            .confirmationDialog("Make Support live in this demo?", isPresented: $publish, titleVisibility: .visible) {
                Button("Make live") {
                    model.call("publish")
                }
                .accessibilityIdentifier("confirm-publish-module")
            } message: {
                Text("Available to the demo team. Sample tickets stay in preview. No invitations, messages or customer changes.")
            }
            .alert("Demo action unavailable", isPresented: Binding(
                get: { model.error != nil }, set: { if !$0 { model.error = nil } }
            )) { Button("OK") { model.error = nil } } message: { Text(verbatim: model.error ?? "") }
        }

        private var module: some View {
            VStack(spacing: 0) {
                Picker("View in Support", selection: $spaceView) {
                    Text("Inbox").tag("Inbox")
                    Text("Customers").tag("Customers")
                    Text("Team lounge").tag("Team lounge")
                }
                .pickerStyle(.menu).padding(.vertical, 8)
                .accessibilityIdentifier("support-view-picker")
                if spaceView == "Team lounge" {
                    lounge
                } else if spaceView == "Customers" {
                    List {
                        Section("Shared customer records") {
                            LabeledContent("Northstar Labs", value: "Sample customer")
                            Text("Support links to Customers without copying or changing their records.")
                                .font(.caption).foregroundStyle(Noora.labelSecondary)
                        }
                    }
                } else {
                    inbox
                }
            }
            .navigationTitle("Support").navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.view.live, spaceView == "Inbox" {
                        Button("Create ticket", systemImage: "plus") { showNewTicket = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Workspace", systemImage: "sidebar.left") { sidebar = true }
                }
            }
        }

        private var lounge: some View {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text(model.view.live ? "Support space members · Local demo" : "Draft · Sample conversation")
                            .font(.caption).foregroundStyle(Noora.labelSecondary)
                        ForEach(Array(model.view.lounge_messages.enumerated()), id: \.offset) { _, message in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(message.role == "user" ? "You" : "Demo teammate").font(.subheadline.weight(.medium))
                                Text(verbatim: message.content)
                            }
                        }
                        Color.clear.frame(height: 1).id("lounge-bottom")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }
                .onChange(of: model.view.lounge_messages.count) { _, _ in
                    withAnimation { scroll.scrollTo("lounge-bottom", anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if model.view.live {
                    HStack(alignment: .bottom) {
                        TextField("Message the team lounge…", text: $loungeReply, axis: .vertical)
                            .lineLimit(1 ... 4).focused($loungeComposing).accessibilityIdentifier("lounge-reply")
                        Button {
                            model.call("lounge_send", ["content": loungeReply])
                            if model.error == nil { loungeReply = ""; loungeComposing = false }
                        } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                            .disabled(loungeReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityLabel("Send lounge message")
                    }.padding().background(.bar)
                } else {
                    Text("Make this space live in the demo to try the lounge.")
                        .font(.caption).foregroundStyle(Noora.labelSecondary).padding()
                }
            }
        }

        private var inbox: some View {
            List {
                Section {
                    HStack {
                        Label(
                            model.view.live ? "Live in demo" : "Draft · Sample data",
                            systemImage: model.view.live ? "checkmark.circle" : "testtube.2"
                        )
                        .font(.subheadline.weight(.medium))
                        Spacer()
                        if !model.view.live { Button("Make live") { publish = true }.accessibilityIdentifier("publish-module") }
                    }
                    Text(model.view
                        .live ? "Local tickets only. This demo resets when the app restarts." :
                        "Try the workflow. Your sample actions won’t affect the team.")
                        .font(.caption).foregroundStyle(Noora.labelSecondary)
                }
                if model.view.live {
                    if model.view.tickets.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label("Your support inbox is ready", systemImage: "tray")
                            } description: {
                                Text("Sample tickets stayed in preview. Start with your first local ticket.")
                            } actions: {
                                Button("Create ticket") { showNewTicket = true }.buttonStyle(.borderedProminent)
                            }
                        }
                    } else {
                        Section("Tickets") {
                            ForEach(model.view.tickets) { ticket in
                                Button { path.append(.ticket(ticket.id)) } label: {
                                    ticketRow(
                                        ticket.title,
                                        customer: ticket.customer,
                                        status: ticket.status,
                                        priority: ticket.priority
                                    )
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    Section("Sample inbox") {
                        Button { showSample = true } label: {
                            ticketRow(
                                "Build cache setup",
                                customer: "Northstar Labs · Sample",
                                status: model.view.sample_closed ? "Resolved" : "Open",
                                priority: model.view.sample_urgent ? "Urgent" : "Normal"
                            )
                        }.buttonStyle(.plain)
                        ticketRow("Invite a teammate", customer: "Harbor Studio · Sample", status: "Open", priority: "Normal")
                    }
                    Section("Build together") {
                        if model.view.priority {
                            Label("Normal and Urgent priorities added", systemImage: "checkmark.circle")
                        }
                        Button("Back to building conversation") { path = [] }
                    }
                }
                Section {
                    DisclosureGroup("Space details") {
                        Text(
                            "Customers: read-only links\nTickets: create, resolve and reopen\nAudience: demo team\nNo emails or external actions"
                        )
                        .font(.subheadline).foregroundStyle(Noora.labelSecondary)
                    }
                }
            }
        }

        private func ticketRow(_ title: String, customer: String, status: String, priority: String) -> some View {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: title).font(.headline)
                Text(verbatim: customer).font(.subheadline).foregroundStyle(Noora.labelSecondary)
                HStack(spacing: 8) {
                    Text(verbatim: status).font(.caption.weight(.medium))
                    if model.view.priority {
                        Text(verbatim: priority).font(.caption.weight(.medium))
                            .foregroundStyle(priority == "Urgent" ? .orange : Noora.labelSecondary)
                    }
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }

        private var sidebarButton: some ToolbarContent {
            ToolbarItem(placement: .topBarLeading) {
                Button("Workspace", systemImage: "sidebar.left") {
                    model.call("snapshot")
                    sidebar = true
                }
            }
        }

        private var sidebarContent: some View {
            NavigationStack {
                List {
                    Section("Workspace") {
                        Button("Build Support", systemImage: "bubble.left.and.bubble.right") { path = []; sidebar = false }
                    }
                    if model.view.live {
                        Section("Spaces") {
                            Button("Support", systemImage: "tray.full") { path = [.support]; sidebar = false }
                                .accessibilityIdentifier("sidebar-support")
                        }
                    } else if model.view.drafted {
                        Section("Drafts") {
                            Button("Support · Draft", systemImage: "square.and.pencil") { path = [.support]; sidebar = false }
                        }
                    }
                    Section("Workspace lounges") {
                        NavigationLink {
                            List {
                                Section("Workspace lounge") {
                                    Text("Company-wide conversations belong here, outside any one business space.")
                                }
                                Section { Text("Illustrative conversation · No messages are sent to teammates.") }
                            }.navigationTitle("General")
                        } label: {
                            Label("General", systemImage: "number")
                        }
                    }
                    Section {
                        Text("Local simulation · Space builder access").font(.caption).foregroundStyle(Noora.labelSecondary)
                    }
                }.navigationTitle("Luft")
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { sidebar = false } } }
            }
        }

        private var sampleDetail: some View {
            NavigationStack {
                Form {
                    Section { ticketRow(
                        "Build cache setup",
                        customer: "Northstar Labs · Sample",
                        status: model.view.sample_closed ? "Resolved" : "Open",
                        priority: model.view.sample_urgent ? "Urgent" : "Normal"
                    ) }
                    if model.view.priority {
                        Section {
                            Toggle("Urgent priority", isOn: Binding(
                                get: { model.view.sample_urgent },
                                set: { model.call("sample_priority", ["urgent": $0]) }
                            ))
                        }
                    }
                    Section("Message") { Text("How do we enable the build cache for our team?") }
                    Section {
                        Button(model.view.sample_closed ? "Reopen sample ticket" : "Resolve sample ticket") {
                            model.call(model.view.sample_closed ? "sample_reopen" : "sample_resolve")
                        }
                        Text("Only this sample run changes.").font(.caption).foregroundStyle(Noora.labelSecondary)
                    }
                }.navigationTitle("Sample ticket").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showSample = false } } }
            }
        }

        private var newTicket: some View {
            NavigationStack {
                Form {
                    Section("Ticket") {
                        TextField("What needs help?", text: $ticketTitle).accessibilityIdentifier("ticket-title")
                        LabeledContent("Customer", value: "Northstar Labs")
                        if model.view.priority {
                            Picker("Priority", selection: $ticketPriority) {
                                Text("Normal").tag("Normal")
                                Text("Urgent").tag("Urgent")
                            }
                        }
                    }
                    Section {
                        Text("Saves in this demo session. No message will be sent.").font(.caption)
                            .foregroundStyle(Noora.labelSecondary)
                    }
                }.navigationTitle("Create ticket").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showNewTicket = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Create") {
                                model.call("ticket_create", ["title": ticketTitle, "priority": ticketPriority])
                                if model.error == nil {
                                    ticketTitle = ""
                                    ticketPriority = "Normal"
                                    showNewTicket = false
                                }
                            }.disabled(ticketTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }

        private func ticketDetail(_ ticket: ModuleBuilderDemo.Ticket) -> some View {
            Form {
                Section {
                    ticketRow(ticket.title, customer: ticket.customer, status: ticket.status, priority: ticket.priority)
                }
                Section {
                    Button(ticket.status == "Resolved" ? "Reopen ticket" : "Resolve ticket") {
                        model.call(ticket.status == "Resolved" ? "ticket_reopen" : "ticket_resolve", ["id": ticket.id])
                    }
                }
            }.navigationTitle("Ticket #\(ticket.id)").navigationBarTitleDisplayMode(.inline)
        }
    }

    @MainActor @Observable
    private final class ModuleBuilderDemo {
        struct Message: Decodable { let role: String; let content: String }
        struct Ticket: Decodable, Identifiable {
            let id: Int
            let title: String
            let customer: String
            let status: String
            let priority: String
        }

        struct Snapshot: Decodable {
            var drafted = false
            var priority = false
            var live = false
            var sample_closed = false
            var sample_urgent = false
            var tickets: [Ticket] = []
            var lounge_messages: [Message] = []
        }

        struct Response: Decodable { let view: Snapshot; let error: String? }
        var view = Snapshot()
        var error: String?

        init() { call("snapshot") }

        func call(_ action: String, _ fields: [String: Any] = [:]) {
            do {
                var args = fields
                args["action"] = action
                let request = try JSONSerialization.data(withJSONObject: ["operation": "builder_preview", "args": args])
                let pointer = String(decoding: request, as: UTF8.self).withCString {
                    tuist_app_call($0, { _, _ in nil }, nil)
                }
                guard let pointer else { throw AppClientError(message: "Demo core unavailable") }
                defer { tuist_app_free(pointer) }
                let response = try JSONDecoder().decode(Response.self, from: Data(String(cString: pointer).utf8))
                view = response.view
                error = response.error
            } catch { self.error = "The local demo could not be updated." }
        }
    }
#endif
