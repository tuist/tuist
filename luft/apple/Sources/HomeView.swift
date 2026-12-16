import SwiftUI

/// The core keeps the last briefing per account; it is never part of scene restoration.
struct HomeView: View {
    let client: AppClient
    var preview: String? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var previewData: [String: Any]?
    @State private var generation: UInt64?

    private var data: [String: Any]? { preview == nil ? client.home : previewData }
    private var failed: Bool { preview == nil ? client.homeFailed : preview == "failed" }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            #if os(iOS)
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(timeline.date, format: .dateTime.weekday(.wide).month(.wide).day())
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        content(at: timeline.date)
                    }
                    // The full height lets empty states center in the space below the date.
                    .frame(maxWidth: 680, minHeight: max(0, viewport.size.height - 30), alignment: .topLeading)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
            }
            #else
            VStack(spacing: 28) {
                masthead(timeline.date)
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            content(at: timeline.date)
                        }
                        .frame(maxWidth: 680, minHeight: max(0, viewport.size.height - 40), alignment: .topLeading)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 40)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
            }
            #endif
        }
        .navigationTitle("Home")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .onAppear { if preview != nil { showPreview() } }
    }

    @ViewBuilder private func content(at date: Date) -> some View {
        let current = scenePhase == .active && (preview == nil ? client.homeGeneration : generation) == client.view.generation
            ? data : nil
        let reason = current?["reason"] as? String
        if reason == "sign_in_required" {
            ContentUnavailableView {
                Label("Welcome Back", systemImage: "person.crop.circle")
            } description: {
                Text("Sign in again to load Home.")
            } actions: {
                Button("Sign In Again") {
                    guard preview == nil, let profile = client.view.active else { return }
                    Task { await client.signIn(server: profile.server, provider: "tuist") }
                }.buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let snapshot = current?["snapshot"] as? [String: Any],
                  let briefing = snapshot["briefing"] as? [String: Any] {
            if let note = staleNote(current, reason: reason, at: date) {
                Label(note, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            let lead = briefing["lead"] as? [String: Any]
            let asks = briefing["asks"] as? [[String: Any]] ?? []
            let updates = briefing["updates"] as? [[String: Any]] ?? []
            if let opener = briefing["opener"] as? String {
                Text(verbatim: opener)
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if os(iOS)
            if let lead { featuredStory(lead) }
            #else
            if let lead { leadStory(lead) }
            #endif
            if !asks.isEmpty { stories(asks, title: "Also Needs You", quiet: false) }
            if !updates.isEmpty { stories(updates, title: "Worth Knowing", quiet: true) }
            if lead == nil, asks.isEmpty, updates.isEmpty {
                #if os(iOS)
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Highlights for Now").font(.title2.weight(.semibold))
                    Text("Your threads may still need attention.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 24).fill(Noora.primary.opacity(0.08))
                }
                #else
                ContentUnavailableView("No Highlights for Now", systemImage: "leaf", description: Text("No highlights in this snapshot. Your threads may still need attention."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            }
        } else if current?["status"] as? String == "unavailable" || reason != nil {
            unavailable(reason)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if failed {
            reconnect
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            #if os(iOS)
            Text("Preparing your briefing…")
                .foregroundStyle(.secondary)
            #else
            placeholder
            #endif
        }
        if preview != nil {
            Text("Simulated Home — no connection or account").font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    /// Why there is no briefing, with the way to fix it when the person can.
    @ViewBuilder private func unavailable(_ reason: String?) -> some View {
        switch reason {
        case "chatgpt_not_connected", "chatgpt_reconnect":
            let connect = reason == "chatgpt_not_connected"
            ContentUnavailableView {
                if connect {
                    Label("Connect ChatGPT", systemImage: "link")
                } else {
                    Label("Reconnect ChatGPT", systemImage: "arrow.triangle.2.circlepath")
                }
            } description: {
                Text(connect
                     ? "Home uses your ChatGPT subscription to prepare your briefing. Connect it in Profile."
                     : "Your ChatGPT connection stopped working. Reconnect it in Profile to get your briefing.")
            } actions: {
                Button("Open Profile") {
                    guard preview == nil else { return }
                    Task { await client.perform("navigate", ["url": "/profile"]) }
                }.buttonStyle(.borderedProminent)
            }
        default:
            ContentUnavailableView("Briefing Unavailable", systemImage: "doc.text", description: Text("Your briefing couldn’t be prepared. Luft will try again shortly."))
        }
    }

    /// Why a briefing on screen may be out of date.
    private func staleNote(_ data: [String: Any]?, reason: String?, at date: Date) -> LocalizedStringKey? {
        switch reason {
        case "chatgpt_not_connected": return "Connect ChatGPT in Profile to update this briefing."
        case "chatgpt_reconnect": return "Reconnect ChatGPT in Profile to update this briefing."
        case "generation_failed": return "This briefing couldn’t be updated. Luft will try again shortly."
        default: break
        }
        guard data?["status"] as? String != "refreshing" else { return nil }
        let expired = (data?["expires_at_seconds"] as? Double).map { $0 <= date.timeIntervalSince1970 } ?? false
        return data?["stale"] as? Bool == true || expired ? "This briefing may be out of date. Luft will update it when it can." : nil
    }

    private var reconnect: some View {
        ContentUnavailableView("Let’s Reconnect", systemImage: "wifi.slash", description: Text("Home will update when you’re connected again."))
    }

    /// Only the first fetch or an expired briefing needs a placeholder. Refreshes never replace content.
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoundedRectangle(cornerRadius: 4).frame(width: 100, height: 12)
            RoundedRectangle(cornerRadius: 4).frame(height: 24)
            RoundedRectangle(cornerRadius: 4).frame(height: 16)
            RoundedRectangle(cornerRadius: 4).frame(height: 16).padding(.trailing, 60)
        }
        .foregroundStyle(.quaternary)
        .padding(.vertical, 8)
        .accessibilityHidden(true)
    }

    private func masthead(_ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                #if os(iOS)
                    Image(systemName: "wind").font(.title2).foregroundStyle(Noora.primary).accessibilityHidden(true)
                #endif
            }
            // The toolbar already titles the page Home; a second large title would repeat it.
            Text("The threads worth picking up.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func leadStory(_ row: [String: Any]) -> some View {
        let (label, symbol): (LocalizedStringKey, String) = switch row["lead_kind"] as? String {
        case "decision": ("Review Decision", "checkmark.circle")
        case "blocker": ("Unblock", "link")
        default: ("Start Here", "wind")
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Noora.primary).accessibilityHidden(true)
                Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(verbatim: row["title"] as? String ?? "")
                .font(.title2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: row["summary"] as? String ?? "")
                .font(.body).fixedSize(horizontal: false, vertical: true)
            Text(reason(row["reason"] as? String)).font(.caption).foregroundStyle(.secondary)
            Button { open(row) } label: {
                Label("Open Thread", systemImage: "arrow.right")
                    .frame(minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Noora.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    #if os(iOS)
    private func featuredStory(_ row: [String: Any]) -> some View {
        let (label, symbol, tint): (LocalizedStringKey, String, Color) = switch row["lead_kind"] as? String {
        case "decision": ("Review Decision", "checkmark.circle", Noora.primary)
        case "blocker": ("Unblock", "link", Noora.labelDestructive)
        default: ("Start Here", "wind", Noora.primary)
        }
        return Button { open(row) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(label).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 12)
                    Image(systemName: symbol)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
                Text(verbatim: row["title"] as? String ?? "")
                    .font(.title.weight(.semibold))
                Text(verbatim: row["summary"] as? String ?? "")
                    .foregroundStyle(.secondary)
                Text(reason(row["reason"] as? String))
                    .font(.caption).foregroundStyle(.secondary)
                Divider().padding(.top, 4)
                HStack {
                    Text("Open Thread").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 12)
                    Image(systemName: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .flipsForRightToLeftLayoutDirection(true)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.primary)
            .padding(20)
            .background {
                RoundedRectangle(cornerRadius: 24).fill(
                    .linearGradient(colors: [tint.opacity(0.20), tint.opacity(0.06)],
                                    startPoint: .topTrailing, endPoint: .bottomLeading)
                )
            }
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
    }
    #endif

    private func stories(_ rows: [[String: Any]], title: LocalizedStringKey, quiet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(iOS)
            Text(title).font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader).padding(.bottom, 4)
            #else
            Divider().padding(.bottom, 20)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.bottom, 4)
            #endif
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                storyRow(row, quiet: quiet)
                    #if os(macOS)
                    .padding(.vertical, 16)
                    #endif
            }
        }
    }

    private func storyRow(_ row: [String: Any], quiet: Bool) -> some View {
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
                    .accessibilityHidden(true)
            }
            #if os(iOS)
            .padding(.vertical, 10)
            #endif
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the thread")
    }

    private func open(_ row: [String: Any]) {
        guard preview == nil, let path = row["path"] as? String else { return }
        Task { await client.perform("navigate", ["url": path]) }
    }

    /// Launch-only, signed-out preview. It renders this view's actual native rows.
    private func showPreview() {
        generation = client.view.generation
        guard preview != "loading", preview != "failed" else { previewData = nil; return }
        let expiry = Date().addingTimeInterval(preview == "expired" ? -1 : 1800)
        let formatter = ISO8601DateFormatter()
        let examples: [[String: Any]] = [
            ["title": "Release review is waiting for you", "summary": "The build is ready. Your review is needed before the release can move forward.", "reason": "mention", "priority": "needs_you", "path": "/threads/00000000-0000-0000-0000-000000000001"],
            ["title": "Runner investigation", "summary": "This item is carried forward from the previous snapshot. Open the thread for its latest state.", "reason": "carry_forward", "priority": "needs_you", "path": "/threads/00000000-0000-0000-0000-000000000003"],
            ["title": "Cache rollout update", "summary": "The team has narrowed down the remaining validation work in the conversation you joined.", "reason": "participation", "priority": "worth_knowing", "path": "/threads/00000000-0000-0000-0000-000000000002"]
        ]
        let rows = preview == "empty" || preview == "refreshing_empty" ? [] : preview == "updates" ? examples.filter { $0["priority"] as? String == "worth_knowing" } : examples
        let unavailable = ["unavailable", "sign_in", "not_connected", "reconnect_empty"].contains(preview)
        previewData = ["status": preview == "refreshing" || preview == "refreshing_empty" || preview == "generating" ? "refreshing" : unavailable ? "unavailable" : "ready",
                "expires_at_seconds": expiry.timeIntervalSince1970,
                "snapshot": ["generated_at": formatter.string(from: Date()), "items": rows,
                             "briefing": ["lead": rows.first(where: { $0["priority"] as? String == "needs_you" }) as Any,
                                          "asks": Array(rows.filter { $0["priority"] as? String == "needs_you" }.dropFirst()),
                                          "updates": rows.filter { $0["priority"] as? String == "worth_knowing" }]]]
        if preview == "sign_in" { previewData?["reason"] = "sign_in_required" }
        if preview == "generating" || unavailable { previewData?["snapshot"] = nil; previewData?["expires_at_seconds"] = nil }
        if preview == "not_connected" { previewData?["reason"] = "chatgpt_not_connected" }
        if preview == "reconnect_empty" || preview == "reconnect" { previewData?["reason"] = "chatgpt_reconnect" }
        if preview == "stale" { previewData?["stale"] = true }
        if preview == "decision" || preview == "blocker",
           var snapshot = previewData?["snapshot"] as? [String: Any],
           var briefing = snapshot["briefing"] as? [String: Any],
           var lead = briefing["lead"] as? [String: Any] {
            lead["lead_kind"] = preview
            if preview == "blocker" {
                lead["title"] = "Runner check is blocking the rollout"
                lead["summary"] = "The team needs you to confirm the runner is healthy before rolling out the build."
            }
            briefing["lead"] = lead
            briefing["opener"] = preview == "decision"
                ? "The release is ready. The team needs your go-ahead."
                : "The rollout is waiting on one runner check."
            snapshot["briefing"] = briefing
            previewData?["snapshot"] = snapshot
        }
    }

    private func reason(_ value: String?) -> LocalizedStringKey {
        switch value {
        case "mention": "You were mentioned"
        case "participation": "You participated"
        default: "Carried forward"
        }
    }
}
