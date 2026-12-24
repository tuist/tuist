#if os(macOS) || (os(iOS) && targetEnvironment(simulator))
    import Foundation

    /// The sample organization's one plugin with records, for `SettingsNavigationPreview`. It
    /// answers like the core's plugin operations. `-LuftPluginScreen <bundle.js>` gives it a
    /// screen of its own, built by `nsh` with the server's kit.
    @MainActor
    enum PluginPreview {
        private static var tickets: [[String: Any]] = [
            [
                "id": "00000000-0000-4000-8000-000000000101", "title": "Login shows a blank page", "status": "open", "urgent": true, "due": "2027-01-08",
                "body": "People see a blank page after signing in.\nIt started this morning.",
            ],
            ["id": "00000000-0000-4000-8000-000000000102", "title": "Export misses the last row", "status": "open", "due": "2027-01-15"],
            ["id": "00000000-0000-4000-8000-000000000103", "title": "Rename a workspace", "status": "closed", "urgent": false],
        ]

        private static func field(_ position: Int, _ title: String, _ type: String, required: Bool = false) -> [String: Any] {
            var field: [String: Any] = ["position": position, "title": title, "type": type, "required": required]
            if type == "enum" { field["values"] = ["open", "closed"] }
            return field
        }

        private static let form: [String: [String: Any]] = [
            "title": field(0, "Title", "string", required: true), "body": field(1, "Details", "text"),
            "status": field(2, "Status", "enum"), "due": field(3, "Due", "date"), "urgent": field(4, "Urgent", "boolean"),
        ]
        private static let actions: [String: [String: Any]] = [
            "create": ["position": 0, "title": "Create Ticket", "input": form],
            "edit": ["position": 1, "title": "Edit", "record": "tickets", "input": form],
            "close": ["position": 2, "title": "Close", "record": "tickets", "input": [String: Any]()],
            "remove": ["position": 3, "title": "Delete", "record": "tickets", "destructive": true, "input": [String: Any]()],
        ]

        static func call(_ operation: String, _ args: [String: Any]) -> [String: Any] {
            guard args["id"] as? String == "feedback" else { return ["empty": true] }
            switch operation {
            case "plugin":
                let path = UserDefaults.standard.string(forKey: "LuftPluginScreen")
                return [
                    "id": "feedback", "version": 1, "can_act": true, "actions": actions,
                    "screen": path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? NSNull(),
                    "collections": [
                        "tickets": ["position": 0, "title": "Tickets", "fields": form],
                        "people": ["position": 1, "title": "People", "fields": ["name": field(0, "Name", "string")]],
                    ],
                ]
            case "plugin_query":
                let options = args["options"] as? [String: Any] ?? [:]
                let found = args["collection"] as? String == "tickets"
                    ? matching(options["search"] as? String, options["where"] as? [String: Any] ?? [:]) : []
                return ["items": found, "total": found.count, "offset": 0]
            case "plugin_act":
                return act(args["action"] as? String ?? "", args["input"] as? [String: Any] ?? [:])
            case "plugin_form":
                var input = args["values"] as? [String: Any] ?? [:]
                input["id"] = args["record"]
                return act((args["action"] as? [String: Any])?["id"] as? String ?? "", input)
            default: return page(args)
            }
        }

        private static func matching(_ search: String?, _ exact: [String: Any]) -> [[String: Any]] {
            tickets.filter { ticket in
                (search ?? "").isEmpty || (ticket["title"] as? String ?? "").localizedCaseInsensitiveContains(search ?? "")
            }.filter { ticket in exact.allSatisfy { ticket[$0.key] as? String == $0.value as? String } }
        }

        private static func act(_ action: String, _ input: [String: Any]) -> [String: Any] {
            let index = tickets.firstIndex { $0["id"] as? String == input["id"] as? String }
            switch (action, index) {
            case ("create", _):
                guard !tickets.contains(where: { $0["title"] as? String == input["title"] as? String }) else {
                    return ["error": "There is already a ticket with that title."]
                }
                tickets.insert(["status": "open"].merging(input) { _, new in new }.merging(["id": UUID().uuidString]) { _, new in new }, at: 0)
            case let ("edit", index?): tickets[index].merge(input) { _, new in new }
            case let ("close", index?): tickets[index]["status"] = "closed"
            case let ("remove", index?): tickets.remove(at: index)
            default: return ["error": "That record isn't there any more."]
            }
            return ["ok": true, "result": NSNull()]
        }

        private static func page(_ args: [String: Any]) -> [String: Any] {
            let collection = args["collection"] as? String ?? "tickets"
            let found = collection == "tickets" ? matching(args["search"] as? String, [:]) : []
            let names = form.sorted { ($0.value["position"] as? Int ?? 0) < ($1.value["position"] as? Int ?? 0) }
            func shown(on record: String?, _ ticket: [String: Any]) -> [[String: Any]] {
                actions.filter { $0.value["record"] as? String == record }
                    .sorted { ($0.value["position"] as? Int ?? 0) < ($1.value["position"] as? Int ?? 0) }
                    .map { id, action in
                        let fields = (action["input"] as? [String: Any])?.isEmpty == true ? [] : names.map { name, field in
                            [
                                "name": name, "title": field["title"] ?? "", "type": field["type"] ?? "",
                                "required": field["required"] ?? false, "value": ticket[name] ?? NSNull(),
                                "options": (field["values"] as? [String] ?? []).map { ["id": $0, "title": $0] },
                            ] as [String: Any]
                        }
                        return [
                            "id": id, "title": action["title"] ?? "", "destructive": action["destructive"] ?? false, "fields": fields,
                        ]
                    }
            }
            let record = tickets.first { $0["id"] as? String == args["record"] as? String }.map { ticket in
                [
                    "id": ticket["id"] ?? "", "title": ticket["title"] ?? "", "actions": shown(on: "tickets", ticket),
                    "values": names.compactMap { name, field -> [String: Any]? in
                        ticket[name].map { ["title": field["title"] ?? "", $0 is Bool ? "flag" : "text": $0] }
                    },
                ] as [String: Any]
            }
            return [
                "version": 1, "collection": collection, "total": found.count, "record": record ?? NSNull(),
                "collections": [["id": "tickets", "title": "Tickets"], ["id": "people", "title": "People"]],
                "rows": found.map { ticket in
                    [
                        "id": ticket["id"] ?? "", "title": ticket["title"] ?? "",
                        "detail": [ticket["status"], ticket["due"]].compactMap { $0 as? String }.joined(separator: " · "),
                    ]
                },
                "actions": shown(on: nil, [:]),
            ]
        }
    }
#endif
