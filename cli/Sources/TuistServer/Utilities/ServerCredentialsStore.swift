import FileSystem
import Foundation
#if canImport(KeychainAccess)
    import KeychainAccess
#endif
#if canImport(TuistEnvironment)
    import TuistEnvironment
#endif
#if canImport(TuistSupport)
    import TuistSupport
#endif
import Mockable
import Path

public struct ServerCredentials: Sendable, Codable, Equatable {
    /// JWT access token
    public let accessToken: String

    /// JWT refresh token
    public let refreshToken: String?

    /// The OAuth client that issued this token pair. Absent for legacy and API-auth credentials.
    public let oauthClientID: String?

    /// A rejected refresh must remain distinguishable from explicitly signed out.
    public let rejected: Bool?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        oauthClientID: String? = nil,
        rejected: Bool? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.oauthClientID = oauthClientID
        self.rejected = rejected
    }

    #if DEBUG
        public static func test(
            accessToken: String = "access-token",
            refreshToken: String? = "refresh-token",
            oauthClientID: String? = nil
        ) -> ServerCredentials {
            return ServerCredentials(accessToken: accessToken, refreshToken: refreshToken, oauthClientID: oauthClientID)
        }
    #endif
}

@Mockable
public protocol ServerCredentialsStoring: Sendable {
    /// It stores the credentials for the server with the given URL.
    /// - Parameters:
    ///   - credentials: Credentials to be stored.
    ///   - serverURL: Server URL (without path).
    func store(credentials: ServerCredentials, serverURL: URL) async throws

    /// Gets the credentials to authenticate the user against the server with the given URL. Throws an error if credentials are
    /// not found.
    /// - Parameter serverURL: Server URL (without path).
    func get(serverURL: URL) async throws -> ServerCredentials

    /// Reads the credentials to authenticate the user against the server with the given URL.
    /// - Parameter serverURL: Server URL (without path).
    func read(serverURL: URL) async throws -> ServerCredentials?

    /// Deletes the credentials for the server with the given URL.
    /// - Parameter serverURL: Server URL (without path).
    func delete(serverURL: URL) async throws

    /// Stream of server credentials triggered whenever the credentials change.
    var credentialsChanged: AsyncStream<ServerCredentials?> { get }
}

private enum CredentialFileLocator {
    static func canonicalURL(_ url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = components.host else {
            throw ServerCredentialsStoreError.invalidServerURL(url.absoluteString)
        }
        components.host = normalizedHost(host)
        guard let canonical = components.url else { throw ServerCredentialsStoreError.invalidServerURL(url.absoluteString) }
        return canonical
    }

    static func normalizedHost(_ host: String) -> String {
        var value = host.lowercased()
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }

    /// URLComponents percent-decodes hosts, so a host can contain `/` and point the file outside `credentials/`.
    static func fileName(host: String, serverURL: URL) throws -> String {
        let host = normalizedHost(host)
        guard !host.isEmpty, !host.contains("/") else {
            throw ServerCredentialsStoreError.invalidServerURL(serverURL.absoluteString)
        }
        return "\(host).json"
    }

    /// Files are named by host, which every Tuist client shares, so the file records the origin it was issued for.
    /// Another scheme or port of the same host, such as a repository's `http://` URL, must not receive its tokens.
    static func origin(_ url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host
        else { throw ServerCredentialsStoreError.invalidServerURL(url.absoluteString) }
        let port = components.port ?? ["http": 80, "https": 443][scheme]
        return "\(scheme)://\(normalizedHost(host))" + (port.map { ":\($0)" } ?? "")
    }

    static func encode(_ credentials: ServerCredentials, serverURL: URL) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(credentials)) as? [String: Any] ?? [:]
        object[originKey] = try origin(serverURL)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Returns nil when the file belongs to another origin.
    static func decode(_ data: Data, serverURL: URL) throws -> ServerCredentials? {
        let credentials: ServerCredentials
        do {
            credentials = try JSONDecoder().decode(ServerCredentials.self, from: data)
        } catch {
            throw ServerReportPublishingError.invalidCredentials
        }
        return try belongs(data, to: serverURL) ? credentials : nil
    }

    /// Files written before the origin was recorded, or by clients that do not record it, are readable over HTTPS on any
    /// port of their host and by loopback development servers, so a repository's cleartext URL never receives them.
    static func belongs(_ data: Data, to serverURL: URL) throws -> Bool {
        let origin = try origin(serverURL)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stored = object[originKey] as? String
        else {
            guard let components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else { return false }
            let host = normalizedHost(components.host ?? "")
            return origin.hasPrefix("https://") || (origin.hasPrefix("http://")
                && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))
        }
        return stored == origin
    }

    /// Logout leaves a session another origin recorded, and removes files that record none, which leaks nothing.
    static func recordsAnotherOrigin(_ data: Data, serverURL: URL) throws -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stored = object[originKey] as? String
        else { return false }
        return stored != (try origin(serverURL))
    }

    /// Whether the host's file holds a session this origin cannot read, which signing in without the person, such as
    /// with a workload identity, must not replace.
    static func holdsAnotherOrigin(_ path: AbsolutePath, serverURL: URL, fileSystem: FileSysteming) async throws -> Bool {
        guard try await fileSystem.exists(path), let data = try? await fileSystem.readFile(at: path) else { return false }
        return try !belongs(data, to: serverURL)
    }

    private static let originKey = "origin"

    static func paths(defaultPath: AbsolutePath, fileSystem: FileSysteming) async throws -> [AbsolutePath] {
        guard try await fileSystem.exists(defaultPath.parentDirectory) else { return [defaultPath] }
        let host = normalizedHost(defaultPath.basenameWithoutExt)
        let files = try await fileSystem.glob(directory: defaultPath.parentDirectory, include: ["*.json"]).collect()
        let aliases = files.filter { normalizedHost($0.basenameWithoutExt) == host && $0 != defaultPath }
            .sorted { $0.pathString < $1.pathString }
        if try await fileSystem.exists(defaultPath) { return [defaultPath] + aliases }
        return aliases.isEmpty ? [defaultPath] : aliases
    }

    #if !os(iOS)
        private static func withMutationLock(at path: AbsolutePath, action: () async throws -> Void) async throws {
            let key = "credential-refresh-\(ServerAuthenticationController.stableHash(path.pathString))"
            // Refresh already holds this lock across the token exchange. Login and logout come here directly.
            if CachedValueStore.heldFileLock == key { return try await action() }
            let lock = try await CachedValueStore.acquireFileLock(for: key)
            defer { lock.unlock() }
            try await action()
        }

        static func delete(defaultPath: AbsolutePath, serverURL: URL, fileSystem: FileSysteming) async throws {
            try await withMutationLock(at: defaultPath) {
                for path in try await paths(defaultPath: defaultPath, fileSystem: fileSystem)
                    where try await fileSystem.exists(path)
                {
                    if let data = try? await fileSystem.readFile(at: path),
                       try recordsAnotherOrigin(data, serverURL: serverURL) { continue }
                    try await fileSystem.remove(path)
                }
            }
        }

        /// Credentials are bearer tokens, so other local users must not be able to read the file or list its directory.
        /// Restricting is best-effort: a directory owned by another user, or a filesystem without POSIX modes, must not
        /// fail a login or lose the token pair a refresh already rotated.
        static func write(_ data: Data, to path: AbsolutePath, fileSystem: FileSysteming) async throws {
            try await withMutationLock(at: path) {
                if try await !fileSystem.exists(path.parentDirectory) {
                    try await fileSystem.makeDirectory(at: path.parentDirectory)
                }
                try? setPermissions(0o700, at: path.parentDirectory)
                try data.write(to: URL(fileURLWithPath: path.pathString), options: .atomic)
                try? setPermissions(0o600, at: path)
            }
        }
    #endif

    /// Tightens files written by versions that used the default mode.
    static func restrictExistingPermissions(of path: AbsolutePath) {
        try? setPermissions(0o700, at: path.parentDirectory)
        try? setPermissions(0o600, at: path)
    }

    private static func setPermissions(_ permissions: Int, at path: AbsolutePath) throws {
        #if os(Windows)
            try Environment.restrictAccess(to: path.pathString)
        #else
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path.pathString)
        #endif
    }
}

enum ServerCredentialsStoreError: LocalizedError {
    case credentialsNotFound
    case invalidServerURL(String)

    var errorDescription: String? {
        switch self {
        case .credentialsNotFound:
            return "You are not authenticated. Authenticate by running 'tuist auth login'."
        case let .invalidServerURL(url):
            return "We couldn't obtain the host from the following URL because it seems invalid \(url)"
        }
    }
}

public enum ServerCredentialsStoreBackend: Sendable {
    #if os(macOS) || !canImport(KeychainAccess)
        case fileSystem
    #endif
    #if canImport(KeychainAccess)
        case keychain
    #endif
}

#if canImport(KeychainAccess)
    public final class ServerCredentialsStore: ServerCredentialsStoring, ObservableObject {
        #if os(macOS)
            @TaskLocal public static var current: ServerCredentialsStoring = ServerCredentialsStore(backend: .fileSystem)
        #else
            @TaskLocal public static var current: ServerCredentialsStoring = ServerCredentialsStore(backend: .keychain)
        #endif

        private let backend: ServerCredentialsStoreBackend
        private let fileSystem: FileSysteming
        private let configDirectory: AbsolutePath?
        private let credentialsChangedContinuation = AsyncStream<ServerCredentials?>.makeStream()

        public var credentialsChanged: AsyncStream<ServerCredentials?> {
            credentialsChangedContinuation.stream
        }

        public init(
            backend: ServerCredentialsStoreBackend,
            fileSystem: FileSysteming = FileSystem(),
            configDirectory: AbsolutePath? = nil
        ) {
            self.backend = backend
            self.configDirectory = configDirectory
            self.fileSystem = fileSystem
        }

        func storageKey(serverURL: URL) throws -> String {
            switch backend {
            case .keychain:
                return try CredentialFileLocator.canonicalURL(serverURL).absoluteString
            #if os(macOS)
                case .fileSystem:
                    return try credentialsFilePath(serverURL: serverURL).pathString
            #endif
            }
        }

        // MARK: - CredentialsStoring

        public func store(credentials: ServerCredentials, serverURL: URL) async throws {
            switch backend {
            case .keychain:
                try ServerAuthenticationSession.current.withCredentialWrite {
                    let serverURL = try CredentialFileLocator.canonicalURL(serverURL)
                    if credentials.rejected == true {
                        try keychain(serverURL: serverURL).set("true", key: serverURL.absoluteString + "_rejected")
                    } else {
                        try keychain(serverURL: serverURL).remove(serverURL.absoluteString + "_rejected")
                    }
                    if let oauthClientID = credentials.oauthClientID {
                        try keychain(serverURL: serverURL).set(oauthClientID, key: serverURL.absoluteString + "_oauth_client_id")
                    } else {
                        try keychain(serverURL: serverURL).remove(serverURL.absoluteString + "_oauth_client_id")
                    }
                    if let refreshToken = credentials.refreshToken {
                        try keychain(serverURL: serverURL)
                            .comment("Refresh token against \(serverURL.absoluteString)")
                            .set(refreshToken, key: serverURL.absoluteString + "_refresh_token")
                    }
                    try keychain(serverURL: serverURL)
                        .comment("Refresh token against \(serverURL.absoluteString)")
                        .set(credentials.accessToken, key: serverURL.absoluteString + "_access_token")
                }
            #if os(macOS)
                case .fileSystem:
                    let path = try credentialsFilePath(serverURL: serverURL)
                    let data = try CredentialFileLocator.encode(credentials, serverURL: serverURL)
                    try await CredentialFileLocator.write(data, to: path, fileSystem: fileSystem)
            #endif
            }

            credentialsChangedContinuation.continuation.yield(credentials)
        }

        public func read(serverURL: URL) async throws -> ServerCredentials? {
            switch backend {
            case .keychain:
                for candidate in [try CredentialFileLocator.canonicalURL(serverURL), serverURL] {
                    guard let accessToken = try keychain(serverURL: candidate).get(candidate.absoluteString + "_access_token")
                    else { continue }
                    return ServerCredentials(
                        accessToken: accessToken,
                        refreshToken: try keychain(serverURL: candidate).get(candidate.absoluteString + "_refresh_token"),
                        oauthClientID: try keychain(serverURL: candidate).get(candidate.absoluteString + "_oauth_client_id"),
                        rejected: try keychain(serverURL: candidate).get(candidate.absoluteString + "_rejected") == "true"
                    )
                }
                return nil
            #if os(macOS)
                case .fileSystem:
                    let paths = try await CredentialFileLocator.paths(
                        defaultPath: credentialsFilePath(serverURL: serverURL),
                        fileSystem: fileSystem
                    )
                    let path = paths[0]
                    guard try await fileSystem.exists(path) else { return nil }
                    CredentialFileLocator.restrictExistingPermissions(of: path)
                    return try CredentialFileLocator.decode(try await fileSystem.readFile(at: path), serverURL: serverURL)
            #endif
            }
        }

        public func get(serverURL: URL) async throws -> ServerCredentials {
            guard let credentials = try await read(serverURL: serverURL)
            else {
                throw ServerCredentialsStoreError.credentialsNotFound
            }

            return credentials
        }

        public func holdsAnotherOrigin(serverURL: URL) async throws -> Bool {
            switch backend {
            case .keychain:
                return false
            #if os(macOS)
                case .fileSystem:
                    let paths = try await CredentialFileLocator.paths(
                        defaultPath: credentialsFilePath(serverURL: serverURL),
                        fileSystem: fileSystem
                    )
                    return try await CredentialFileLocator.holdsAnotherOrigin(
                        paths[0],
                        serverURL: serverURL,
                        fileSystem: fileSystem
                    )
            #endif
            }
        }

        public func delete(serverURL: URL) async throws {
            switch backend {
            case .keychain:
                try ServerAuthenticationSession.current.withCredentialWrite {
                    for candidate in Set([try CredentialFileLocator.canonicalURL(serverURL), serverURL]) {
                        let keychain = keychain(serverURL: candidate)
                        try keychain.remove(candidate.absoluteString + "_refresh_token")
                        try keychain.remove(candidate.absoluteString + "_access_token")
                        try keychain.remove(candidate.absoluteString + "_oauth_client_id")
                        try keychain.remove(candidate.absoluteString + "_rejected")
                    }
                }
            #if os(macOS)
                case .fileSystem:
                    try await CredentialFileLocator.delete(
                        defaultPath: credentialsFilePath(serverURL: serverURL),
                        serverURL: serverURL,
                        fileSystem: fileSystem
                    )
            #endif
            }

            credentialsChangedContinuation.continuation.yield(nil)
        }

        #if os(macOS)
            fileprivate func credentialsFilePath(serverURL: URL) throws -> AbsolutePath {
                guard let components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
                      let host = components.host
                else {
                    throw ServerCredentialsStoreError.invalidServerURL(serverURL.absoluteString)
                }
                let directory = if let configDirectory {
                    configDirectory
                } else {
                    Environment.current.configDirectory
                }
                let fileName = try CredentialFileLocator.fileName(host: host, serverURL: serverURL)
                return try directory.appending(RelativePath(validating: "credentials/\(fileName)"))
            }
        #endif

        fileprivate func keychain(serverURL: URL) -> Keychain {
            Keychain(server: serverURL, protocolType: .https, authenticationType: .default)
                .synchronizable(false)
                .label("\(serverURL.absoluteString)")
        }

        #if DEBUG
            public static var mocked: MockServerCredentialsStoring? { current as? MockServerCredentialsStoring }
        #endif
    }
#else
    public final class ServerCredentialsStore: ServerCredentialsStoring {
        @TaskLocal public static var current: ServerCredentialsStoring = ServerCredentialsStore(
            backend: .fileSystem,
            configDirectory: defaultConfigDirectory()
        )

        private let backend: ServerCredentialsStoreBackend
        private let fileSystem: FileSysteming
        private let configDirectory: AbsolutePath
        private let credentialsChangedContinuation = AsyncStream<ServerCredentials?>.makeStream()

        public var credentialsChanged: AsyncStream<ServerCredentials?> {
            credentialsChangedContinuation.stream
        }

        public init(
            backend: ServerCredentialsStoreBackend,
            fileSystem: FileSysteming = FileSystem(),
            configDirectory: AbsolutePath
        ) {
            self.backend = backend
            self.configDirectory = configDirectory
            self.fileSystem = fileSystem
        }

        func storageKey(serverURL: URL) throws -> String {
            try credentialsFilePath(serverURL: serverURL).pathString
        }

        private static func defaultConfigDirectory() -> AbsolutePath {
            if let home = ProcessInfo.processInfo.environment["HOME"], let homeDirectory = try? AbsolutePath(validating: home) {
                return homeDirectory.appending(components: ".config", "tuist")
            }
            // Without HOME, NSHomeDirectory resolves the user's passwd entry instead of a shared directory such as /tmp.
            // swiftlint:disable:next force_try
            return try! AbsolutePath(validating: NSHomeDirectory()).appending(components: ".config", "tuist")
        }

        // MARK: - CredentialsStoring

        public func store(credentials: ServerCredentials, serverURL: URL) async throws {
            switch backend {
            case .fileSystem:
                let path = try credentialsFilePath(serverURL: serverURL)
                let data = try CredentialFileLocator.encode(credentials, serverURL: serverURL)
                try await CredentialFileLocator.write(data, to: path, fileSystem: fileSystem)
            }

            credentialsChangedContinuation.continuation.yield(credentials)
        }

        public func read(serverURL: URL) async throws -> ServerCredentials? {
            switch backend {
            case .fileSystem:
                let paths = try await CredentialFileLocator.paths(
                    defaultPath: credentialsFilePath(serverURL: serverURL),
                    fileSystem: fileSystem
                )
                let path = paths[0]
                guard try await fileSystem.exists(path) else { return nil }
                CredentialFileLocator.restrictExistingPermissions(of: path)
                return try CredentialFileLocator.decode(try await fileSystem.readFile(at: path), serverURL: serverURL)
            }
        }

        public func get(serverURL: URL) async throws -> ServerCredentials {
            guard let credentials = try await read(serverURL: serverURL)
            else {
                throw ServerCredentialsStoreError.credentialsNotFound
            }

            return credentials
        }

        public func holdsAnotherOrigin(serverURL: URL) async throws -> Bool {
            let paths = try await CredentialFileLocator.paths(
                defaultPath: credentialsFilePath(serverURL: serverURL),
                fileSystem: fileSystem
            )
            return try await CredentialFileLocator.holdsAnotherOrigin(paths[0], serverURL: serverURL, fileSystem: fileSystem)
        }

        public func delete(serverURL: URL) async throws {
            switch backend {
            case .fileSystem:
                try await CredentialFileLocator.delete(
                    defaultPath: credentialsFilePath(serverURL: serverURL),
                    serverURL: serverURL,
                    fileSystem: fileSystem
                )
            }

            credentialsChangedContinuation.continuation.yield(nil)
        }

        fileprivate func credentialsFilePath(serverURL: URL) throws -> AbsolutePath {
            guard let components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
                  let host = components.host
            else {
                throw ServerCredentialsStoreError.invalidServerURL(serverURL.absoluteString)
            }
            let fileName = try CredentialFileLocator.fileName(host: host, serverURL: serverURL)
            return try configDirectory.appending(RelativePath(validating: "credentials/\(fileName)"))
        }

        #if DEBUG
            public static var mocked: MockServerCredentialsStoring? { current as? MockServerCredentialsStoring }
        #endif
    }
#endif
