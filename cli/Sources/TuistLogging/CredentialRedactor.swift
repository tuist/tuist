import Foundation

/// Redacts credentials from HTTP bodies, URLs and messages before they are logged or recorded. Both the
/// session's `logs.txt` and its `network.har` ship in the session archive, which every member of the
/// project can download, including those who can only read. The server returns tokens in bodies when a
/// session is refreshed, an OIDC token is exchanged, or a token is created.
public enum CredentialRedactor {
    /// JSON and form fields whose values are credentials. Fields named `*_token`, `*_secret`,
    /// `*_password` and `*_api_key` are redacted too.
    public static let sensitiveFields: Set<String> = [
        "token",
        "tokens",
        "password",
        "secret",
        "secrets",
        "api_key",
        "device_code",
        "authorization_code",
        "code_verifier",
        "private_key",
        // Runner shell and VNC session token.
        "websocket_protocol",
        // A sandbox port's URL, with its access token as a query parameter.
        "access_url",
    ]

    /// Fields whose values are redacted when they are strings: an account secret, the value of a name and
    /// value pair such as an environment variable or a header, what a command or app reads and prints, a
    /// Dockerfile, text typed into a simulator or shown on its screen, and a recorded HTTP body. Under the
    /// same names, other types are measurements or wrap the response.
    private static let sensitiveStringFields: Set<String> = [
        "value", "data", "base64", "stdout", "stderr", "log", "logs", "dockerfile", "text", "axvalue",
    ]

    public static let placeholder = "[REDACTED]"

    /// The signature or token of a URL, such as a presigned storage URL: whoever has it can use the URL until
    /// it expires. The rest of the query stays. `\u0026` is an ampersand in some JSON.
    private static let urlCredential = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"([?&;]|\\u0026)([\w.-]{0,64}(?:token|secret|password|api[_-]?key|signature|credential)|sig)=[^&#\s"'\\<>]+"#,
        options: [.caseInsensitive]
    )

    /// The user and password of a URL, such as a Git remote's. `git` is the user of every SSH remote.
    private static let urlUser = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"(://)(?!git@)[^/?#\s@"\\<>]+@"#,
        options: [.caseInsensitive]
    )

    /// The part of an OpenAPI `ClientError` description that holds everything the request was made from.
    private static let operationInput = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"operationInput: (?:.*(?=, request: )|.*)"#,
        options: [.dotMatchesLineSeparators]
    )

    /// Returns `message`, which can be a URL, without the credentials of the URLs in it and the inputs of the
    /// failed server requests it describes.
    public static func redact(message: String) -> String {
        var message = message
        if message.contains("operationInput: ") {
            message = operationInput.stringByReplacingMatches(
                in: message,
                range: NSRange(message.startIndex..., in: message),
                withTemplate: "operationInput: \(NSRegularExpression.escapedTemplate(for: placeholder))"
            )
        }
        if message.utf8.contains(UInt8(ascii: "@")) {
            message = urlUser.stringByReplacingMatches(
                in: message,
                range: NSRange(message.startIndex..., in: message),
                withTemplate: "$1\(NSRegularExpression.escapedTemplate(for: placeholder))@"
            )
        }
        if message.utf8.contains(UInt8(ascii: "?")), message.utf8.contains(UInt8(ascii: "=")) {
            message = urlCredential.stringByReplacingMatches(
                in: message,
                range: NSRange(message.startIndex..., in: message),
                // Without brackets, the URL stays valid.
                withTemplate: "$1$2=REDACTED"
            )
        }
        return message
    }

    /// Returns `data` with the values of credential fields replaced, when `contentType` is JSON or
    /// form-encoded, or is missing and the body is JSON. Other bodies, and bodies without such fields,
    /// are returned unchanged.
    public static func redact(_ data: Data, contentType: String) -> Data {
        let contentType = contentType.lowercased()
        if contentType.contains("json") || contentType.isEmpty {
            guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                return data
            }
            var redacted = false
            let result = redactJSON(object, redacted: &redacted)
            guard redacted else { return data }
            return (try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
                ?? Data(placeholder.utf8)
        } else if contentType.contains("application/x-www-form-urlencoded"), let text = String(data: data, encoding: .utf8) {
            var redacted = false
            let pairs = text.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(parts[0])
                guard parts.count == 2, isSensitive(name) else { return String(pair) }
                redacted = true
                return "\(parts[0])=%5BREDACTED%5D"
            }
            return redacted ? Data(pairs.joined(separator: "&").utf8) : data
        }
        return data
    }

    static func isSensitive(_ name: String) -> Bool {
        let name = name.lowercased()
        return sensitiveFields.contains(name) || name.hasSuffix("_token") || name.hasSuffix("_secret")
            || name.hasSuffix("_password") || name.hasSuffix("_api_key")
    }

    private static func redactJSON(_ value: Any, redacted: inout Bool) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, value) in dictionary {
                if isSensitive(key), !(value is NSNull) {
                    redacted = true
                    result[key] = placeholder
                } else if key == "env", let variables = value as? [String: Any], !variables.isEmpty {
                    redacted = true
                    result[key] = variables.mapValues { _ in placeholder }
                } else if let string = value as? String, sensitiveStringFields.contains(key.lowercased()) {
                    redacted = true
                    result[key] = string.isEmpty ? string : placeholder
                } else if key == "text", let strings = value as? [String], !strings.isEmpty {
                    redacted = true
                    result[key] = strings.map { _ in placeholder }
                } else if let command = value as? String, key == "command", let name = commandName(command) {
                    redacted = true
                    result[key] = name
                } else {
                    result[key] = redactJSON(value, redacted: &redacted)
                }
            }
            return result
        } else if let array = value as? [Any] {
            return array.map { redactJSON($0, redacted: &redacted) }
        } else if let string = value as? String {
            let result = redact(message: string)
            if result != string { redacted = true }
            return result
        }
        return value
    }

    /// The program a command line runs, without its arguments, which can hold secrets. `nil` when it has none.
    private static func commandName(_ command: String) -> String? {
        let words = command.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard words.count > 1 || command.contains("=") else { return nil }
        let isName = words[0].range(of: #"\A[A-Za-z0-9._/-]+\z"#, options: .regularExpression) != nil
        return isName ? "\(words[0]) \(placeholder)" : placeholder
    }
}
