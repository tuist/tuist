import SwiftUI

/// One result of the core's `palette`: a destination, New Thread, a thread, a lounge, a DM or a plugin.
struct PaletteItem: Decodable, Equatable {
    /// `destination`, `action`, `thread`, `lounge`, `dm` or `plugin`, decided by the Rust core.
    let kind: String
    let id: String
    let title: String?
    /// The internal route `navigate` opens. Plugins have none yet and open by ID.
    let url: String?
    let unread: Int?
    /// A plugin's icon, by the core's name for it.
    let icon: String?

    /// Different kinds may share an ID.
    var key: String { "\(kind)/\(id)" }

    var symbol: String {
        switch (kind, id) {
        case ("destination", "home"): "house"
        case ("destination", "threads"): "bubble.left.and.bubble.right"
        case ("destination", "lounges"), ("lounge", _): "number"
        case ("destination", "dms"): "bubble.left.and.text.bubble.right"
        case ("destination", _): "person.crop.circle"
        case ("action", _): "plus"
        case ("dm", _): "person.2"
        case ("plugin", _): AppPlugin.symbol(icon)
        default: "bubble.left"
        }
    }

    var kindLabel: LocalizedStringKey {
        switch kind {
        case "thread": "Thread"
        case "lounge": "Lounge"
        case "dm": "DM"
        case "plugin": "Plugin"
        case "action": "Action"
        default: "Go To"
        }
    }
}

extension AppClient {
    /// Both native iOS search and the Mac palette use the core's matching and routing.
    /// `kind` keeps only one kind of result.
    func searchWorkspace(_ query: String, kind: String? = nil) async throws -> [PaletteItem] {
        let labels = [
            "home": String(localized: "Home"),
            "threads": String(localized: "Threads"),
            "lounges": String(localized: "Lounges"),
            "dms": String(localized: "DMs"),
            "profile": String(localized: "Settings"),
            "new_conversation": String(localized: "New Thread"),
        ]
        var args: [String: Any] = ["query": query, "labels": labels]
        args["kind"] = kind
        let data = try await call("palette", args)
        return try JSONDecoder().decode(
            [PaletteItem].self, from: JSONSerialization.data(withJSONObject: data["items"] ?? [])
        )
    }
}

/// ⌘K, as in Slack and the Tuist dashboard: type to jump to a destination, a thread,
/// a lounge, a DM or a plugin. The core decides what matches; this only draws it and navigates.
struct CommandPalette: View {
    let client: AppClient
    let openPlugin: (String) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var items: [PaletteItem] = []
    @State private var selection: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(Noora.labelSecondary)
                TextField("Jump to a thread, lounge, DM or plugin", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { open(items.first { $0.key == selection }) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            if items.isEmpty {
                Text("No matches")
                    .foregroundStyle(Noora.labelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items, id: \.key) { row($0).id($0.key) }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selection) { _, key in
                        if let key {
                            proxy.scrollTo(key)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 580)
        .background(Noora.backgroundPrimary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Noora.border))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        // Take the keyboard from the reply field the window had. Focus set while the
        // overlay is still being inserted doesn't stick on macOS, so wait a moment.
        .defaultFocus($focused, true)
        .task {
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
        // The core answers from the device, so this runs on every keystroke.
        .task(id: query) { await search() }
        // Lounges and DMs come from the last `lounges` answer; refresh it so they can be found.
        .task {
            _ = try? await client.call("lounges")
            await search()
        }
    }

    private func row(_ item: PaletteItem) -> some View {
        let selected = item.key == selection
        return Button { open(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .frame(width: 20)
                    .foregroundStyle(selected ? Noora.labelPrimary : Noora.labelSecondary)
                Text(verbatim: item.title ?? String(localized: "Untitled"))
                    .lineLimit(1)
                    .foregroundStyle(Noora.labelPrimary)
                Spacer()
                if let unread = item.unread, unread > 0 {
                    Text(verbatim: "\(unread)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Noora.primaryLabel)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Noora.primary, in: Capsule())
                }
                Text(item.kindLabel)
                    .font(.callout)
                    .foregroundStyle(Noora.labelSecondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
            .background(selected ? Noora.backgroundTertiary : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover {
            if $0 {
                selection = item.key
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !items.isEmpty else { return .handled }
        let index = items.firstIndex { $0.key == selection } ?? -step
        selection = items[(index + step + items.count) % items.count].key
        return .handled
    }

    private func search() async {
        let query = query
        guard let next = try? await client.searchWorkspace(query),
              // A slower answer for an earlier keystroke must not replace a newer one.
              !Task.isCancelled, query == self.query
        else { return }
        items = next
        selection = next.first?.key
    }

    private func open(_ item: PaletteItem?) {
        guard let item else { return }
        close()
        if item.id == "new_conversation" {
            client.startConversation()
        } else if item.kind == "plugin" {
            openPlugin(item.id)
        } else if let url = item.url {
            Task { await client.perform("navigate", ["url": url]) }
        }
    }
}

struct CommandPaletteAction {
    let perform: () -> Void
}

private struct CommandPaletteKey: FocusedValueKey {
    typealias Value = CommandPaletteAction
}

extension FocusedValues {
    var commandPalette: CommandPaletteAction? {
        get { self[CommandPaletteKey.self] }
        set { self[CommandPaletteKey.self] = newValue }
    }
}
