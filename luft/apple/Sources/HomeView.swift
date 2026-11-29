import SwiftUI
import Network

/// Ephemeral network-only data; never part of a saved inbox or scene restoration.
struct HomeView: View {
    let client: AppClient
    var preview: String? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var data: [String: Any]?
    @State private var generation: UInt64?
    @State private var refresh = 0
    @State private var consumedRefresh = 0
    @State private var failed = false
    @State private var online = false
    @State private var monitor = NWPathMonitor()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    masthead(timeline.date)
                    if let data, online, scenePhase == .active, generation == client.view.generation {
                        if data["reason"] as? String == "sign_in_required" {
                            ContentUnavailableView("Welcome back", systemImage: "person.crop.circle", description: Text("Sign in again to load Home."))
                            Button("Sign In Again") {
                                guard preview == nil else { return }
                                guard let profile = client.view.active else { return }
                                Task { await client.signIn(server: profile.server, provider: "tuist") }
                            }.buttonStyle(.borderedProminent)
                        } else if data["status"] as? String == "unavailable" {
                            ContentUnavailableView("Briefing unavailable", systemImage: "doc.text", description: Text("Home is unavailable. You may need to connect your ChatGPT subscription in Profile."))
                        } else {
                            if data["status"] as? String == "refreshing" {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text("Updating your briefing…").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            if let expiry = data["expires_at_seconds"] as? Double, expiry > timeline.date.timeIntervalSince1970,
                               let snapshot = data["snapshot"] as? [String: Any],
                               let briefing = snapshot["briefing"] as? [String: Any] {
                                let lead = briefing["lead"] as? [String: Any]
                                let asks = briefing["asks"] as? [[String: Any]] ?? []
                                let updates = briefing["updates"] as? [[String: Any]] ?? []
                                if let lead { leadStory(lead) }
                                if !asks.isEmpty { stories(asks, title: "Also needs you", quiet: false) }
                                if !updates.isEmpty { stories(updates, title: "Worth knowing", quiet: true) }
                                if lead == nil, asks.isEmpty, updates.isEmpty {
                                    ContentUnavailableView("No highlights for now", systemImage: "leaf", description: Text("No highlights in this snapshot. Your threads may still need attention."))
                                }
                                if let rawDate = snapshot["generated_at"] as? String, let date = generatedDate(rawDate) {
                                    Text("Generated \(date.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .padding(.top, 8)
                                }
                            } else if data["expired"] as? Bool == true {
                                ContentUnavailableView("Time for a fresh look", systemImage: "arrow.clockwise", description: Text("Your Home snapshot expired. Refresh to generate a new one."))
                            } else {
                                ContentUnavailableView("Gathering the threads", systemImage: "doc.text", description: Text("Your Home is being prepared. Check back shortly."))
                            }
                        }
                    } else if failed || !online {
                        ContentUnavailableView("Let’s reconnect", systemImage: "wifi.slash", description: Text("Home needs a connection. Refresh to try again."))
                    } else {
                        ProgressView("Gathering the threads…").frame(maxWidth: .infinity, minHeight: 180)
                    }
                    if preview != nil {
                        Text("Simulated Home — no connection or account").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .onChange(of: timeline.date) { _, date in
                if let expiry = data?["expires_at_seconds"] as? Double, expiry <= date.timeIntervalSince1970 {
                    data?["snapshot"] = NSNull()
                    data?["status"] = "refreshing"
                    data?["expires_at_seconds"] = nil
                    data?["expired"] = true
                }
            }
        }
        .navigationTitle("Home")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { if preview != nil { showPreview() } else { refresh += 1 } }
                    .labelStyle(.iconOnly)
            }
        }
        .onAppear {
            if preview != nil { showPreview(); return }
            monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                Task { @MainActor in
                    online = path.status == .satisfied
                    if !online { data = nil }
                }
            }
            monitor.start(queue: DispatchQueue(label: "luft.home.connectivity"))
        }
        .onDisappear { monitor.cancel(); data = nil }
        .task(id: "\(client.view.generation)/\(scenePhase == .active)/\(client.view.navigation.tab == .home)/\(refresh)/\(online)") {
            guard preview == nil else { return }
            guard online, scenePhase == .active, client.view.navigation.tab == .home else { data = nil; return }
            let expected = client.view.generation
            if generation != expected { data = nil }
            var manual = refresh != consumedRefresh
            consumedRefresh = refresh
            while !Task.isCancelled {
                do {
                    let answer = try await client.call(manual ? "refresh_home" : "home", ["if_generation": expected])
                    guard !Task.isCancelled, expected == client.view.generation else { return }
                    manual = false
                    generation = expected
                    data = answer
                    failed = false
                    let seconds = answer["refresh_after_seconds"] as? Double ?? 60
                    try await Task.sleep(for: .seconds(seconds))
                } catch {
                    guard !Task.isCancelled, expected == client.view.generation else { return }
                    data = nil
                    failed = true
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
    }

    private func masthead(_ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "wind").font(.title2).foregroundStyle(Noora.primary).accessibilityHidden(true)
            }
            Text("Your briefing")
                .font(.largeTitle)
                .accessibilityAddTraits(.isHeader)
            Text("The threads worth picking up.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func leadStory(_ row: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Capsule().fill(Noora.primary).frame(width: 28, height: 3).accessibilityHidden(true)
                Text("Start here").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(verbatim: row["title"] as? String ?? "")
                .font(.title2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: row["summary"] as? String ?? "")
                .font(.body).fixedSize(horizontal: false, vertical: true)
            Text(reason(row["reason"] as? String)).font(.caption).foregroundStyle(.secondary)
            Button { open(row) } label: {
                Label("Open thread", systemImage: "arrow.right")
                    .frame(minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Noora.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func stories(_ rows: [[String: Any]], title: LocalizedStringKey, quiet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 20)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.bottom, 4)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                Button { open(row) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: row["title"] as? String ?? "")
                                .font(quiet ? .subheadline.weight(.semibold) : .headline)
                            Text(verbatim: row["summary"] as? String ?? "")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.vertical, 16)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open thread")
            }
        }
    }

    private func open(_ row: [String: Any]) {
        guard preview == nil, let path = row["path"] as? String else { return }
        Task { await client.perform("navigate", ["url": path]) }
    }

    /// Launch-only, signed-out preview. It renders this view's actual native rows.
    private func showPreview() {
        online = true
        generation = client.view.generation
        failed = preview == "failed"
        guard preview != "loading", preview != "failed" else { data = nil; return }
        let expiry = Date().addingTimeInterval(preview == "expired" ? -1 : 1800)
        let formatter = ISO8601DateFormatter()
        let examples: [[String: Any]] = [
            ["title": "Release review is waiting for you", "summary": "The build is ready. Your review is needed before the release can move forward.", "reason": "mention", "priority": "needs_you", "path": "/threads/00000000-0000-0000-0000-000000000001"],
            ["title": "Runner investigation", "summary": "This item is carried forward from the previous snapshot. Open the thread for its latest state.", "reason": "carry_forward", "priority": "needs_you", "path": "/threads/00000000-0000-0000-0000-000000000003"],
            ["title": "Cache rollout update", "summary": "The team has narrowed down the remaining validation work in the conversation you joined.", "reason": "participation", "priority": "worth_knowing", "path": "/threads/00000000-0000-0000-0000-000000000002"]
        ]
        let rows = preview == "empty" ? [] : preview == "updates" ? examples.filter { $0["priority"] as? String == "worth_knowing" } : examples
        data = ["status": preview == "refreshing" ? "refreshing" : preview == "unavailable" || preview == "sign_in" ? "unavailable" : "ready",
                "expires_at_seconds": expiry.timeIntervalSince1970,
                "snapshot": ["generated_at": formatter.string(from: Date()), "items": rows,
                             "briefing": ["lead": rows.first(where: { $0["priority"] as? String == "needs_you" }) as Any,
                                          "asks": Array(rows.filter { $0["priority"] as? String == "needs_you" }.dropFirst()),
                                          "updates": rows.filter { $0["priority"] as? String == "worth_knowing" }]]]
        if preview == "sign_in" { data?["reason"] = "sign_in_required" }
        if preview == "expired" { data?["expired"] = true }
    }

    private func generatedDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private func reason(_ value: String?) -> LocalizedStringKey {
        switch value {
        case "mention": "You were mentioned"
        case "participation": "You participated"
        default: "Carried forward"
        }
    }
}
