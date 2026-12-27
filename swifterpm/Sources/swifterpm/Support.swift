import Foundation
import Subprocess

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

#if canImport(System)
    import System
#else
    import SystemPackage
#endif

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#elseif os(Windows)
    import WinSDK
#endif

enum ToolError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case let .message(message):
            return message
        }
    }
}

/// Reports every candidate location that was tried and how each failed, instead of only the
/// last error. The previous behaviour surfaced just `lastError`, which for an SSH-declared
/// dependency is always the trailing SSH candidate, masking whether the HTTPS fallback was
/// even attempted and why it failed. Listing each attempt makes the actual cause diagnosable.
enum GitFetchFailure {
    static func error(location: String, attempts: [(candidate: String, error: any Error)])
        -> ToolError
    {
        guard !attempts.isEmpty else {
            return ToolError.message("no source-control locations available for \(location)")
        }
        let details = attempts
            .map { "  - \($0.candidate): \($0.error)" }
            .joined(separator: "\n")
        return ToolError.message(
            "could not fetch any candidate location for \(location):\n\(details)"
        )
    }
}

enum SystemProcess {
    /// Match SwiftPM's Git environment defaults without replacing user configuration.
    static var nonInteractiveGitEnvironment: [String: String] {
        [
            "GIT_TERMINAL_PROMPT": Environment.current["GIT_TERMINAL_PROMPT"] ?? "0",
            "GIT_SSH_COMMAND": Environment.current["GIT_SSH_COMMAND"] ?? "ssh -oBatchMode=yes",
        ]
    }

    struct Result {
        let stdout: Data
        let stderr: Data

        var stdoutString: String {
            String(data: stdout, encoding: .utf8) ?? ""
        }

        var stderrString: String {
            String(data: stderr, encoding: .utf8) ?? ""
        }
    }

    @discardableResult
    static func run(
        _ executable: String,
        _ arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        customEnvironment: [String: String]? = nil,
        input: String = "",
        gracefulShutdown: Bool = false,
        failureMessage: String? = nil,
        forwardOutput: Bool = false,
        outputLimit: Int = 64 * 1024 * 1024
    ) async throws -> Result {
        var platformOptions = PlatformOptions()
        let childEnvironment = subprocessEnvironment(environment, customEnvironment: customEnvironment)
        if gracefulShutdown {
            platformOptions.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: .seconds(5))]
        }
        if forwardOutput {
            // Standard error is teed rather than inherited so a failure can report what the
            // child printed, not only its exit status.
            let outcome = try await Subprocess.run(
                subprocessExecutable(executable, environment: childEnvironment),
                arguments: Arguments(arguments),
                environment: childEnvironment,
                workingDirectory: workingDirectory.map { FilePath($0.path) },
                platformOptions: platformOptions,
                input: .string(input),
                output: .standardOutput
            ) { _, errorSequence in
                var captured = Data()
                for try await buffer in errorSequence {
                    let chunk = buffer.withUnsafeBytes { Data($0) }
                    FileHandle.standardError.write(chunk)
                    captured.append(chunk.prefix(max(0, outputLimit - captured.count)))
                }
                return captured
            }

            guard outcome.terminationStatus.isSuccess else {
                let stderrText = String(decoding: outcome.value, as: UTF8.self)
                throw ToolError.message(
                    failureMessage ?? (stderrText.isEmpty ? outcome.terminationStatus.description : stderrText)
                )
            }

            return Result(stdout: Data(), stderr: Data())
        }

        let result = try await Subprocess.run(
            subprocessExecutable(executable, environment: childEnvironment),
            arguments: Arguments(arguments),
            environment: childEnvironment,
            workingDirectory: workingDirectory.map { FilePath($0.path) },
            platformOptions: platformOptions,
            input: .string(input),
            output: .bytes(limit: outputLimit),
            error: .bytes(limit: outputLimit)
        )

        guard result.terminationStatus.isSuccess else {
            let stderrText = String(data: Data(result.standardError), encoding: .utf8) ?? ""
            let stdoutText = String(data: Data(result.standardOutput), encoding: .utf8) ?? ""
            let message = stderrText.isEmpty ? stdoutText : stderrText
            throw ToolError.message(
                failureMessage ?? (message.isEmpty ? result.terminationStatus.description : message)
            )
        }

        return Result(stdout: Data(result.standardOutput), stderr: Data(result.standardError))
    }

    static func output(
        _ executable: String,
        _ arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        customEnvironment: [String: String]? = nil,
        outputLimit: Int = 64 * 1024 * 1024
    ) async throws -> String {
        try await run(
            executable,
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            customEnvironment: customEnvironment,
            outputLimit: outputLimit
        ).stdoutString
    }

    static func unzip(_ archive: URL, into destination: URL) async throws {
        #if os(Windows)
            // Windows ships libarchive's tar, which also understands ZIP files.
            try await run("tar", ["-xf", archive.path, "-C", destination.path])
        #else
            try await run("/usr/bin/unzip", ["-q", archive.path, "-d", destination.path])
        #endif
    }

    /// Returns once `executable` has started, or failed to start, without waiting for it to
    /// finish. The child runs in its own session with its output discarded, so it outlives this
    /// process and the terminal that started it.
    static func spawnDetached(_ executable: String, _ arguments: [String], workingDirectory: URL? = nil) async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        Task.detached(priority: .background) {
            var platformOptions = PlatformOptions()
            #if os(Windows)
                platformOptions.consoleBehavior = .detach
                platformOptions.createProcessGroup = true
            #else
                platformOptions.createSession = true
            #endif
            _ = try? await Subprocess.run(
                subprocessExecutable(executable),
                arguments: Arguments(arguments),
                workingDirectory: workingDirectory.map { FilePath($0.path) },
                platformOptions: platformOptions,
                input: .none,
                output: .discarded,
                error: .discarded
            ) { _ in signal.finish() }
            signal.finish()
        }
        for await _ in started {}
    }

    private static func subprocessExecutable(
        _ executable: String,
        environment: Subprocess.Environment = .inherit
    ) throws -> Executable {
        #if os(Windows)
            /// Resolve against the child's PATH, not CreateProcess's search of the current checkout.
            let name: String
            switch executable {
            case "/usr/bin/git": name = "git"
            case "/usr/bin/swift": name = "swift"
            case "/usr/bin/tar": name = "tar"
            case "/bin/sh":
                throw ToolError.message("Private netrc bridging requires a POSIX shell. Configure a netrc file on Windows.")
            default:
                if executable.contains("\\") || executable.contains("/") { return .path(FilePath(executable)) }
                name = executable
            }
            let tool = Executable.name(name.lowercased().hasSuffix(".exe") ? name : name + ".exe")
            return try .path(tool.resolveExecutablePath(in: environment))
        #else
            return executable.contains("/") ? .path(FilePath(executable)) : .name(executable)
        #endif
    }

    private static func subprocessEnvironment(
        _ environment: [String: String],
        customEnvironment: [String: String]?
    )
        -> Subprocess.Environment
    {
        if var customEnvironment {
            // An embedder may leave PATH out of the manifest environment so it stays out of the
            // fingerprint, but SwiftPM still needs it to find git and unzip.
            #if os(Windows)
                for name in ["PATH", "SYSTEMROOT"] where !customEnvironment.keys.contains(where: { $0.uppercased() == name }) {
                    customEnvironment[name] = Environment.current[name]
                }
            #else
                if customEnvironment["PATH"] == nil, let path = Environment.current["PATH"] {
                    customEnvironment["PATH"] = path
                }
            #endif
            var values: [Subprocess.Environment.Key: String] = [:]
            var overrides: [Subprocess.Environment.Key: String?] = [:]
            for (key, value) in customEnvironment {
                if let subprocessKey = Subprocess.Environment.Key(rawValue: key) {
                    values[subprocessKey] = value
                }
            }
            for (key, value) in environment {
                if let subprocessKey = Subprocess.Environment.Key(rawValue: key) {
                    overrides[subprocessKey] = value
                }
            }
            return .custom(values).updating(overrides)
        }
        guard !environment.isEmpty else { return .inherit }
        var overrides: [Subprocess.Environment.Key: String?] = [:]
        for (key, value) in environment {
            if let subprocessKey = Subprocess.Environment.Key(rawValue: key) {
                overrides[subprocessKey] = value
            }
        }
        return .inherit.updating(overrides)
    }
}

enum HTTPClient {
    // URLSession.shared uses the default configuration, whose 7-day
    // timeoutIntervalForResource lets a stalled transfer (a dead-but-open
    // connection with no reset) hang for hours. This dedicated session bounds
    // the idle gap between received bytes and the total transfer, so a stall
    // surfaces as an error that `withRetry` recovers on a fresh connection.
    private static let idleTimeout: TimeInterval = 60
    private static let resourceTimeout: TimeInterval = 600
    private static let maxAttempts = 3

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = idleTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return CertificateTrust.makeSession(configuration: configuration)
    }()

    static func defaultHeaders(for url: URL) async throws -> [String: String] {
        var headers = ["User-Agent": "swifterpm/0.1"]
        if let authorization = try await HTTPAuthorization.header(for: url) {
            headers["Authorization"] = authorization
        }
        return headers
    }

    /// Headers for downloading a binary artifact archive. GitHub's release-asset
    /// endpoint returns asset metadata unless the request accepts the raw bytes.
    static func binaryArtifactHeaders(for url: URL) async throws -> [String: String] {
        var headers = try await defaultHeaders(for: url)
        headers["Accept"] = "application/octet-stream"
        return headers
    }

    static func data(url: URL, headers: [String: String] = [:]) async throws -> Data {
        try await withRetry {
            var request = URLRequest(url: url)
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            let (data, response) = try await session.data(for: request)
            try ensureSuccessfulStatus(response, url: url)
            return data
        }
    }

    static func download(url: URL, destination: URL, headers: [String: String] = [:]) async throws {
        let downloaded = try await withRetry { () -> URL in
            var request = URLRequest(url: url)
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            let (downloaded, response) = try await session.download(for: request)
            do {
                try ensureSuccessfulStatus(response, url: url)
            } catch {
                try? await fileSystem.remove(downloaded.absolutePath)
                throw error
            }
            return downloaded
        }

        let destinationPath = try destination.absolutePath
        try await fileSystem.makeDirectory(
            at: destinationPath.parentDirectory, options: [.createTargetParentDirectories]
        )
        try await fileSystem.replace(destinationPath, with: downloaded.absolutePath)
    }

    private static func ensureSuccessfulStatus(_ response: URLResponse, url: URL) throws {
        if let error = StatusError(response: response, requestedURL: url) {
            throw error
        }
    }

    /// Retries transient transport failures (timeouts, dropped or half-open
    /// connections) and transient HTTP statuses on a fresh connection with
    /// linear backoff.
    static func withRetry<T>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch let error as URLError where attempt < maxAttempts && isRetryable(error) {
                try await Task.sleep(nanoseconds: backoff(attempt: attempt, retryAfter: nil))
                attempt += 1
            } catch let error as StatusError where attempt < maxAttempts && error.isRetryable {
                try await Task.sleep(
                    nanoseconds: backoff(attempt: attempt, retryAfter: error.retryAfter))
                attempt += 1
            }
        }
    }

    private static func backoff(attempt: Int, retryAfter: TimeInterval?) -> UInt64 {
        UInt64((retryAfter ?? TimeInterval(attempt)) * 1_000_000_000)
    }

    private static func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed,
             .cannotFindHost:
            return true
        default:
            return false
        }
    }

    /// Provider optimizations may fall back for ordinary failures, never TLS or cancellation.
    static func optionalResult<T>(_ operation: () async throws -> T) async throws -> T? {
        do {
            return try await operation()
        } catch {
            try requireFallbackAllowed(after: error)
            return nil
        }
    }

    static func requireFallbackAllowed(after error: any Error) throws {
        if error is CancellationError { throw error }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled, .userCancelledAuthentication, .secureConnectionFailed,
                 .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired,
                 .appTransportSecurityRequiresSecureConnection:
                throw error
            default:
                break
            }
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error {
            try requireFallbackAllowed(after: underlying)
        }
    }

    /// A non-2xx HTTP response. `url` is the URL that produced the status, which after a
    /// redirect is not the URL that was requested. Rendering goes through
    /// `redactingCredentials`, since a redirect target is routinely a presigned URL whose
    /// query string carries a signature.
    struct StatusError: Error, CustomStringConvertible {
        /// Bounds a hostile or mistaken `Retry-After` so a restore cannot stall on it.
        static let maximumRetryAfter: TimeInterval = 30

        let statusCode: Int
        let url: URL
        let retryAfter: TimeInterval?

        init?(response: URLResponse, requestedURL: URL, now: Date = Date()) {
            guard let httpResponse = response as? HTTPURLResponse,
                  !(200 ..< 300).contains(httpResponse.statusCode)
            else { return nil }

            statusCode = httpResponse.statusCode
            url = httpResponse.url ?? requestedURL
            retryAfter = Self.retryAfter(from: httpResponse, now: now)
        }

        /// GitHub's release-asset CDN answers 618 when github.com served a cached redirect whose
        /// signed link already expired. Retrying re-requests the original URL, which gets a fresh
        /// redirect.
        var isRetryable: Bool {
            statusCode == 408 || statusCode == 429 || (500 ..< 600).contains(statusCode) || statusCode == 618
        }

        var description: String {
            "HTTP \(statusCode) for \(Self.redactingCredentials(url))"
        }

        /// Keeps scheme, host, port and path; drops user info, query and fragment.
        static func redactingCredentials(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.user = nil
            components?.password = nil
            components?.query = nil
            components?.fragment = nil
            if let string = components?.string, !string.isEmpty {
                return string
            }
            let scheme = url.scheme.map { "\($0)://" } ?? ""
            let port = url.port.map { ":\($0)" } ?? ""
            return "\(scheme)\(url.host ?? "")\(port)\(url.path)"
        }

        /// `Retry-After` is either delay-seconds or an HTTP-date (RFC 9110 section 10.2.3).
        private static func retryAfter(from response: HTTPURLResponse, now: Date) -> TimeInterval? {
            guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
            let value = raw.trimmingCharacters(in: .whitespaces)

            let seconds: TimeInterval?
            if let delay = TimeInterval(value) {
                seconds = delay
            } else if let date = httpDate(from: value) {
                seconds = date.timeIntervalSince(now)
            } else {
                seconds = nil
            }

            guard let seconds, seconds > 0 else { return nil }
            return min(seconds, maximumRetryAfter)
        }

        /// The three formats a recipient must accept (RFC 9110 section 5.6.7). Foundation
        /// ships no HTTP-date constant, so they are spelled out here.
        private enum HTTPDateFormat {
            static let imfFixdate = "EEE, dd MMM yyyy HH:mm:ss zzz"
            static let rfc850 = "EEEE, dd-MMM-yy HH:mm:ss zzz"
            static let asctime = "EEE MMM d HH:mm:ss yyyy"

            static let all = [imfFixdate, rfc850, asctime]
        }

        private static func httpDate(from value: String) -> Date? {
            let normalized = value.split(separator: " ", omittingEmptySubsequences: true)
                .joined(separator: " ")

            for format in HTTPDateFormat.all {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = format
                if let date = formatter.date(from: normalized) {
                    return date
                }
            }
            return nil
        }
    }
}

enum HTTPAuthorization {
    static func header(for url: URL) async throws -> String? {
        let environment = Environment.current

        let netrc = Environment.netrc
        return try await prioritizedHeader(
            sourceControlToken: sourceControlTokenApplies(to: url, environment: environment)
                ? environment["SWIFTPM_SOURCE_CONTROL_TOKEN"] : nil,
            netrcCredential: netrc.credential(for: url),
            keychain: {
                netrc.keychainDisabled ? nil : try await KeychainAuthorization.httpCredential(for: url)
            }
        )
    }

    /// Hosts that receive `SWIFTPM_SOURCE_CONTROL_TOKEN` without an opt-in: GitHub, which
    /// serves private release assets on both.
    static let defaultSourceControlTokenHosts: Set<String> = ["github.com", "api.github.com"]
    static let sourceControlTokenHostsVariable = "SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"

    /// Unlike SwiftPM, which sends the token to every download host, SwifterPM sends it over
    /// HTTPS to GitHub and to the hosts listed in `SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS`. A
    /// manifest names its binary artifact URLs, and the token goes out before the checksum can
    /// be checked, so any other host would receive it. `*` restores SwiftPM's behaviour.
    static func sourceControlTokenApplies(to url: URL, environment: [String: String]) -> Bool {
        let hosts = sourceControlTokenHosts(environment)
        if hosts.contains("*") { return true }
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil
        else { return false }
        // A listed host covers the default port; another port must be listed as `host:port`.
        let origin = url.port.map { $0 == 443 ? host : "\(host):\($0)" } ?? host
        return defaultSourceControlTokenHosts.union(hosts).contains(origin)
    }

    static func sourceControlTokenHosts(_ environment: [String: String]) -> [String] {
        (environment[sourceControlTokenHostsVariable] ?? "")
            .split(separator: ",")
            .map { entry -> String in
                let entry = entry.trimmingCharacters(in: .whitespaces).lowercased()
                return entry.hasSuffix(":443") ? String(entry.dropLast(4)) : entry
            }
            .filter { !$0.isEmpty }
    }

    /// How a native SwiftPM child authenticates HTTP downloads. SwiftPM runs every manifest, a dependency's
    /// included, with its own environment, so neither `SWIFTPM_SOURCE_CONTROL_TOKEN` nor `SWIFTPM_NETRC_DATA`
    /// ever stays in it. With a toolchain that reads them (`supportsEnvironmentCredentials`), their credentials go
    /// into `netrcFile`, which the caller hands SwiftPM as a private `--netrc-file` through the credential owner,
    /// together with `netrcArguments` in place of its own netrc flags. The entries reproduce SwiftPM's HTTP choice:
    /// the token for GitHub and the hosts in `SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS` (`*` as the default entry),
    /// then inline netrc (first match), then the netrc file (last match) when enabled. A netrc is also SwiftPM's
    /// registry provider when the keychain is not, so registry hosts get exactly the credential that provider chose
    /// before and never the token; when a default entry would answer a registry host its provider left without a
    /// credential, the default is withheld. Older toolchains ignored both variables, so they are only removed. A nil
    /// `registryHosts` means the registry settings are unknown, so both are removed and withheld. Every credential
    /// withheld is named in one warning, never its value.
    struct NativeCredentials: Equatable {
        var environment: [String: String]
        var netrcFile: String?
        /// The netrc flags for the child; nil keeps the caller's own.
        var netrcArguments: [String]?
    }

    static func nativeCredentials(
        environment: [String: String], netrc: Netrc, registryHosts: [String]?, supportsEnvironmentCredentials: Bool
    ) -> NativeCredentials {
        func isSet(_ key: String) -> Bool {
            !(environment[key] ?? "").isEmpty
        }
        var child = environment
        let token = child.removeValue(forKey: "SWIFTPM_SOURCE_CONTROL_TOKEN").flatMap { $0.isEmpty ? nil : $0 }
        let inlineData = child.removeValue(forKey: "SWIFTPM_NETRC_DATA").flatMap { $0.isEmpty ? nil : $0 }
        guard token != nil || inlineData != nil, supportsEnvironmentCredentials else {
            return NativeCredentials(environment: child, netrcFile: nil, netrcArguments: nil)
        }
        guard let registryHosts else {
            warnWithheld([token.map { _ in "SWIFTPM_SOURCE_CONTROL_TOKEN" }, inlineData.map { _ in "SWIFTPM_NETRC_DATA" }]
                .compactMap { $0 })
            return NativeCredentials(environment: child, netrcFile: nil, netrcArguments: nil)
        }

        // Like SwiftPM, inline data that does not parse is ignored rather than failing the run.
        let inline = inlineData.flatMap { try? Netrc.validatedMachines(in: $0) } ?? []
        let hasInline = !inline.isEmpty
        let file = netrc.machines(from: .file)
        let fileIsEnabled = netrc.configuration.isEnabled
        let registries = Set(registryHosts.map { $0.lowercased() })
        let registryUsesEnvironment = isSet("SWIFTPM_REGISTRY_TOKEN")
            || (isSet("SWIFTPM_REGISTRY_LOGIN") && isSet("SWIFTPM_REGISTRY_PASSWORD"))
        // Inline netrc selected SwiftPM's registry provider; from a file it takes `--netrc` to keep the keychain out.
        let forcesNetrc = netrc.forcesNetrc || hasInline
        let registryReadsNetrc = !registryUsesEnvironment && (forcesNetrc || !KeychainAuthorization.isSupported)

        var entries: [NetrcMachine] = []
        var seen = Set<String>()
        var withheld: [String] = []
        func representable(_ machine: NetrcMachine) -> Bool {
            (try? NativeRegistryAuthentication.serializedInlineNetrc([machine])) != nil
        }
        func add(_ machine: NetrcMachine, source: String) {
            guard !machine.isDefault, !seen.contains(machine.name.lowercased()) else { return }
            guard representable(machine) else {
                withheld.append("the \(source) entry for \(machine.name)")
                return
            }
            seen.insert(machine.name.lowercased())
            entries.append(machine)
        }
        if registryReadsNetrc {
            for host in registries.sorted() {
                let selected = hasInline
                    ? inline.first { $0.name == host } ?? inline.first(where: \.isDefault)
                    : file.last { $0.name.lowercased() == host } ?? file.first(where: \.isDefault)
                if let selected {
                    add(NetrcMachine(name: host, login: selected.login, password: selected.password), source: "registry")
                }
            }
            // Their provider decided; no other source may answer them.
            seen.formUnion(registries)
        }
        let listed = sourceControlTokenHosts(environment)
        // A default entry would answer every registry host its provider left without a credential.
        let registriesAreUncovered = registryReadsNetrc
            && registries.contains { host in !entries.contains { $0.name == host } }
        var fallback: (machine: NetrcMachine, source: String)?
        if let token, listed.contains("*"), !registriesAreUncovered {
            fallback = (NetrcMachine(name: "default", login: "token", password: token), "SWIFTPM_SOURCE_CONTROL_TOKEN")
        } else {
            if token != nil, listed.contains("*") {
                // Withheld as the default, the token still goes to GitHub, as without `*`.
                withheld.append("the SWIFTPM_SOURCE_CONTROL_TOKEN default entry")
            }
            if let token {
                let listedHosts = listed.filter { $0 != "*" }.compactMap { $0.split(separator: ":").first.map(String.init) }
                for host in defaultSourceControlTokenHosts.union(listedHosts).sorted() {
                    add(NetrcMachine(name: host, login: "token", password: token), source: "SWIFTPM_SOURCE_CONTROL_TOKEN")
                }
            }
            inline.forEach { add($0, source: "SWIFTPM_NETRC_DATA") }
            // SwiftPM's inline provider answers every host from its default entry before the file is consulted.
            if let inlineDefault = inline.first(where: \.isDefault) {
                fallback = (inlineDefault, "SWIFTPM_NETRC_DATA")
            } else if fileIsEnabled {
                file.reversed().forEach { add($0, source: "netrc file") }
                fallback = file.first(where: \.isDefault).map { ($0, "netrc file") }
            }
        }
        if let current = fallback {
            if registriesAreUncovered {
                withheld.append("the \(current.source) default entry")
                fallback = nil
            } else if !representable(current.machine) {
                withheld.append("the \(current.source) default entry")
                fallback = nil
            }
        }
        warnWithheld(withheld)
        // Every entry was checked, and an empty file is valid: SwiftPM reads it as no credentials.
        let contents = (try? NativeRegistryAuthentication.serializedInlineNetrc(
            entries + [fallback?.machine].compactMap { $0 }
        )) ?? ""
        let keychainArguments = netrc.keychainDisabled ? ["--disable-keychain"] : []
        return NativeCredentials(
            environment: child, netrcFile: contents, netrcArguments: (forcesNetrc ? ["--netrc"] : []) + keychainArguments
        )
    }

    private static func warnWithheld(_ credentials: [String]) {
        guard !credentials.isEmpty else { return }
        let names = credentials.joined(separator: ", ")
        Environment.warningHandler?(
            "native SwiftPM did not get \(names): SwifterPM passes credentials to it only "
                + "as a private netrc file, never in the environment its package manifests see, and could not do so "
                + "here without changing registry credentials, reading the registry settings from the SwiftPM "
                + "arguments, or representing the value in netrc. If a download needs it, add a netrc or keychain "
                + "entry for its host."
        )
    }

    /// Whether `SWIFTPM_SOURCE_CONTROL_TOKEN` is set but not sent to `url`, so a failed
    /// download can name the fix.
    static func withholdsSourceControlToken(from url: URL) -> Bool {
        let environment = Environment.current
        guard let token = environment["SWIFTPM_SOURCE_CONTROL_TOKEN"], !token.isEmpty else { return false }
        return !sourceControlTokenApplies(to: url, environment: environment)
    }

    static func prioritizedHeader(
        sourceControlToken: String?,
        netrcCredential: RegistryCredential?,
        keychain: () async throws -> RegistryCredential?
    ) async throws -> String? {
        if let token = sourceControlToken, !token.isEmpty {
            return basicHeader(RegistryCredential(user: "token", password: token))
        }
        if let credential = netrcCredential {
            return basicHeader(credential)
        }
        if let credential = try await keychain() {
            return basicHeader(credential)
        }
        return nil
    }

    private static func basicHeader(_ credential: RegistryCredential) -> String {
        let token = Data("\(credential.user):\(credential.password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }
}

enum Hashing {
    static func stable(_ input: String) -> String {
        sha256Hex(Data(input.utf8))
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private let defaultParallelism = max(4, min(32, ProcessInfo.processInfo.activeProcessorCount * 4))

enum ConcurrentTasks {
    static func map<Element: Sendable, Output: Sendable>(
        _ elements: [Element],
        maxConcurrentTasks: Int = defaultParallelism,
        operation: @Sendable @escaping (Element) async throws -> Output
    ) async throws -> [Output] {
        guard !elements.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrentTasks, elements.count))

        return try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var iterator = elements.enumerated().makeIterator()
            var activeTasks = 0
            var results = [Output?](repeating: nil, count: elements.count)

            while activeTasks < limit, let (index, element) = iterator.next() {
                group.addTask {
                    (index, try await operation(element))
                }
                activeTasks += 1
            }

            while activeTasks > 0 {
                guard let (index, result) = try await group.next() else { break }
                activeTasks -= 1
                results[index] = result

                if let (index, element) = iterator.next() {
                    group.addTask {
                        (index, try await operation(element))
                    }
                    activeTasks += 1
                }
            }

            var ordered: [Output] = []
            ordered.reserveCapacity(elements.count)
            for result in results {
                guard let result else {
                    throw ToolError.message("concurrent task result missing")
                }
                ordered.append(result)
            }
            return ordered
        }
    }

    static func forEach<Element: Sendable>(
        _ elements: [Element],
        maxConcurrentTasks: Int = defaultParallelism,
        operation: @Sendable @escaping (Element) async throws -> Void
    ) async throws {
        _ =
            try await map(elements, maxConcurrentTasks: maxConcurrentTasks, operation: operation)
                as [Void]
    }
}

final class PathLock: @unchecked Sendable {
    #if os(Windows)
        private let handle: HANDLE

        init(path: URL, shared: Bool = false, blocking: Bool = true) throws {
            let file: HANDLE? = path.path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                    nil, DWORD(OPEN_ALWAYS), 0, nil
                )
            }
            guard let file, file != INVALID_HANDLE_VALUE else {
                throw ToolError.message("failed to open lock \(path.path)")
            }
            // All holders lock the same byte, even when the lock file is empty.
            var offset = OVERLAPPED()
            let flags = (shared ? 0 : LOCKFILE_EXCLUSIVE_LOCK) | (blocking ? 0 : LOCKFILE_FAIL_IMMEDIATELY)
            guard LockFileEx(file, DWORD(flags), 0, 1, 0, &offset) else {
                let error = GetLastError()
                CloseHandle(file)
                if !blocking, error == DWORD(ERROR_LOCK_VIOLATION) { throw Busy() }
                throw ToolError.message("failed to lock \(path.path): Windows error \(error)")
            }
            handle = file
        }

        deinit {
            var offset = OVERLAPPED()
            UnlockFileEx(handle, 0, 1, 0, &offset)
            CloseHandle(handle)
        }
    #else
        private let fd: Int32

        /// Throws `PathLock.Busy` when `blocking` is false and another holder conflicts.
        init(path: URL, shared: Bool = false, blocking: Bool = true) throws {
            fd = open(
                path.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP | S_IROTH | S_IWOTH
            )
            if fd < 0 {
                throw ToolError.message("failed to open lock \(path.path)")
            }
            if flock(fd, (shared ? LOCK_SH : LOCK_EX) | (blocking ? 0 : LOCK_NB)) != 0 {
                let busy = errno == EWOULDBLOCK
                close(fd)
                if busy { throw Busy() }
                throw ToolError.message("failed to lock \(path.path)")
            }
        }

        deinit {
            flock(fd, LOCK_UN)
            close(fd)
        }
    #endif

    struct Busy: Error {}
}

extension PathLock {
    static func acquire(at path: URL, shared: Bool = false) async throws -> PathLock {
        try await fileSystem.makeDirectory(
            at: path.deletingLastPathComponent().absolutePath,
            options: [.createTargetParentDirectories]
        )
        return try await Task.detached {
            try PathLock(path: path, shared: shared)
        }.value
    }

    /// An exclusive lock, or nil when another process or task holds the path.
    static func tryAcquire(at path: URL) async throws -> PathLock? {
        try await fileSystem.makeDirectory(
            at: path.deletingLastPathComponent().absolutePath,
            options: [.createTargetParentDirectories]
        )
        do {
            return try PathLock(path: path, blocking: false)
        } catch is Busy {
            return nil
        }
    }
}

enum JSONFormatter {
    static func prettyData(_ object: Any) throws -> Data {
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return data + Data("\n".utf8)
    }
}

enum SafeFileName {
    static func make(_ name: String) -> String {
        String(
            name.map { character in
                if character.isASCII,
                   character.isLetter || character.isNumber || character == "-"
                   || character == "_"
                   || character == "."
                {
                    return character
                }
                return "_"
            }
        )
    }
}

enum SafePathComponent {
    static func make(_ name: String) -> String {
        let sanitized = SafeFileName.make(name)
        if sanitized.isEmpty || sanitized.allSatisfy({ $0 == "." }) {
            return "_"
        }
        return sanitized
    }
}

enum PathCanonicalizer {
    static func realpath(_ url: URL) -> URL {
        #if os(Windows)
            url.syntacticallyStandardizedFileURL
        #else
            // The pointer `realpath` returns is only guaranteed for as long as the buffer is
            // borrowed, so the string has to be built inside the borrow rather than from the
            // returned pointer afterwards.
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let resolved = buffer.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let base = buffer.baseAddress else { return nil }
                #if canImport(Glibc)
                    let resolved = Glibc.realpath(url.path, base)
                #elseif canImport(Musl)
                    let resolved = Musl.realpath(url.path, base)
                #else
                    let resolved = Darwin.realpath(url.path, base)
                #endif
                guard let resolved else { return nil }
                return String(validatingCString: resolved)
            }
            if let resolved {
                return URL(fileURLWithPath: resolved)
            }
            return url.syntacticallyStandardizedFileURL
        #endif
    }
}

extension URL {
    func appendingPathComponents(_ components: [String]) -> URL {
        components.reduce(self) { partial, component in
            partial.appendingPathComponent(component)
        }
    }
}
