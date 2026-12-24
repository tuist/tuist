import SwiftUI

/// One page of a plugin as the core's `plugin_page` prepares it from the plugin's contract.
struct PluginPage: Decodable {
    struct Collection: Decodable, Identifiable {
        let id: String
        let title: String
    }

    struct Row: Decodable, Hashable, Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    struct Value: Decodable {
        let title: String
        let text: String?
        let flag: Bool?
    }

    struct Record: Decodable {
        let title: String
        let values: [Value]
        let actions: [PluginAction]
    }

    /// The plugin is only a name so far, and nothing else is set.
    let empty: Bool?
    let collections: [Collection]?
    let collection: String?
    let rows: [Row]?
    let total: Int?
    let record: Record?
    let actions: [PluginAction]?
}

/// Something a person can do, with the form it needs. It goes back to the core as it came.
struct PluginAction: Codable, Equatable, Identifiable {
    struct Option: Codable, Equatable, Identifiable {
        let id: String
        let title: String
    }

    struct Field: Codable, Equatable {
        let name: String
        let title: String
        let type: String
        let required: Bool
        let value: PluginValue?
        let options: [Option]
    }

    let id: String
    let title: String
    let destructive: Bool
    /// The plugin version it belongs to; the server refuses it on another.
    let version: Int?
    let fields: [Field]
}

/// What a form's control holds: the core reads numbers, dates and choices from their text.
enum PluginValue: Codable, Equatable {
    case flag(Bool)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self = if let flag = try? container.decode(Bool.self) { .flag(flag) } else { try .text(container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .flag(flag): try container.encode(flag)
        case let .text(text): try container.encode(text)
        }
    }
}

/// A plugin as someone opened it: every call belongs to the account selected then, so an
/// answer given after switching accounts can't act in the other one.
@MainActor
private struct OpenPlugin {
    let client: AppClient
    let plugin: AppPlugin
    let generation: UInt64

    /// Calls one of the core's plugin operations. A refusal by the plugin arrives as `error`
    /// in the answer, with a sentence for the person.
    func call(_ operation: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
        try await client.call(operation, args.merging(["id": plugin.id, "if_generation": generation]) { _, new in new })
    }

    func page(_ args: [String: Any]) async throws -> PluginPage {
        let answer = try await call("plugin_page", args)
        if let error = answer["error"] as? String { throw AppClientError(message: error) }
        return try JSONDecoder().decode(PluginPage.self, from: JSONSerialization.data(withJSONObject: answer))
    }

    func submit(_ action: PluginAction, _ values: [String: PluginValue], _ record: String?) async throws {
        let encoder = JSONEncoder()
        var args: [String: Any] = try [
            "action": JSONSerialization.jsonObject(with: encoder.encode(action)),
            "values": JSONSerialization.jsonObject(with: encoder.encode(values)),
        ]
        if let record { args["record"] = record }
        let answer = try await call("plugin_form", args)
        if let error = answer["error"] as? String { throw AppClientError(message: error) }
    }
}

/// How long a shown plugin waits before it reads its records again.
private let refresh = Duration.seconds(15)

/// An open plugin. iPhone and iPad draw the plugin's own screen when it has one; everywhere
/// else, and when that screen fails, Luft draws the records and action forms itself.
struct PluginView: View {
    let plugin: AppPlugin
    @State private var opened: OpenPlugin

    init(client: AppClient, plugin: AppPlugin) {
        self.plugin = plugin
        _opened = State(initialValue: OpenPlugin(client: client, plugin: plugin, generation: client.view.generation))
    }

    var body: some View {
        // The plugin can be renamed while it is open.
        #if os(iOS)
            PluginScreen(open: opened, name: plugin.name)
        #else
            PluginRecords(open: opened, name: plugin.name)
        #endif
    }
}

#if os(iOS)
    private struct PluginScreen: View {
        let open: OpenPlugin
        let name: String
        @State private var screen: Screen?
        /// Counts the reads, because the screen reloads its records after each.
        @State private var reads = 0
        /// Luft draws the records itself until the person leaves: there is no screen, or it
        /// failed. A screen that arrives later must not take away a form someone is filling in.
        @State private var records = false
        @State private var question: Question?
        @State private var declined: ContinuousClock.Instant?
        /// Where the plugin is in its own screens: 0 is its first one.
        @State private var depth = 0
        @State private var title = ""
        @State private var backs = 0
        @State private var calls = 0
        @State private var closed = false

        private struct Screen {
            let version: Int
            let canAct: Bool
            let source: String
            let contract: [String: Any]
        }

        private struct Question {
            let destruction: Destruction
            let answer: CheckedContinuation<Bool, Never>
        }

        var body: some View {
            Group {
                if records {
                    PluginRecords(open: open, name: name)
                } else if let screen {
                    WorkspaceModuleSurface(
                        source: screen.source,
                        state: state(screen),
                        event: "changed",
                        commands: ["query": query, "act": act, "place": place],
                        failure: { leaveScreen() }
                    )
                    .id("\(screen.version)/\(screen.canAct)")
                    .ignoresSafeArea(edges: .bottom)
                    // Not in an `if`: another view here would start the plugin over.
                    .navigationTitle(Text(verbatim: depth > 0 ? title : name))
                    .navigationBarBackButtonHidden(depth > 0)
                    .toolbar {
                        if depth > 0 {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Back", systemImage: "chevron.backward") { back() }.tint(.primary)
                            }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        .navigationTitle(Text(verbatim: name))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .task { await follow() }
            .modifier(DestructiveQuestion(asked: question?.destruction) { asked, agreed in
                if asked.id == question?.destruction.id { answer(agreed) }
            })
            .onAppear { closed = false }
            .onDisappear {
                closed = true
                answer(false)
            }
        }

        private func follow() async {
            while !Task.isCancelled, !records {
                if let contract = try? await open.call("plugin") {
                    if let source = contract["screen"] as? String, let version = contract["version"] as? Int {
                        if screen?.version != version { depth = 0 }
                        screen = Screen(
                            version: version, canAct: contract["can_act"] as? Bool == true,
                            source: source, contract: contract.filter { $0.key != "screen" }
                        )
                        reads += 1
                    } else {
                        leaveScreen()
                    }
                } else if screen == nil {
                    leaveScreen()
                }
                try? await Task.sleep(for: refresh)
            }
        }

        private func leaveScreen() {
            records = true
            depth = 0
            answer(false)
        }

        private func state(_ screen: Screen) -> String {
            let state = screen.contract.merging(["reads": reads, "backs": backs]) { _, new in new }
            return (try? JSONSerialization.data(withJSONObject: state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }

        private func place(_ data: Any?) async throws -> Any? {
            let place = data as? [String: Any]
            depth = max(0, place?["depth"] as? Int ?? 0)
            title = place?["title"] as? String ?? ""
            return nil
        }

        /// Asks the plugin to go back. One that doesn't loses the window to Luft's own records,
        /// so no plugin can keep someone in it.
        private func back() {
            let before = depth
            backs += 1
            Task {
                try? await Task.sleep(for: .seconds(1))
                if depth >= before, !records { leaveScreen() }
            }
        }

        private func query(_ data: Any?) async throws -> Any? {
            await run("plugin_query", data as? [String: Any] ?? [:])
        }

        /// A plugin can't skip the question: the app asks, not the plugin's screen.
        private func act(_ data: Any?) async throws -> Any? {
            var args = data as? [String: Any] ?? [:]
            guard let screen, let actionName = args["action"] as? String,
                  let action = (screen.contract["actions"] as? [String: Any])?[actionName] as? [String: Any]
            else {
                return ["error": String(localized: "This plugin doesn’t have that action.")]
            }
            args["version"] = screen.version
            if action["destructive"] as? Bool == true {
                // One question at a time, and not again right after a no: a screen that keeps
                // asking would leave nothing else to tap.
                guard question == nil, !closed, declined.map({ $0.duration(to: .now) > .seconds(1) }) ?? true else {
                    return ["ok": false]
                }
                let record = (args["input"] as? [String: Any])?["id"] as? String
                var subject: String?
                if let record, let collection = action["record"] as? String {
                    subject = try? await open.page(["collection": collection, "record": record]).record?.title
                }
                guard question == nil, !closed, !records else { return ["ok": false] }
                let destruction = Destruction(
                    title: action["title"] as? String ?? actionName, record: subject, plugin: name
                )
                let agreed = await withCheckedContinuation { question = Question(destruction: destruction, answer: $0) }
                guard agreed else {
                    declined = .now
                    return ["ok": false]
                }
            }
            return await run("plugin_act", args)
        }

        /// A few calls at once. The others wait their turn, and are dropped when the screen closes.
        private func run(_ operation: String, _ args: [String: Any]) async -> [String: Any] {
            while calls >= 4, !closed { try? await Task.sleep(for: .milliseconds(50)) }
            guard !closed else { return ["error": String(localized: "This plugin was closed.")] }
            calls += 1
            defer { calls -= 1 }
            do { return try await open.call(operation, args) }
            catch { return ["error": error.localizedDescription] }
        }

        private func answer(_ agreed: Bool) {
            let asked = question
            question = nil
            asked?.answer.resume(returning: agreed)
        }
    }
#endif

/// A plugin's records and what people can do with them, drawn from its contract.
private struct PluginRecords: View {
    let open: OpenPlugin
    let name: String
    @State private var page: PluginPage?
    /// What `page` answers. Its rows aren't shown for another question.
    @State private var shown: Query?
    @State private var error: String?
    @State private var collection: String?
    @State private var search = ""
    @State private var opened: PluginPage.Row?
    @State private var action: PluginAction?
    @State private var changes = 0

    /// What the page shows; another one reads it again.
    private struct Query: Hashable {
        let collection: String?
        let search: String
        let changes: Int

        /// After a change the same rows are still worth showing.
        func asks(_ other: Query?) -> Bool { collection == other?.collection && search == other?.search }
    }

    private var plugin: AppPlugin { open.plugin }
    private var query: Query { Query(collection: collection, search: search, changes: changes) }
    /// Why the list for this collection or search isn't here.
    private var unread: String? { query.asks(shown) ? nil : error }

    var body: some View {
        Group {
            if let page {
                if page.empty == true {
                    empty
                } else {
                    list(page)
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t Load This Plugin", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: error)
                } actions: {
                    Button("Retry") { self.error = nil; changes += 1 }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(Text(verbatim: name))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .navigationDestination(item: $opened) { row in
                if let collection = page?.collection {
                    PluginRecordView(open: open, collection: collection, id: row.id, title: row.title) { changes += 1 }
                }
            }
            .modifier(PluginActionRunner(open: open, record: nil, subject: nil, action: $action) { changes += 1 })
            .task(id: query) { await follow() }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing Here Yet", systemImage: plugin.symbol)
        } description: {
            Text("Ask in a thread what this plugin should do.")
        } actions: {
            Button("New Thread") { open.client.startConversation() }
        }
    }

    private func list(_ page: PluginPage) -> some View {
        let rows = unread == nil ? page.rows ?? [] : []
        return List {
            #if os(iOS)
                collections(page).listRowBackground(Color.clear).listRowSeparator(.hidden)
            #endif
            Section {
                ForEach(rows) { row in
                    Button { opened = row } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.title).foregroundStyle(Noora.labelPrimary).lineLimit(2)
                                if !row.detail.isEmpty {
                                    Text(verbatim: row.detail)
                                        .font(.subheadline).foregroundStyle(Noora.labelSecondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                if let total = page.total, total > rows.count, !rows.isEmpty {
                    Text("Showing the newest \(rows.count) of \(total). Search to find others.")
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .overlay {
            if let unread {
                ContentUnavailableView {
                    Label("Couldn’t Load This Plugin", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: unread)
                } actions: {
                    Button("Retry") { error = nil; changes += 1 }
                }
            } else if rows.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Nothing Here Yet", systemImage: plugin.symbol)
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .searchable(text: $search)
        .toolbar {
            #if os(macOS)
                ToolbarItem(placement: .principal) { collections(page) }
            #endif
            ToolbarItem(placement: .primaryAction) { actions(page.actions ?? []) }
        }
    }

    @ViewBuilder private func collections(_ page: PluginPage) -> some View {
        if let all = page.collections, all.count > 1 {
            let picker = Picker("Show", selection: Binding(get: { collection ?? page.collection ?? "" }, set: { collection = $0 })) {
                ForEach(all) { Text(verbatim: $0.title).tag($0.id) }
            }
            // Segments stop being readable on an iPhone after a few.
            if all.count > 3 {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented).labelsHidden()
            }
        }
    }

    @ViewBuilder private func actions(_ actions: [PluginAction]) -> some View {
        if actions.count == 1, let only = actions.first {
            Button { action = only } label: {
                Label { Text(verbatim: only.title) } icon: { Image(systemName: "plus") }
            }
            .help(Text(verbatim: only.title))
        } else if !actions.isEmpty {
            Menu("Actions", systemImage: "ellipsis.circle") {
                ForEach(actions) { item in
                    Button(role: item.destructive ? .destructive : nil) { action = item } label: {
                        Text(verbatim: item.title)
                    }
                }
            }
        }
    }

    private func follow() async {
        // Waits for a pause in typing.
        if !search.isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
        }
        while !Task.isCancelled {
            let asked = query
            do {
                let next = try await open.page(["collection": collection ?? NSNull(), "search": search])
                guard !Task.isCancelled else { return }
                page = next
                shown = asked
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                // What was read stays, unless it answers another question.
                self.error = error.localizedDescription
            }
            try? await Task.sleep(for: refresh)
        }
    }
}

/// One record with all its values and its actions.
private struct PluginRecordView: View {
    let open: OpenPlugin
    let collection: String
    let id: String
    /// Its title in the list, until the record is read.
    let title: String
    let changed: () -> Void
    @State private var record: PluginPage.Record?
    @State private var error: String?
    @State private var action: PluginAction?
    @State private var changes = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let record {
                Section {
                    ForEach(Array(record.values.enumerated()), id: \.offset) { _, value in row(value) }
                }
                if !record.actions.isEmpty {
                    Section {
                        #if os(macOS)
                            HStack { actions(record) }
                        #else
                            actions(record)
                        #endif
                    }
                }
            } else if let error {
                Text(verbatim: error).foregroundStyle(Noora.labelSecondary)
                Button("Retry") { self.error = nil; changes += 1 }
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: record?.title ?? title))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .modifier(PluginActionRunner(open: open, record: id, subject: record?.title, action: $action) {
                changes += 1
                changed()
            })
            .task(id: changes) { await follow() }
    }

    private func actions(_ record: PluginPage.Record) -> some View {
        ForEach(record.actions) { item in
            Button(role: item.destructive ? .destructive : nil) { action = item } label: {
                Text(verbatim: item.title)
            }
        }
    }

    @ViewBuilder private func row(_ value: PluginPage.Value) -> some View {
        if let flag = value.flag {
            LabeledContent { Text(flag ? "Yes" : "No") } label: { Text(verbatim: value.title) }
        } else if let text = value.text, text.count > 40 || text.contains("\n") {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: value.title).font(.subheadline).foregroundStyle(Noora.labelSecondary)
                Text(verbatim: text).textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent {
                Text(verbatim: value.text ?? "").textSelection(.enabled)
            } label: {
                Text(verbatim: value.title)
            }
        }
    }

    private func follow() async {
        while !Task.isCancelled {
            do {
                let page = try await open.page(["collection": collection, "record": id])
                guard !Task.isCancelled else { return }
                // Someone deleted it.
                guard let next = page.record else {
                    changed()
                    dismiss()
                    return
                }
                record = next
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            try? await Task.sleep(for: refresh)
        }
    }
}

/// Runs the action set in `action`: shows its form, asks about a destructive one, or runs it at once.
private struct PluginActionRunner: ViewModifier {
    let open: OpenPlugin
    let record: String?
    /// What people know the record by.
    let subject: String?
    @Binding var action: PluginAction?
    let ran: () -> Void
    @State private var form: PluginAction?
    @State private var question: Question?
    @State private var error: String?
    @State private var running = false

    private struct Question {
        let action: PluginAction
        let destruction: Destruction
    }

    func body(content: Content) -> some View {
        content
            .disabled(running)
            .onChange(of: action) { _, next in
                guard let next else { return }
                action = nil
                if !next.fields.isEmpty {
                    form = next
                } else if next.destructive {
                    question = Question(
                        action: next, destruction: Destruction(title: next.title, record: subject, plugin: open.plugin.name)
                    )
                } else {
                    run(next)
                }
            }
            .sheet(item: $form) { action in
                PluginForm(open: open, action: action, record: record, ran: ran)
            }
            .modifier(DestructiveQuestion(asked: question?.destruction) { asked, agreed in
                guard let answered = question, answered.destruction.id == asked.id else { return }
                question = nil
                if agreed { run(answered.action) }
            })
            .alert("Couldn’t Do This", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: error ?? "")
            }
    }

    private func run(_ action: PluginAction) {
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            do {
                try await open.submit(action, [:], record)
                ran()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// A destructive action somebody is asked about.
private struct Destruction: Identifiable {
    let id = UUID()
    let title: String
    let record: String?
    let plugin: String
}

/// Asks before a destructive action, naming it, its record and the plugin. The answer comes
/// with what the alert showed, so it can't count for anything else.
private struct DestructiveQuestion: ViewModifier {
    let asked: Destruction?
    let answer: (Destruction, Bool) -> Void

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: asked?.title ?? ""),
            // Escape closes the alert without a button. Its no waits, because SwiftUI may close
            // the alert before it runs the button that was pressed.
            isPresented: Binding(get: { asked != nil }, set: { shown in
                if !shown, let asked { Task { answer(asked, false) } }
            }),
            presenting: asked
        ) { asked in
            Button(role: .destructive) { answer(asked, true) } label: { Text(verbatim: asked.title) }
            Button("Cancel", role: .cancel) { answer(asked, false) }
        } message: { asked in
            if let record = asked.record {
                Text("“\(record)” in \(asked.plugin). You can’t undo this.")
            } else {
                Text("In \(asked.plugin). You can’t undo this.")
            }
        }
    }
}

/// An action's form in a sheet. It keeps what the person typed when the plugin refuses it.
private struct PluginForm: View {
    let open: OpenPlugin
    let action: PluginAction
    let record: String?
    let ran: () -> Void
    @State private var values: [String: PluginValue]
    @State private var error: String?
    @State private var running = false
    @Environment(\.dismiss) private var dismiss

    init(open: OpenPlugin, action: PluginAction, record: String?, ran: @escaping () -> Void) {
        self.open = open
        self.action = action
        self.record = record
        self.ran = ran
        _values = State(initialValue: action.fields.reduce(into: [:]) { values, field in
            if let value = field.value {
                values[field.name] = value
            } else if field.type == "boolean" {
                values[field.name] = .flag(false)
            } else if field.type == "date", field.required {
                values[field.name] = .text(Date.now.formatted(Self.day))
            }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Section { Text(verbatim: error).foregroundStyle(Noora.labelDestructive) }
                }
                Section {
                    ForEach(action.fields, id: \.name) { control($0) }
                } footer: {
                    if action.destructive { Text("You can’t undo this.") }
                }
            }
            .formStyle(.grouped)
            .disabled(running)
            .navigationTitle(Text(verbatim: action.title))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(running) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { run() }
                            .disabled(running || !complete)
                    }
                }
        }
        .interactiveDismissDisabled(running)
        #if os(macOS)
            .frame(width: 440)
            .frame(minHeight: 240, maxHeight: 640)
        #endif
    }

    private var complete: Bool {
        action.fields.allSatisfy { field in
            guard field.required, case let .text(text) = values[field.name] ?? .text("") else { return true }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @ViewBuilder private func control(_ field: PluginAction.Field) -> some View {
        switch field.type {
        case "boolean":
            Toggle(isOn: Binding(get: { values[field.name] == .flag(true) }, set: { values[field.name] = .flag($0) })) {
                Text(verbatim: field.title)
            }
        case "enum", "reference":
            Picker(selection: text(field)) {
                if !field.required || values[field.name] == nil { Text("None").tag("") }
                ForEach(field.options) { Text(verbatim: $0.title).tag($0.id) }
            } label: {
                Text(verbatim: field.title)
            }
        case "date":
            if !field.required {
                Toggle(isOn: Binding(
                    get: { !text(field).wrappedValue.isEmpty },
                    set: { text(field).wrappedValue = $0 ? Date.now.formatted(Self.day) : "" }
                )) { Text(verbatim: field.title) }
            }
            if field.required || !text(field).wrappedValue.isEmpty {
                DatePicker(selection: Binding(
                    get: { (try? Date(text(field).wrappedValue, strategy: Self.day)) ?? .now },
                    set: { text(field).wrappedValue = $0.formatted(Self.day) }
                ), displayedComponents: .date) {
                    if field.required { Text(verbatim: field.title) } else { Text("Date") }
                }
            }
        default:
            let input = TextField(
                text: text(field), prompt: field.required ? Text("Required") : Text("Optional"),
                axis: field.type == "text" ? .vertical : .horizontal
            ) { Text(verbatim: field.title) }
                .labelsHidden()
            if field.type == "text" {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: field.title).accessibilityHidden(true)
                    input.lineLimit(3 ... 8)
                }
            } else {
                LabeledContent {
                    input.multilineTextAlignment(.trailing)
                    #if os(iOS)
                        // The number pads have no minus.
                        .keyboardType(["integer", "number"].contains(field.type) ? .numbersAndPunctuation : .default)
                    #endif
                } label: {
                    Text(verbatim: field.title)
                }
            }
        }
    }

    /// The day as the contract writes it, such as 2026-01-31, in the person's own time zone.
    private static let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()

    private func text(_ field: PluginAction.Field) -> Binding<String> {
        Binding(
            get: { if case let .text(text)? = values[field.name] { text } else { "" } },
            set: { values[field.name] = .text($0) }
        )
    }

    private func run() {
        running = true
        error = nil
        Task {
            defer { running = false }
            do {
                try await open.submit(action, values, record)
                ran()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
