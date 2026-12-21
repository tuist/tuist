import SwiftUI

/// The search field above a list, as in Mail and Messages. The Rust core's workspace
/// search decides what matches; the list only hides rows whose IDs it didn't return.
struct ListSearch: ViewModifier {
    let client: AppClient
    /// The core's item kind this list shows: `thread`, `lounge` or `dm`.
    let kind: String
    @Binding var matches: Set<String>?
    @State private var query = ""

    func body(content: Content) -> some View {
        content
            .searchable(text: $query, placement: .toolbar, prompt: Text("Search"))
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
