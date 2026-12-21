import ArgumentParser

/// Sandbox labels as `--label key=value` options take them. The server validates the keys and values.
enum SandboxLabels {
    static func parse(_ options: [String]) throws -> [String: String] {
        try options.reduce(into: [:]) { labels, option in
            guard let separator = option.firstIndex(of: "="), separator != option.startIndex else {
                throw ValidationError("Pass each label as key=value, such as --label thread=42.")
            }
            labels[String(option[..<separator])] = String(option[option.index(after: separator)...])
        }
    }

    static func format(_ labels: [String: String]) -> String {
        labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }
}
