import SwiftUI

/// One choice for a route's subscription, model or effort, as `model_routing`
/// lists it. Auto, Luft's default, has the empty ID.
struct ModelRouteChoice: Hashable {
    let id: String
    let label: String
    /// A subscription's account, shown under its name.
    let detail: String?

    init(_ json: [String: Any]) {
        id = json["id"] as? String ?? ""
        label = json["label"] as? String ?? ""
        detail = json["detail"] as? String
    }
}

/// A route, such as new threads or the Home briefing, with what it runs on
/// and the choices for it, shaped by the core.
struct ModelRoute: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let summary: String
    let warning: String?
    let subscription: String
    let model: String
    let effort: String
    let subscriptions: [ModelRouteChoice]
    let models: [ModelRouteChoice]
    let efforts: [ModelRouteChoice]

    init(_ json: [String: Any]) {
        let choices = { (key: String) in (json[key] as? [[String: Any]] ?? []).map(ModelRouteChoice.init) }
        id = json["route"] as? String ?? ""
        title = json["title"] as? String ?? ""
        detail = json["detail"] as? String ?? ""
        summary = json["summary"] as? String ?? ""
        warning = json["warning"] as? String
        subscription = json["subscription_id"] as? String ?? ""
        model = json["model"] as? String ?? ""
        effort = json["effort"] as? String ?? ""
        subscriptions = choices("subscriptions")
        models = choices("models")
        efforts = choices("efforts")
    }
}

/// What `model_routing` answers: each route, and whether a ChatGPT
/// subscription is connected for routes to pick from.
struct ModelRouting: Equatable {
    let available: Bool
    let routes: [ModelRoute]

    init(_ data: [String: Any]) {
        available = data["available"] as? Bool ?? false
        routes = (data["routes"] as? [[String: Any]] ?? []).map(ModelRoute.init)
    }
}

/// Profile's model routing: which ChatGPT subscription, model and reasoning
/// effort each part of Luft runs on. One row per route, which opens its
/// choices. `AISubscriptionsSection` loads it with the subscriptions, since
/// routes pick from them, and shows it only once a ChatGPT one is connected.
struct ModelRoutingSection: View {
    let client: AppClient
    let routes: [ModelRoute]
    /// Takes the routing a change answers with.
    let changed: (ModelRouting) -> Void
    @Environment(\.settingsProfileID) private var profileID
    @State private var saving: String?
    #if os(macOS)
        @State private var selected: ModelRoute?
    #endif

    var body: some View {
        Section {
            ForEach(routes) { row($0) }
        } header: {
            Text("Model Routing")
        } footer: {
            Text("Auto follows Luft's defaults. A route never switches to another subscription: if the one it uses is disconnected, it stops until you choose another.")
        }
        #if os(macOS)
        .sheet(item: $selected) { details($0) }
        #endif
    }

    @ViewBuilder private func row(_ route: ModelRoute) -> some View {
        #if os(macOS)
            LabeledContent {
                Button("Change…") { selected = route }
                    .accessibilityLabel(Text("Change \(route.title)"))
            } label: {
                label(route)
            }
        #else
            NavigationLink { details(route) } label: { label(route) }
        #endif
    }

    private func label(_ route: ModelRoute) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: route.title)
            if route.warning != nil {
                Label("Subscription disconnected", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Noora.labelDestructive)
            } else {
                Text(verbatim: route.summary)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func details(_ route: ModelRoute) -> some View {
        ModelRouteDetails(
            route: routes.first(where: { $0.id == route.id }) ?? route,
            saving: saving == route.id
        ) { key, value in
            await set(route, key, value)
        }
    }

    private func set(_ route: ModelRoute, _ key: String, _ value: String) async {
        saving = route.id
        defer { saving = nil }
        do {
            try changed(ModelRouting(await client.call(
                "set_model_route",
                ["route": route.id, key: value.isEmpty ? NSNull() : value],
                profileID: profileID
            )))
        } catch {
            client.error = error.localizedDescription
        }
    }
}

/// One route's choices: its subscription, model and reasoning effort, each
/// saved as soon as it is picked.
private struct ModelRouteDetails: View {
    let route: ModelRoute
    let saving: Bool
    let set: (String, String) async -> Void
    #if os(macOS)
        @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: route.title).font(.headline)
                Form {
                    choices
                }
                .formStyle(.columns)
                Text(verbatim: footer).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    if saving {
                        ProgressView().controlSize(.small)
                    }
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 480)
        #else
            Form {
                if let warning = route.warning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Noora.labelDestructive)
                    }
                    .listRowBackground(Noora.backgroundTertiary)
                }
                Section {
                    choices
                } footer: {
                    Text(verbatim: footer)
                }
                .listRowBackground(Noora.backgroundTertiary)
            }
            .scrollContentBackground(.hidden)
            .background(Noora.backgroundPrimary)
            .navigationTitle(route.title)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var footer: String {
        [route.detail, route.warning].compactMap(\.self).joined(separator: " ")
    }

    @ViewBuilder private var choices: some View {
        picker("Subscription", "subscription_id", route.subscription, route.subscriptions)
        picker("Model", "model", route.model, route.models)
        picker("Reasoning Effort", "effort", route.effort, route.efforts)
    }

    @ViewBuilder private func picker(
        _ title: LocalizedStringKey,
        _ key: String,
        _ selected: String,
        _ choices: [ModelRouteChoice]
    ) -> some View {
        let selection = Binding(
            get: { selected },
            set: { value in Task { await set(key, value) } }
        )
        if choices.contains(where: { $0.detail != nil }) {
            // A Picker's menu shows only each item's first line, so subscriptions,
            // whose account emails are too long for a menu title, use a menu of
            // toggles: a checked item, its name, and the account as its subtitle.
            LabeledContent(title) {
                Menu {
                    ForEach(choices, id: \.id) { choice in
                        Toggle(isOn: Binding(
                            get: { selection.wrappedValue == choice.id },
                            set: { if $0 { selection.wrappedValue = choice.id } }
                        )) {
                            Text(verbatim: choice.label)
                            if let detail = choice.detail {
                                Text(verbatim: detail)
                            }
                        }
                    }
                } label: {
                    #if os(macOS)
                        // macOS draws the pop-up indicator itself.
                        Text(verbatim: choices.first { $0.id == selected }?.label ?? "")
                    #else
                        HStack(spacing: 4) {
                            Text(verbatim: choices.first { $0.id == selected }?.label ?? "")
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        }
                    #endif
                }
                #if os(macOS)
                .frame(width: Self.popUpWidth)
                #endif
                .accessibilityValue(Text(verbatim: choices.first { $0.id == selected }?.label ?? ""))
            }
            .disabled(saving)
        } else {
            Picker(title, selection: selection) {
                ForEach(choices, id: \.id) { choice in
                    Text(verbatim: choice.label).tag(choice.id)
                }
            }
            .pickerStyle(.menu)
            #if os(macOS)
            .frame(width: Self.popUpWidth)
            #endif
            .disabled(saving)
        }
    }

    /// One width for the three pop-ups, so the column reads as one.
    private static let popUpWidth: CGFloat = 220
}
