#if os(iOS) && targetEnvironment(simulator)
    import Foundation

    /// Signed-out fixtures for exercising the actual workspace and settings views.
    /// No operation falls through to credentials, HTTP or the production core.
    enum SettingsNavigationPreview {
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
                        name: "Preview",
                        server: "https://example.invalid",
                        handle: "preview",
                        personal: true,
                        rejected: false,
                        selected: personal
                    ),
                    AppAccount(
                        profile_id: "preview",
                        name: "Example Organization",
                        server: "https://example.invalid",
                        handle: "example",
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
                guard let tab = AppNavigation.Tab(rawValue: String(path.dropFirst())) else { throw unavailable }
                view.navigation = AppNavigation(tab: tab, path: path, revision: view.navigation.revision + 1)
                return [:]
            case "organizations": return ["organizations": []]
            case "cached_threads", "threads":
                return ["available": true, "threads": [], "next_cursor": NSNull()]
            case "snooze_options": return ["options": []]
            case "ai_subscriptions":
                return ["subscriptions": [["provider": "chatgpt", "connected": false, "login_available": false]]]
            case "mcp_servers":
                let organization = args["account_handle"] != nil
                return ["servers": [[
                    "id": "00000000-0000-4000-8000-000000000001",
                    "name": organization ? "Shared preview tools" : "Personal preview tools",
                    "url": "https://example.invalid/mcp", "connected": true,
                ]]]
            case "prompts": return ["prompts": [], "can_edit": false]
            case "presence", "presence_disconnect", "flush_outbox": return [:]
            default: throw unavailable
            }
        }

        private static var unavailable: AppClientError {
            AppClientError(message: "Simulated settings — no account or connection")
        }
    }
#endif
