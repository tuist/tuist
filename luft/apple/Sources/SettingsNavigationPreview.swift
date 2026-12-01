#if os(iOS) && targetEnvironment(simulator)
    import Foundation

    /// Signed-out fixtures for exercising the actual workspace and settings views.
    /// No operation falls through to credentials, HTTP or the production core.
    @MainActor
    enum SettingsNavigationPreview {
        private static var personalServers: [[String: Any]] = [[
            "id": "00000000-0000-4000-8000-000000000001", "name": "Personal preview tools",
            "url": "https://example.invalid/mcp", "auth_method": "oauth", "connected": false,
        ]]
        static var requested: Bool {
            ProcessInfo.processInfo.arguments.contains("-LuftSettingsPreview")
        }

        static var session: AppSessionView {
            let personal = ProcessInfo.processInfo.arguments.contains("-LuftPersonalAccount")
            return AppSessionView(
                profiles: [AppProfile(
                    id: "preview", server: "https://example.invalid", handle: "preview", email: "preview@example.invalid",
                    rejected: false, push_enabled: false
                )],
                accounts: [
                    AppAccount(
                        profile_id: "preview",
                        name: "preview",
                        server: "https://example.invalid",
                        handle: "preview",
                        personal: true,
                        rejected: false,
                        selected: personal
                    ),
                    AppAccount(
                        profile_id: "preview",
                        name: "example",
                        server: "https://example.invalid",
                        handle: "preview",
                        personal: false,
                        rejected: false,
                        selected: !personal
                    ),
                ],
                active_profile_id: "preview", generation: 1,
                navigation: AppNavigation(tab: .ops, path: "/ops")
            )
        }

        static func call(_ operation: String, _ args: [String: Any], view: inout AppSessionView) throws -> [String: Any] {
            switch operation {
            case "navigate", "select_tab":
                let path = args["url"] as? String ?? "/\(args["tab"] as? String ?? "ops")"
                if path == "/threads/new" {
                    view.navigation = AppNavigation(
                        tab: .threads, compose: "text", path: path, revision: view.navigation.revision + 1
                    )
                    return [:]
                }
                if path == "/threads/preview-thread" {
                    view.navigation = AppNavigation(
                        tab: .threads, thread_id: "preview-thread", path: path, revision: view.navigation.revision + 1
                    )
                    return [:]
                }
                guard let tab = AppNavigation.Tab(rawValue: String(path.dropFirst())) else { throw unavailable }
                view.navigation = AppNavigation(tab: tab, path: path, revision: view.navigation.revision + 1)
                return [:]
            case "select_organization":
                guard let name = args["name"] as? String,
                      view.accounts.contains(where: { $0.name == name }) else { throw unavailable }
                view.accounts = view.accounts.map {
                    AppAccount(
                        profile_id: $0.profile_id, name: $0.name, server: $0.server, handle: $0.handle,
                        personal: $0.personal, rejected: $0.rejected, selected: $0.name == name
                    )
                }
                view.generation += 1
                return [:]
            case "organizations": return ["organizations": []]
            case "cached_threads", "threads":
                return ["available": true, "threads": [
                    ["id": "preview-thread", "title": "Review navigation", "section": "in_progress", "state": "running"],
                    ["id": "archived-thread", "title": "Previous discussion", "section": "archived"],
                ], "next_cursor": NSNull()]
            case "cached_thread", "thread":
                return [
                    "id": "preview-thread", "title": "Review navigation", "working": false, "state": "completed",
                    "messages": [[
                        "id": "preview-message", "role": "assistant",
                        "content": "Simulated thread — no account or connection. Personal settings belong in the sidebar.",
                    ]],
                ]
            case "snooze_options": return ["options": []]
            case "ai_subscriptions":
                return ["subscriptions": [["provider": "chatgpt", "connected": false, "login_available": false]]]
            case "mcp_servers":
                let organization = args["account_handle"] != nil
                if !organization { return ["servers": personalServers] }
                return ["servers": [[
                    "id": "00000000-0000-4000-8000-000000000001",
                    "name": organization ? "Shared preview tools" : "Personal preview tools",
                    "url": "https://example.invalid/mcp", "connected": true,
                ]]]
            case "add_mcp_server":
                let server: [String: Any] = [
                    "id": UUID().uuidString, "name": "Discovered preview tools",
                    "url": args["url"] as? String ?? "", "auth_method": "none", "connected": true,
                ]
                personalServers.append(server)
                return ["server": server]
            case "authorize_mcp_server":
                if let index = personalServers.firstIndex(where: { $0["id"] as? String == args["id"] as? String }) {
                    personalServers[index]["connected"] = true
                }
                return [:]
            case "remove_mcp_server":
                personalServers.removeAll { $0["id"] as? String == args["id"] as? String }
                return [:]
            case "prompts":
                guard args["account_handle"] as? String == "example" else {
                    throw AppClientError(message: "Prompt not found in this organization.")
                }
                return ["prompts": [[
                    "name": "ship", "title": "Ship", "body": "Simulated organization prompt", "standard": true,
                ]], "can_edit": false]
            case "presence", "presence_disconnect", "flush_outbox": return [:]
            default: throw unavailable
            }
        }

        private static var unavailable: AppClientError {
            AppClientError(message: "Simulated settings — no account or connection")
        }
    }
#endif
