import SwiftUI

struct ShipPreview: Decodable {
    let request_id: String
    let repository: String
    let head_sha: String
    let base_sha: String
    let target_branch: String
    let mode: String
    let diff: String
}

/// Review is separate from approval. Network failures retain the exact review;
/// checking an uncertain push only observes it, never publishes again.
struct ShipView: View {
    let client: AppClient
    let thread: String
    let requestID: String?
    let updated: (AppConversation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ShipPreview?
    @State private var busy = false
    @State private var attempted = false
    @State private var error: String?
    @State private var generation: UInt64

    init(client: AppClient, thread: String, requestID: String?, updated: @escaping (AppConversation) -> Void) {
        self.client = client
        self.thread = thread
        self.requestID = requestID
        self.updated = updated
        _generation = State(initialValue: client.view.generation)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let preview {
                    ShipReview(preview: preview)
                } else if requestID != nil {
                    Label("Push outcome unknown", systemImage: "questionmark.circle")
                        .font(.headline)
                    Text("Check whether the reviewed changes reached the remote. This does not push again.")
                        .foregroundStyle(Noora.labelSecondary)
                    Spacer()
                } else if busy {
                    ProgressView("Preparing review…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let error {
                    Text(verbatim: error).font(.callout).foregroundStyle(Noora.labelDestructive)
                        .accessibilityIdentifier("ship-error")
                }
                if attempted {
                    Text("If the response was lost, retrying approval uses the same reviewed request. Check push status before starting another review.")
                        .font(.caption).foregroundStyle(Noora.labelSecondary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    if attempted {
                        Button("Refresh review") { Task { await load() } }
                    }
                    if attempted || requestID != nil {
                        Button("Check push status") { Task { await submit(reconcile: true) } }
                            .accessibilityIdentifier("check-push-status")
                    }
                    if preview != nil {
                        Button(attempted ? "Retry approved push" : "Approve and push") {
                            Task { await submit(reconcile: false) }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("approve-ship")
                    } else if requestID == nil && !busy {
                        Button("Retry review") { Task { await load() } }
                    }
                }
                .disabled(busy || client.view.generation != generation)
                if busy && preview != nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding()
            .background(Noora.backgroundPrimary)
            .navigationTitle("Ship")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(busy)
                }
            }
            .task { if requestID == nil && preview == nil { await load() } }
            .onChange(of: client.view.generation) { _, _ in dismiss() }
            .interactiveDismissDisabled(busy)
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 800, minHeight: 500, idealHeight: 640)
        #endif
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await client.call("ship_preview", ["id": thread, "generation": generation])
            guard client.view.generation == generation else { return }
            preview = try JSONDecoder().decode(ShipPreview.self, from: JSONSerialization.data(withJSONObject: data))
            attempted = false
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func submit(reconcile: Bool) async {
        guard !busy, let request = requestID ?? preview?.request_id else { return }
        busy = true
        defer { busy = false }
        var args: [String: Any] = ["id": thread, "generation": generation, "request_id": request]
        if !reconcile, let preview {
            args.merge(["consent": true, "head_sha": preview.head_sha, "base_sha": preview.base_sha,
                        "target_branch": preview.target_branch, "mode": preview.mode]) { _, new in new }
            attempted = true
        }
        do {
            let latest = try await client.conversation(reconcile ? "reconcile_ship" : "ship_thread", args)
            guard client.view.generation == generation else { return }
            updated(latest)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

#if targetEnvironment(simulator) || os(macOS)
extension ShipView {
    /// A signed-out rendering fixture; no fake successful push is presented.
    init(review: ShipPreview?, uncertain: Bool) {
        self.init(client: .shared, thread: "local-preview", requestID: uncertain ? "local-preview" : nil, updated: { _ in })
        _preview = State(initialValue: review)
    }
}

struct ShipScreenPreview: View {
    private var uncertain: Bool { ProcessInfo.processInfo.arguments.contains("-LuftShipUnknown") }

    var body: some View {
        VStack(spacing: 0) {
            Text("Local preview · Sample review, no remote push")
                .font(.caption).padding(8)
            ShipView(review: uncertain ? nil : ShipPreview(
                request_id: "sample-review", repository: "tuist/example",
                head_sha: "f4f53baec93d8761234567890123456789012345",
                base_sha: "7ccbc52d163a9871234567890123456789012345",
                target_branch: ProcessInfo.processInfo.arguments.contains("-LuftShipDirect") ? "main" : "threads/fix-greeting",
                mode: ProcessInfo.processInfo.arguments.contains("-LuftShipDirect") ? "direct" : "branch",
                diff: """
                diff --git a/greeting.py b/greeting.py
                index 4fc812a..a32f514 100644
                --- a/greeting.py
                +++ b/greeting.py
                @@ -1,2 +1,2 @@
                 def greet(name):
                -    return "Hello, world!"
                +    return f"Hello, {name}!"
                """
            ), uncertain: uncertain)
        }
        .tint(Noora.primary)
    }
}
#endif

/// Plain, selectable diff text: repository content is never executed as a card.
struct ShipReview: View {
    let preview: ShipPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Review changes", systemImage: "doc.text.magnifyingglass").font(.title2.bold())
            Text(verbatim: preview.repository).font(.headline)
            LabeledContent("Push to") {
                Text(verbatim: preview.target_branch).font(.system(.callout, design: .monospaced))
            }
            Text(preview.mode == "direct"
                 ? "This pushes directly to the repository’s base branch."
                 : "This pushes to the thread’s branch. The base branch is not changed.")
                .font(.callout).foregroundStyle(Noora.labelSecondary)
            Text(verbatim: "\(preview.base_sha.prefix(12)) → \(preview.head_sha.prefix(12))")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(Noora.labelSecondary)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: preview.diff)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .defaultScrollAnchor(.topLeading)
            .background(Noora.backgroundSecondary, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("ship-diff")
        }
    }
}
