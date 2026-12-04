import SwiftUI

/// Shipping stays in the conversation. The server supplies the durable outcome;
/// completing an agent response alone never produces a Shipped badge.
struct ShipStatusView: View {
    let status: String
    let busy: Bool
    let canArchive: Bool
    let archive: () -> Void
    let reconcile: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            switch status {
            case "shipped":
                Label("Shipped", systemImage: "checkmark.circle")
                Spacer()
                if canArchive { Button("Archive", action: archive) }
            case "shipping":
                ProgressView().controlSize(.small)
                Text("Shipping…")
                Spacer()
            case "outcome_unknown":
                Label("Push outcome unknown", systemImage: "questionmark.circle")
                Spacer()
                if let reconcile { Button("Check push status", action: reconcile) }
            default:
                Label("Ship incomplete", systemImage: "exclamationmark.circle")
                Spacer()
            }
        }
        .font(.callout)
        .foregroundStyle(Noora.labelSecondary)
        .disabled(busy)
        .accessibilityIdentifier("ship-status")
    }
}

#if targetEnvironment(simulator) || os(macOS)
struct ShipScreenPreview: View {
    private var status: String {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-LuftShipUnknown") { return "outcome_unknown" }
        if args.contains("-LuftShipWorking") { return "shipping" }
        if args.contains("-LuftShipIncomplete") { return "incomplete" }
        return "shipped"
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Local preview · No remote push").font(.caption)
                Text("Ship runs in the conversation").font(.headline)
                Text("The organization’s Ship prompt appears as a message. The agent checks the changes and prepares publication.")
                Spacer()
                ShipStatusView(status: status, busy: false, canArchive: true, archive: {}, reconcile: {})
            }
            .padding()
            .background(Noora.backgroundPrimary)
            .navigationTitle("Ship")
        }
        .tint(Noora.primary)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 360)
        #endif
    }
}
#endif
