import SwiftUI

/// The search field above a list, as in Mail and Messages. The Rust core's workspace
/// search decides what matches; the list only hides rows whose IDs it didn't return.
struct ListSearch: ViewModifier {
    let client: AppClient
    /// The core's item kind this list shows: `thread`, `lounge` or `dm`.
    let kind: String
    @Binding var matches: Set<String>?
    @State private var query = ""
    @State private var searching = false

    func body(content: Content) -> some View {
        content
            .searchable(text: $query, isPresented: $searching, placement: .toolbar, prompt: Text("Search"))
            // Edit ▸ Find… (⌘F) in the menu bar.
            .focusedSceneValue(\.find, FindAction { searching = true })
            .task(id: query) {
                let query = query.trimmingCharacters(in: .whitespaces)
                guard !query.isEmpty else { matches = nil; return }
                // Waits for typing to pause before asking the core.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled,
                      let items = try? await client.searchWorkspace(query) else { return }
                matches = Set(items.filter { $0.kind == kind }.map(\.id))
            }
            .overlay {
                if let matches, matches.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
    }
}

extension View {
    func listSearch(_ client: AppClient, kind: String, matches: Binding<Set<String>?>) -> some View {
        modifier(ListSearch(client: client, kind: kind, matches: matches))
    }
}

struct FindAction {
    let perform: () -> Void
}

private struct FindKey: FocusedValueKey {
    typealias Value = FindAction
}

extension FocusedValues {
    /// Moves the keyboard to the open list's search field.
    var find: FindAction? {
        get { self[FindKey.self] }
        set { self[FindKey.self] = newValue }
    }
}

/// A list's compose button. On iPhone it shares the bottom bar with the list's search
/// field, as in Mail and Notes; wider windows and the Mac keep it in the toolbar.
struct ComposeToolbar: ToolbarContent {
    let title: LocalizedStringKey
    let compact: Bool
    let action: () -> Void

    var body: some ToolbarContent {
        #if os(iOS)
            if compact {
                if #available(iOS 26, *) {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) { button }
                } else {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Spacer()
                        button
                    }
                }
            } else {
                ToolbarItem(placement: .primaryAction) { button }
            }
        #else
            ToolbarItem(placement: .primaryAction) { button }
        #endif
    }

    private var button: some View {
        Button(title, systemImage: "square.and.pencil", action: action).help(title)
    }
}
