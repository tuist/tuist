import Foundation

/// Redacts credentials from HTTP bodies before they are logged or recorded. Both the session's
/// `logs.txt` and its `network.har` ship in the session archive, which everyone who can read the run
/// can download: for a public project, everyone. The server returns tokens in bodies when a session is
/// refreshed, an OIDC token is exchanged, or a token is created.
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

    public static let placeholder = "[REDACTED]"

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
                } else {
                    result[key] = redactJSON(value, redacted: &redacted)
                }
            }
            return result
        } else if let array = value as? [Any] {
            return array.map { redactJSON($0, redacted: &redacted) }
        }
        return value
    }
}
