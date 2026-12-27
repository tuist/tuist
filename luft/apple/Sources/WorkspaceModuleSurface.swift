#if os(iOS)
    import NativeShell
    import SwiftUI

    /// Source-only native renderer for installed modules and plugins' screens. Generated
    /// conversation cards never use this surface or its data bridge. The host owns authorization.
    struct WorkspaceModuleSurface: UIViewRepresentable {
        let source: String
        /// JSON the source starts with; a later one arrives as `event`.
        let state: String
        let event: String
        /// What the source may ask of the app, by name. Nothing else is reachable.
        let commands: [String: (Any?) async throws -> Any?]
        let failure: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIView(context: Context) -> NshAppView {
            let view = NshAppView()
            let coordinator = context.coordinator
            view.limits = NshLimits(memoryMB: 32, loadBudget: 1, callBudget: 0.25, maxNodes: 4000)
            view.storageDirectory = coordinator.directory.appendingPathComponent("storage")
            view.onError = { _ in DispatchQueue.main.async { failure() } }
            for (name, command) in commands {
                view.handle(name) { data in try await command(data) }
            }
            coordinator.commands = Array(commands.keys)
            do {
                let capabilities = try JSONSerialization.data(withJSONObject: ["host": commands.keys.sorted()])
                try view.grantCapabilities(String(decoding: capabilities, as: UTF8.self))
                try FileManager.default.createDirectory(at: coordinator.directory, withIntermediateDirectories: true)
                try capabilities.write(to: coordinator.directory.appendingPathComponent("capabilities.json"))
                let bundle = coordinator.directory.appendingPathComponent("bundle.js")
                view.params = try JSONSerialization.jsonObject(with: Data(state.utf8)) as? [String: Any] ?? [:]
                coordinator.state = state
                try Data(source.utf8).write(to: bundle)
                try view.loadBundle(at: bundle)
            } catch {
                DispatchQueue.main.async { failure() }
            }
            return view
        }

        func updateUIView(_ view: NshAppView, context: Context) {
            guard context.coordinator.state != state,
                  let snapshot = try? JSONSerialization.jsonObject(with: Data(state.utf8)) else { return }
            context.coordinator.state = state
            view.send(event, snapshot)
        }

        static func dismantleUIView(_ view: NshAppView, coordinator: Coordinator) {
            view.onError = nil
            for name in coordinator.commands {
                view.removeHandler(name)
            }
            try? FileManager.default.removeItem(at: coordinator.directory)
        }

        final class Coordinator {
            var state = ""
            var commands: [String] = []
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("luft-workspace-" + UUID().uuidString)
        }
    }
#endif
