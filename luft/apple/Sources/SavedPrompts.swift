import SwiftUI

struct SavedPrompt: Decodable, Identifiable {
    let name: String
    let title: String
    let body: String
    let standard: Bool

    var id: String { name }
}

extension AppClient {
    var promptAccountHandle: String? {
        view.accounts.first {
            $0.profile_id == view.active_profile_id && $0.selected && !$0.personal && !$0.rejected
        }?.name
    }
}

/// The same library is readable in settings and selectable in thread composers.
struct SavedPromptsView: View {
    let client: AppClient
    let accountHandle: String
    let embedded: Bool
    var pick: ((SavedPrompt) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.settingsProfileID) private var profileID
    @State private var prompts: [SavedPrompt]?
    @State private var canEdit = false
    @State private var error: String?
    @State private var editing: SettingsSheet?
    @State private var revision = 0
    @State private var generation: UInt64
    @State private var selection: SavedPrompt.ID?
    @State private var removing: SavedPrompt?

    init(client: AppClient, accountHandle: String, embedded: Bool = false, pick: ((SavedPrompt) -> Void)? = nil) {
        self.client = client
        self.accountHandle = accountHandle
        self.embedded = embedded
        self.pick = pick
        _generation = State(initialValue: client.view.generation)
    }

    var body: some View {
        Group {
            #if os(macOS)
                if embedded {
                    settingsLibrary
                } else {
                    library
                }
            #else
                library
            #endif
        }
        .sheet(item: $editing) { $0.content }
        .task(id: revision) { await reload() }
        .onChange(of: client.view.generation) { _, value in
            if embedded {
                generation = value
                revision += 1
            } else {
                dismiss()
            }
        }
        #if os(macOS)
        .frame(minWidth: embedded ? 0 : 540, minHeight: embedded ? 0 : 460)
        #endif
    }

    #if os(macOS)
        /// Settings ▸ Organizations: a table with + and − at its bottom for admins, like Mac lists.
        private var settingsLibrary: some View {
            VStack(alignment: .leading, spacing: 12) {
                if canEdit {
                    EditableListBox(
                        addLabel: "New Prompt…", add: { edit(nil) },
                        removeLabel: removeLabel, canRemove: selectedPrompt != nil,
                        remove: { removing = selectedPrompt }
                    ) {
                        table
                    }
                } else {
                    table.overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
                }
                HStack {
                    Text("Prompts are shared with this organization and stored in Luft. Only admins can change them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(canEdit ? "Edit…" : "View…") {
                        if let selectedPrompt {
                            edit(selectedPrompt)
                        }
                    }
                    .disabled(selectedPrompt == nil)
                }
                if let error {
                    HStack {
                        Text(verbatim: error).foregroundStyle(Noora.labelDestructive)
                        Button("Retry") { revision += 1 }
                    }
                }
            }
            .alert(
                removalTitle,
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { prompt in
                Button("Cancel", role: .cancel) {}
                Button(prompt.standard ? "Reset to Standard" : "Delete Prompt", role: .destructive) {
                    Task {
                        do { try await remove(prompt, generation: generation) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            } message: { prompt in
                if prompt.standard {
                    Text("Reset restores the original title and text for everyone in the organization.")
                } else {
                    Text("This change affects everyone in the organization.")
                }
            }
        }

        private var table: some View {
            Table(prompts ?? [], selection: $selection) {
                TableColumn("Title", value: \.title)
                TableColumn("Command") { prompt in
                    Text(verbatim: "/\(prompt.name)")
                        .font(.system(.body, design: .monospaced))
                }
                TableColumn("Type") { prompt in
                    Text(prompt.standard ? "Standard" : "Custom")
                        .foregroundStyle(.secondary)
                }
                .width(80)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .frame(minHeight: 180, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("settings-prompts")
            .contextMenu(forSelectionType: SavedPrompt.ID.self) { items in
                if let prompt = prompts?.first(where: { items.contains($0.id) }) {
                    Button(canEdit ? "Edit…" : "View…") { edit(prompt) }
                    if canEdit {
                        Divider()
                        Button(prompt.standard ? "Reset to Standard…" : "Delete Prompt…") { removing = prompt }
                    }
                }
            } primaryAction: { items in
                if let prompt = prompts?.first(where: { items.contains($0.id) }) {
                    edit(prompt)
                }
            }
            .overlay {
                if prompts == nil, error == nil {
                    ProgressView("Loading Prompts…")
                } else if prompts?.isEmpty == true {
                    Text("No Saved Prompts").foregroundStyle(.secondary)
                }
            }
        }

        private var removalTitle: Text {
            let title = removing?.title ?? ""
            return removing?.standard == true ? Text("Reset “\(title)”?") : Text("Delete “\(title)”?")
        }

        private var selectedPrompt: SavedPrompt? {
            prompts?.first { $0.id == selection }
        }

        /// A standard prompt can only be reset; a custom one is deleted.
        private var removeLabel: LocalizedStringKey {
            selectedPrompt?.standard == true ? "Reset to Standard…" : "Delete Prompt…"
        }
    #endif

    /// Pushed inside Settings' navigation stack when embedded, so it doesn't stack a sheet on a sheet.
    @ViewBuilder private var library: some View {
        if embedded {
            promptList
        } else {
            NavigationStack { promptList }
        }
    }

    private var promptList: some View {
        Group {
            List {
                Section {
                    if let prompts {
                        ForEach(prompts) { prompt in
                            Button {
                                if let pick {
                                    pick(prompt); dismiss()
                                } else {
                                    edit(prompt)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(verbatim: prompt.title).font(.headline)
                                        Spacer()
                                        if prompt.standard {
                                            Text("Standard").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(verbatim: "/\(prompt.name)").font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: prompt.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                }
                                .padding(.vertical, 4)
                                .foregroundStyle(Noora.labelPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("saved-prompt-\(prompt.name)")
                        }
                        if prompts.isEmpty {
                            Text("No Saved Prompts")
                        }
                    } else if error == nil {
                        ProgressView("Loading Prompts…")
                    }
                } header: {
                    Text(verbatim: accountHandle)
                } footer: {
                    if pick != nil {
                        Text("Choose a prompt to add its command to your draft. Nothing is sent automatically.")
                    } else {
                        Text("Prompts are shared with this organization and stored in Luft. Only admins can change them.")
                    }
                }
                if let error {
                    Section {
                        Text(verbatim: error).foregroundStyle(Noora.labelDestructive)
                        Button("Retry") { revision += 1 }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Noora.backgroundPrimary)
            .navigationTitle(Text("Saved Prompts"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    if !embedded {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    }
                    if canEdit, pick == nil {
                        ToolbarItem(placement: .primaryAction) { Button("New Prompt", systemImage: "plus") { edit(nil) } }
                    }
                }
                .refreshable { await reload() }
        }
    }

    private func reload() async {
        guard generation == client.view.generation else { dismiss(); return }
        error = nil
        do {
            let data = try await client.call(
                "prompts", ["account_handle": accountHandle, "if_generation": generation], profileID: profileID
            )
            guard !Task.isCancelled, generation == client.view.generation else { return }
            prompts = try JSONDecoder().decode(
                [SavedPrompt].self,
                from: JSONSerialization.data(withJSONObject: data["prompts"] ?? [])
            )
            canEdit = data["can_edit"] as? Bool ?? false
        } catch {
            guard !Task.isCancelled, generation == client.view.generation else { return }
            self.error = error.localizedDescription
        }
    }

    private func edit(_ prompt: SavedPrompt?) {
        let generation = generation
        editing = SettingsSheet {
            SavedPromptEditor(prompt: prompt, canEdit: canEdit, save: { name, title, body in
                guard generation == client.view.generation
                else { throw AppClientError(message: String(localized: "The account changed. Reopen Saved Prompts.")) }
                _ = try await client.call(
                    "save_prompt",
                    ["account_handle": accountHandle, "name": name, "title": title, "body": body, "if_generation": generation],
                    profileID: profileID
                )
                if generation == client.view.generation {
                    revision += 1
                }
            }, remove: {
                guard let prompt
                else { throw AppClientError(message: String(localized: "The account changed. Reopen Saved Prompts.")) }
                try await remove(prompt, generation: generation)
            })
        }
    }

    /// Deletes a custom prompt or resets a standard one, for the account it was listed under.
    private func remove(_ prompt: SavedPrompt, generation: UInt64) async throws {
        guard generation == client.view.generation
        else { throw AppClientError(message: String(localized: "The account changed. Reopen Saved Prompts.")) }
        _ = try await client.call(
            "delete_prompt",
            ["account_handle": accountHandle, "name": prompt.name, "if_generation": generation],
            profileID: profileID
        )
        if generation == client.view.generation {
            revision += 1
        }
    }
}

/// A native multiline editor; the core validates and persists changes in Luft.
struct SavedPromptEditor: View {
    let prompt: SavedPrompt?
    let canEdit: Bool
    let save: (String, String, String) async throws -> Void
    let remove: () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var title: String
    @State private var text: String
    @State private var busy = false
    @State private var confirmingRemoval = false
    @State private var error: String?

    init(
        prompt: SavedPrompt?,
        canEdit: Bool,
        save: @escaping (String, String, String) async throws -> Void,
        remove: @escaping () async throws -> Void
    ) {
        self.prompt = prompt
        self.canEdit = canEdit
        self.save = save
        self.remove = remove
        _name = State(initialValue: prompt?.name ?? "")
        _title = State(initialValue: prompt?.title ?? "")
        _text = State(initialValue: prompt?.body ?? "")
    }

    private var heading: Text {
        if prompt == nil { Text("New Prompt") } else if canEdit { Text("Edit Prompt") } else { Text("Saved Prompt") }
    }

    var body: some View {
        Group {
            #if os(macOS)
                // A macOS sheet titles itself in its content and keeps its buttons at the bottom.
                VStack(alignment: .leading, spacing: 0) {
                    heading
                        .font(.headline)
                        .padding([.horizontal, .top], 20)
                    form.formStyle(.grouped)
                    HStack {
                        if canEdit, let prompt {
                            Button(prompt.standard ? "Reset to Standard…" : "Delete Prompt…") { confirmingRemoval = true }
                        }
                        Spacer()
                        if busy {
                            ProgressView().controlSize(.small)
                        }
                        if canEdit {
                            Button("Cancel") { dismiss() }
                                .keyboardShortcut(.cancelAction)
                            Button("Save") { change { try await save(name, title, text) } }
                                .keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("save-prompt")
                        } else {
                            Button("Done") { dismiss() }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding([.horizontal, .bottom], 20)
                    .disabled(busy)
                }
                .frame(width: 560)
                .frame(minHeight: 520)
            #else
                NavigationStack {
                    form
                        .navigationTitle(heading)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(canEdit ? "Cancel" : "Done") { dismiss() }.disabled(busy)
                            }
                            if canEdit {
                                ToolbarItem(placement: .confirmationAction) {
                                    if busy { ProgressView() }
                                    else {
                                        Button("Save") { change { try await save(name, title, text) } }
                                            .accessibilityIdentifier("save-prompt")
                                    }
                                }
                            }
                        }
                }
            #endif
        }
        .confirmationDialog(
            prompt?.standard == true ? "Reset This Prompt?" : "Delete This Prompt?",
            isPresented: $confirmingRemoval,
            titleVisibility: .visible
        ) {
            Button(prompt?.standard == true ? "Reset to Standard" : "Delete Prompt", role: .destructive) { change(remove) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This change affects everyone in the organization.")
        }
        .interactiveDismissDisabled(busy)
    }

    private var form: some View {
        Form {
            Section {
                TextField("Command Name", text: $name).autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                    .disabled(prompt != nil || !canEdit)
                    .accessibilityIdentifier("prompt-name")
                TextField("Title", text: $title).disabled(!canEdit)
                    .accessibilityIdentifier("prompt-title")
            } footer: {
                Text("Use lowercase letters, digits and hyphens, starting with a letter. Invoke it with /name.")
            }
            Section("Prompt Text") {
                if canEdit {
                    TextEditor(text: $text).frame(minHeight: 220)
                        .font(.body)
                        .accessibilityLabel("Prompt Text")
                        .accessibilityIdentifier("prompt-body")
                } else {
                    Text(verbatim: text).textSelection(.enabled)
                }
            }
            #if os(iOS)
                if canEdit, let prompt {
                    Section {
                        Button(prompt.standard ? "Reset to Standard" : "Delete Prompt", role: .destructive) {
                            confirmingRemoval = true
                        }
                    } footer: {
                        if prompt.standard {
                            Text("Reset restores the original title and text for everyone in the organization.")
                        }
                    }
                }
            #endif
            if let error { Section { Text(verbatim: error).foregroundStyle(Noora.labelDestructive) } }
        }
        .scrollContentBackground(.hidden)
        .background(Noora.backgroundPrimary)
        .disabled(busy)
    }

    private func change(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation(); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct SavedPromptPickerButton: View {
    let client: AppClient
    @Binding var text: String
    var selected: () -> Void = {}
    @State private var showing = false
    @State private var prompts: [SavedPrompt] = []
    @State private var error: String?

    var body: some View {
        if let handle = client.promptAccountHandle {
            SavedPromptActions(prompts: prompts, select: select, library: { showing = true })
                .task(id: "\(client.view.generation):\(handle)") {
                    prompts = []
                    let generation = client.view.generation
                    do {
                        let data = try await client.call("prompts", ["account_handle": handle, "if_generation": generation])
                        guard generation == client.view.generation else { return }
                        prompts = try JSONDecoder().decode(
                            [SavedPrompt].self,
                            from: JSONSerialization.data(withJSONObject: data["prompts"] ?? [])
                        )
                    } catch {
                        guard generation == client.view.generation else { return }
                        self.error = error.localizedDescription
                    }
                }
                .onChange(of: client.view.generation) { _, _ in showing = false }
                .sheet(isPresented: $showing) {
                    let generation = client.view.generation
                    SavedPromptsView(client: client, accountHandle: handle) { prompt in
                        guard generation == client.view.generation else { return }
                        select(prompt.name)
                    }
                }
                .alert("Could not select prompt", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("OK", role: .cancel) { error = nil }
                } message: { Text(verbatim: error ?? "") }
        }
    }

    private func select(_ name: String) {
        let generation = client.view.generation
        let original = text
        Task {
            do {
                let data = try await client.call("prompt_draft", ["name": name, "content": original])
                guard generation == client.view.generation, original == text else { return }
                if let draft = data["content"] as? String {
                    text = draft
                    selected()
                }
            } catch {
                guard generation == client.view.generation else { return }
                self.error = error.localizedDescription
            }
        }
    }
}

/// Prompt selection edits the draft; it never invokes the reviewed publication flow.
struct SavedPromptActions: View {
    let prompts: [SavedPrompt]
    let select: (String) -> Void
    let library: () -> Void

    var body: some View {
        #if os(macOS)
            Menu {
                if let ship = prompts.first(where: { $0.name == "ship" }) {
                    Button(action: { select("ship") }) {
                        Label { Text(verbatim: ship.title) } icon: { Image(systemName: "paperplane") }
                    }
                    Divider()
                }
                ForEach(prompts.filter { $0.name != "ship" }) { prompt in
                    Button { select(prompt.name) } label: {
                        Text(verbatim: prompt.title)
                        Text(verbatim: "/\(prompt.name)")
                    }
                }
                Divider()
                Button("Saved Prompts…", systemImage: "text.badge.star", action: library)
            } label: {
                Image(systemName: "text.badge.star").symbolRenderingMode(.monochrome).font(.body.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Insert a saved prompt")
            .accessibilityLabel("Choose a saved prompt")
            .accessibilityIdentifier("pick-saved-prompt")
        #else
            chips
        #endif
    }

    private var chips: some View {
        HStack(spacing: 0) {
            Button { select("ship") } label: {
                HStack(spacing: 8) {
                    Image(systemName: "paperplane")
                    if let ship = prompts.first(where: { $0.name == "ship" }) {
                        Text(verbatim: ship.title).lineLimit(1)
                    } else {
                        Text("Ship")
                    }
                }
                .frame(maxWidth: 200)
                .padding(.leading, 16).padding(.trailing, 12)
                .frame(minHeight: ReplyComposer.target)
                .contentShape(Rectangle())
            }
            .disabled(!prompts.contains { $0.name == "ship" })
            .accessibilityHint("Adds the Ship prompt to your draft. Nothing is sent automatically.")
            .accessibilityIdentifier("draft-ship-prompt")

            Rectangle().fill(Noora.border).frame(width: 1, height: 22)

            Menu {
                ForEach(prompts) { prompt in
                    Button { select(prompt.name) } label: {
                        Text(verbatim: prompt.title)
                        Text(verbatim: "/\(prompt.name)")
                    }
                }
                Divider()
                Button("Saved Prompts", systemImage: "text.badge.star", action: library)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: ReplyComposer.target, height: ReplyComposer.target)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .accessibilityLabel("Choose a saved prompt")
            .accessibilityIdentifier("pick-saved-prompt")
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(Noora.labelPrimary)
        .fixedSize(horizontal: true, vertical: false)
        .interactiveGlass(in: Capsule())
    }
}
