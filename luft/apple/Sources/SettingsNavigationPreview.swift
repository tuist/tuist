#if os(macOS) || (os(iOS) && targetEnvironment(simulator))
    import Foundation

    /// Signed-out fixtures for exercising the actual workspace and settings views.
    /// No operation falls through to credentials, HTTP or the production core.
    @MainActor
    enum SettingsNavigationPreview {
        private static var personalServers: [[String: Any]] = [[
            "id": "00000000-0000-4000-8000-000000000001", "name": "Personal preview tools",
            "url": "https://example.invalid/mcp", "auth_method": "oauth", "connected": false,
        ]]
        private static var secondServers: [[String: Any]] = [[
            "id": "00000000-0000-4000-8000-000000000002", "name": "Alex's tools",
            "url": "https://example.invalid/alex/mcp", "auth_method": "none", "connected": true,
        ]]
        static var requested: Bool {
            #if os(macOS)
                // Distribution copies never impersonate a signed-in fixture account.
                guard Bundle.main.object(forInfoDictionaryKey: "LuftPreviewUpdatesEnabled") as? Bool != true else { return false }
            #endif
            return ProcessInfo.processInfo.arguments.contains("-LuftSettingsPreview")
        }

        static var session: AppSessionView {
            if ProcessInfo.processInfo.arguments.contains("-LuftSignedOut") {
                return AppSessionView()
            }
            let noOrganizations = ProcessInfo.processInfo.arguments.contains("-LuftNoOrganizations")
            let personal = noOrganizations || (ProcessInfo.processInfo.arguments.contains("-LuftPersonalAccount")
                && !ProcessInfo.processInfo.arguments.contains("-LuftOrganizationWorkspace"))
            return AppSessionView(
                profiles: [AppProfile(
                    id: "preview", server: "https://example.invalid", handle: "preview", email: "preview@example.invalid",
                    rejected: false, push_enabled: false
                ), AppProfile(
                    id: "alex", server: "https://example.invalid", handle: "alex", email: "alex@example.invalid",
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
                    AppAccount(
                        profile_id: "preview", name: "design", server: "https://example.invalid", handle: "preview",
                        personal: false, rejected: false, selected: false
                    ),
                    AppAccount(
                        profile_id: "alex", name: "alex-team", server: "https://example.invalid", handle: "alex",
                        personal: false, rejected: false, selected: false
                    ),
                ].filter { $0.personal || !noOrganizations },
                active_profile_id: "preview", generation: 1,
                navigation: AppNavigation(tab: .threads, path: "/threads")
            )
        }

        static func call(_ operation: String, _ args: [String: Any], view: inout AppSessionView) throws -> [String: Any] {
            let profileID = args["profile_id"] as? String ?? view.active_profile_id
            if let profileID, !view.profiles.contains(where: { $0.id == profileID }) {
                throw unavailable
            }
            switch operation {
            case "sign_out":
                view.profiles.removeAll { $0.id == profileID }
                view.accounts.removeAll { $0.profile_id == profileID }
                if view.active_profile_id == profileID {
                    view.active_profile_id = view.profiles.first?.id
                }
                return ["push_unregister_failed": false]
            case "navigate", "select_tab":
                let path = args["url"] as? String ?? "/\(args["tab"] as? String ?? "threads")"
                if path == "/threads/new" {
                    view.navigation = AppNavigation(
                        tab: .threads, compose: "text", path: path, revision: view.navigation.revision + 1
                    )
                    return [:]
                }
                let parts = path.split(separator: "/").map(String.init)
                if parts.count == 2, parts[0] == "threads" {
                    view.navigation = AppNavigation(
                        tab: .threads, thread_id: parts[1], path: path, revision: view.navigation.revision + 1
                    )
                    return [:]
                }
                if parts.count == 2, parts[0] == "lounges" || parts[0] == "dms" {
                    view.navigation = AppNavigation(
                        tab: parts[0] == "dms" ? .dms : .lounges,
                        lounge_id: parts[0] == "lounges" ? parts[1] : nil, dm_id: parts[0] == "dms" ? parts[1] : nil,
                        path: path, revision: view.navigation.revision + 1
                    )
                    return [:]
                }
                guard let tab = AppNavigation.Tab(rawValue: String(path.dropFirst())) else { throw unavailable }
                view.navigation = AppNavigation(tab: tab, path: path, revision: view.navigation.revision + 1)
                return [:]
            case "navigation_back":
                let tab = view.navigation.tab
                view.navigation = AppNavigation(tab: tab, path: "/\(tab.rawValue)", revision: view.navigation.revision + 1)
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
            case "lounges":
                func lounge(_ id: String, _ kind: String, _ title: String, unread: Int, message: String) -> [String: Any] {
                    [
                        "id": id, "kind": kind, "title": title, "members": [["id": 2, "handle": "alex", "online": true]],
                        "last_position": 1, "unread": unread,
                        "last_message": [
                            "id": "\(id)-message", "position": 1, "body": message,
                            "author": ["id": 2, "handle": "alex"], "mine": false,
                        ],
                    ]
                }
                return ["available": true, "lounges": [
                    lounge("preview-lounge", "lounge", "#releases", unread: 3, message: "Simulated lounge — no connection."),
                    lounge("preview-quiet", "lounge", "#design", unread: 0, message: "Simulated lounge — no connection."),
                ], "directs": [
                    lounge("preview-direct", "direct", "alex", unread: 1, message: "Simulated message — no connection."),
                ]]
            case "palette":
                let labels = args["labels"] as? [String: String] ?? [:]
                let query = args["query"] as? String ?? ""
                let destinations = ["home", "threads", "lounges", "dms", "profile"].map {
                    ["kind": "destination", "id": $0, "title": labels[$0] ?? $0, "url": "/\($0)"]
                }
                let found = plugins(view).map { plugin in
                    ["kind": "plugin", "id": plugin["id"] ?? "", "title": plugin["name"] ?? "", "icon": plugin["icon"] ?? ""]
                }
                let kind = args["kind"] as? String
                let items = destinations + found + [
                    ["kind": "thread", "id": "preview-thread", "title": "Review navigation", "url": "/threads/preview-thread"],
                    ["kind": "action", "id": "new_conversation", "title": labels["new_conversation"] ?? "New Thread", "url": "/threads/new"],
                ]
                return ["items": items.filter {
                    (kind == nil || $0["kind"] == kind)
                        && (query.isEmpty ? $0["kind"] != "plugin" : ($0["title"] ?? "").localizedCaseInsensitiveContains(query))
                }]
            case "cached_threads", "threads":
                return ["available": true, "threads": [
                    ["id": "preview-thread", "title": "Review navigation", "section": "in_progress", "state": "running"],
                    [
                        "id": "preview-tools", "title": "Find the slowest build targets", "section": "recent",
                        "state": "completed", "repository": "tuist/tuist",
                    ],
                    ["id": "preview-unavailable", "title": "Thread that can’t load", "section": "recent", "state": "failed"],
                    ["id": "archived-thread", "title": "Previous discussion", "section": "archived"],
                ], "next_cursor": NSNull()]
            case "cached_thread", "thread":
                switch args["id"] as? String {
                case "preview-unavailable": throw unavailable
                case "preview-tools": return toolThread
                default:
                    return [
                        "id": "preview-thread", "title": "Review navigation", "working": false, "state": "completed",
                        "messages": [[
                            "id": "preview-message", "role": "assistant",
                            "content": "Simulated thread — no account or connection.",
                        ]],
                    ]
                }
            case "lounge":
                guard let id = args["id"] as? String, id != "preview-quiet" else { throw unavailable }
                return loungeConversation(id)
            case "lounge_people":
                return ["people": [["id": 2, "handle": "alex", "online": true], ["id": 3, "handle": "sam", "online": false]]]
            case "snooze_options": return ["options": []]
            case "ai_subscriptions":
                return subscriptionList(profileID)
            case "connect_claude":
                subscriptions[profileID ?? "", default: []].append([
                    "id": UUID().uuidString.lowercased(), "provider": "claude", "name": NSNull(),
                    "account": NSNull(), "runs_threads": false,
                ])
                return subscriptionList(profileID)
            case "rename_ai_subscription":
                let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                if let index = subscriptions[profileID ?? ""]?.firstIndex(where: { $0["id"] as? String == args["id"] as? String }) {
                    subscriptions[profileID ?? ""]?[index]["name"] = name.isEmpty ? NSNull() : name
                }
                return subscriptionList(profileID)
            case "disconnect_ai_subscription":
                subscriptions[profileID ?? ""]?.removeAll { $0["id"] as? String == args["id"] as? String }
                return subscriptionList(profileID)
            case "model_routing":
                return routing(profileID)
            case "set_model_route":
                let route = args["route"] as? String ?? ""
                var saved = routes[route] ?? [:]
                for key in ["subscription_id", "model", "effort"] where args[key] != nil {
                    saved[key] = args[key] as? String
                    if key == "subscription_id" { saved["model"] = nil; saved["effort"] = nil }
                }
                routes[route] = saved
                return routing(profileID)
            case "mcp_servers":
                if args["account_handle"] as? String == "alex-team", profileID != "alex" {
                    throw unavailable
                }
                let organization = args["account_handle"] != nil
                if !organization {
                    return ["servers": profileID == "alex" ? secondServers : personalServers]
                }
                return ["servers": [[
                    "id": "00000000-0000-4000-8000-000000000001",
                    "name": args["account_handle"] as? String == "example" ? "Shared preview tools" : "Design preview tools",
                    "url": "https://example.invalid/mcp", "connected": true,
                ]]]
            case "add_mcp_server":
                guard let value = args["url"] as? String, let url = URL(string: value),
                      url.scheme == "https", url.host != nil
                else { throw AppClientError(message: "Enter the server's HTTPS URL.") }
                let server: [String: Any] = [
                    "id": UUID().uuidString, "name": "Discovered preview tools",
                    "url": args["url"] as? String ?? "", "auth_method": "none", "connected": true,
                ]
                if profileID == "alex" {
                    secondServers.append(server)
                } else {
                    personalServers.append(server)
                }
                return ["server": server]
            case "authorize_mcp_server":
                if let index = personalServers.firstIndex(where: { $0["id"] as? String == args["id"] as? String }) {
                    personalServers[index]["connected"] = true
                }
                return [:]
            case "remove_mcp_server":
                if profileID == "alex" {
                    secondServers.removeAll { $0["id"] as? String == args["id"] as? String }
                } else {
                    personalServers.removeAll { $0["id"] as? String == args["id"] as? String }
                }
                return [:]
            case "prompts":
                guard let handle = args["account_handle"] as? String, ["example", "design", "alex-team"].contains(handle),
                      handle != "alex-team" || profileID == "alex"
                else {
                    throw AppClientError(message: "Prompt not found in this organization.")
                }
                return ["prompts": [[
                    "name": handle == "example" ? "ship" : "review",
                    "title": handle == "example" ? "Ship" : "Review",
                    "body": "Simulated organization prompt", "standard": true,
                ]], "can_edit": false]
            case "cached", "read":
                guard args["operation"] as? String == "plugins" else { return [:] }
                return ["plugins": plugins(view)]
            case "plugin", "plugin_page", "plugin_query", "plugin_act", "plugin_form":
                return PluginPreview.call(operation, args)
            case "presence", "presence_disconnect", "flush_outbox": return [:]
            default: throw unavailable
            }
        }

        /// Subscriptions per profile, as the core lists them: two ChatGPT
        /// accounts, one named, for the preview profile.
        private static var subscriptions: [String: [[String: Any]]] = [
            "preview": [
                [
                    "id": "00000000-0000-4000-8000-00000000000a", "provider": "chatgpt", "name": "Work",
                    "account": "preview@example.invalid", "runs_threads": true,
                ],
                [
                    "id": "00000000-0000-4000-8000-00000000000b", "provider": "chatgpt", "name": NSNull(),
                    "account": "personal@example.invalid", "runs_threads": false,
                ],
            ],
            "alex": [[
                "id": "00000000-0000-4000-8000-00000000000c", "provider": "chatgpt", "name": NSNull(),
                "account": "alex@example.invalid", "runs_threads": true,
            ]],
        ]

        private static func subscriptionList(_ profileID: String?) -> [String: Any] {
            [
                "subscriptions": subscriptions[profileID ?? ""] ?? [],
                "available": [["provider": "claude"], ["provider": "chatgpt"]],
            ]
        }

        /// Each route's pins, nil for Auto, shaped the way the core shapes them.
        private static var routes: [String: [String: String?]] = [:]

        private static func routing(_ profileID: String?) -> [String: Any] {
            let chatgpt = (subscriptions[profileID ?? ""] ?? []).filter { $0["provider"] as? String == "chatgpt" }
            let label = { (item: [String: Any]) in
                (item["name"] as? String) ?? (item["account"] as? String) ?? "ChatGPT"
            }
            let models: [(String, String, [String])] = [
                ("gpt-6-sol", "GPT-6 Sol", ["minimal", "low", "medium", "high", "xhigh"]),
                ("gpt-6-astra", "GPT-6 Astra", ["low", "medium", "high", "xhigh"]),
                ("gpt-6-luna", "GPT-6 Luna", ["minimal", "low", "medium"]),
            ]
            let effortLabel = { (id: String) in id == "xhigh" ? "Extra High" : id.prefix(1).uppercased() + id.dropFirst() }
            let shaped = [("threads", "New Threads", "Threads keep what they started on."),
                          ("home", "Home Briefing", "Writes the summary at the top of Home.")].map { route, title, detail in
                let pin = routes[route] ?? [:]
                let subscription = (pin["subscription_id"] ?? nil)
                let model = (pin["model"] ?? nil)
                let effort = (pin["effort"] ?? nil)
                let allowed = route == "home" ? ["minimal", "low", "medium"] : ["minimal", "low", "medium", "high", "xhigh"]
                let runs = models.first { $0.0 == (model ?? "gpt-6-sol") }?.2 ?? allowed
                let subscriptionLabel = chatgpt.first { $0["id"] as? String == subscription }.map(label)
                    ?? chatgpt.first.map(label) ?? "ChatGPT"
                let modelLabel = models.first { $0.0 == (model ?? "gpt-6-sol") }?.1 ?? "GPT-6 Sol"
                return [
                    "route": route, "title": title, "detail": detail,
                    "summary": "\(subscriptionLabel) · \(modelLabel) · \(effortLabel(effort ?? "low"))",
                    "warning": NSNull(),
                    "subscription_id": subscription.map { $0 as Any } ?? NSNull(),
                    "model": model.map { $0 as Any } ?? NSNull(),
                    "effort": effort.map { $0 as Any } ?? NSNull(),
                    "subscriptions": [[
                        "id": NSNull(), "label": "Auto (\((chatgpt.first?["name"] as? String) ?? "ChatGPT"))",
                        "detail": chatgpt.first?["account"] ?? NSNull(),
                    ]] + chatgpt.map {
                        ["id": $0["id"] ?? NSNull(), "label": ($0["name"] as? String) ?? "ChatGPT", "detail": $0["account"] ?? NSNull()]
                    },
                    "models": [["id": NSNull(), "label": "Auto (GPT-6 Sol)"]] + models.map { ["id": $0.0, "label": $0.1] },
                    "efforts": [["id": NSNull(), "label": "Auto (Low)"]]
                        + allowed.filter { runs.contains($0) }.map { ["id": $0, "label": effortLabel($0)] },
                ] as [String: Any]
            }
            return ["available": !chatgpt.isEmpty, "routes": shaped]
        }

        /// Only the sample organization has plugins.
        private static func plugins(_ view: AppSessionView) -> [[String: String]] {
            guard view.accounts.contains(where: { $0.selected && $0.name == "example" }) else { return [] }
            return [
                ["id": "accounts", "name": "Accounts", "icon": "people"],
                ["id": "feedback", "name": "Customer feedback from the support inbox", "icon": "chat"],
                ["id": "roadmap", "name": "Roadmap", "icon": "calendar"],
                ["id": "sales", "name": "Sales pipeline", "icon": "chart"],
            ]
        }

        /// A thread with a prompt, tool calls, a plan, Markdown and suggested replies.
        private static var toolThread: [String: Any] {
            func tool(_ id: String, _ name: String, _ output: String) -> [String: Any] {
                [
                    "id": id, "role": "tool", "content": output, "toolName": name, "toolStatus": "complete",
                    "toolResult": ["text": output, "preview": output, "raw": output],
                ]
            }
            return [
                "id": "preview-tools", "title": "Find the slowest build targets", "working": false, "state": "completed",
                "repository": "tuist/tuist", "branch": "main", "provider": "ChatGPT", "model": "GPT-6 Sol",
                "goal": "Which targets slow our builds down this week?", "can_ship": true,
                "suggestions": ["Investigate the cache misses", "Run the tests"],
                "suggestion_icons": ["Investigate the cache misses": "investigate", "Run the tests": "test"],
                "messages": [
                    ["id": "tools-prompt", "role": "user", "content": "Which targets slow our builds down this week?"],
                    [
                        "id": "tools-plan", "role": "assistant", "content": "",
                        "progress": [
                            "steps": [
                                ["title": "Read this week’s build runs", "status": "completed"],
                                ["title": "Rank targets by build time", "status": "completed"],
                                ["title": "Summarize the slowest", "status": "pending"],
                            ],
                            "completed": 2, "total": 3, "active": false,
                        ],
                    ],
                    tool("tools-one", "Bash", "Build succeeded.\n" + String(repeating: "Checked target successfully.\n", count: 12)),
                    tool("tools-two", "tuist_list_build_runs", "{\"build_runs\": 24}"),
                    [
                        "id": "tools-answer", "role": "assistant",
                        "content": "## Slowest targets\n\n1. **TuistKit** takes 412 s\n2. `TuistServer` takes 188 s\n\nBoth miss the cache.",
                    ],
                ],
            ]
        }

        private static func loungeConversation(_ id: String) -> [String: Any] {
            let direct = id == "preview-direct"
            func message(_ position: Int, _ body: String, mine: Bool) -> [String: Any] {
                [
                    "id": "\(id)-\(position)", "position": position, "body": body, "mine": mine,
                    "author": ["id": mine ? 1 : 2, "handle": mine ? "preview" : "alex", "online": true],
                    "inserted_at": "2026-12-22T09:0\(position):00Z",
                ]
            }
            return [
                "id": id, "kind": direct ? "direct" : "lounge", "title": direct ? "alex" : "#releases",
                "topic": direct ? NSNull() : "What ships next", "members": [["id": 2, "handle": "alex", "online": true]],
                "last_position": 3, "unread": 0,
                "messages": [
                    message(1, "The release candidate is ready.", mine: false),
                    message(2, "Notes are in `CHANGELOG.md`.", mine: false),
                    message(3, "Thanks, I’ll review it this morning.", mine: true),
                ],
            ]
        }

        private static var unavailable: AppClientError {
            AppClientError(message: "Simulated settings — no account or connection")
        }
    }
#endif
