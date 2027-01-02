import FileSystem
import Foundation
import Mockable
import OpenAPIRuntime
import Path
import TuistHTTP
import TuistLogging

#if canImport(TuistProcess)
    import TuistProcess
#endif

#if canImport(TuistOIDC)
    import TuistEnvironment
    import TuistOIDC
#endif

#if canImport(TuistSupport)
    import TuistAlert
    import TuistConstants
    import TuistEnvironment
    import TuistSupport
#endif

public enum ServerAuthenticationControllerError: LocalizedError, Equatable {
    case failToLaunchRefreshProcess(command: String, arguments: [String], serverURL: URL)
    case timedOut(seconds: Int, serverURL: URL)
    case cantRefreshWithLockingAndBackground
    case workloadSessionExpired(serverURL: URL)
    case workloadSessionRenewalRefused(serverURL: URL, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .failToLaunchRefreshProcess(command, arguments, serverURL):
            let command = ([command] + arguments).joined(separator: " ")
            return
                "The refreshing of the access and refresh token pair for the URL \(serverURL.absoluteString) failed running the following command: \(command)"
        case let .timedOut(seconds, serverURL):
            return
                "The refreshing of the access and refresh token pair for the URL \(serverURL.absoluteString) failed after \(seconds) seconds."
        case .cantRefreshWithLockingAndBackground:
            return
                "The refreshing with background and locking configurations enabled is not a valid configuration (liley a bug)."
        case let .workloadSessionExpired(serverURL):
            return
                "The session for \(serverURL.absoluteString) came from a workload identity and expired. It has no refresh token, so it renews only where a workload identity is available, such as with TUIST_OIDC_TOKEN set."
        case let .workloadSessionRenewalRefused(serverURL, reason):
            return
                "The session for \(serverURL.absoluteString) came from a workload identity and expired, and the server refused to renew it with this environment's workload identity: \(reason) Run the command again where a current workload identity is available."
        }
    }
}

@Mockable
public protocol ServerAuthenticationControlling: Sendable {
    func authenticationToken(serverURL: URL) async throws -> AuthenticationToken?
    func authenticationToken(serverURL: URL, refreshIfNeeded: Bool) async throws
        -> AuthenticationToken?
    func refreshToken(serverURL: URL) async throws
    func refreshToken(serverURL: URL, inBackground: Bool, locking: Bool, forceInProcessLock: Bool)
        async throws
}

public enum AuthenticationTokenStatus {
    case valid(AuthenticationToken)
    case expired
    case absent
}

public enum AuthenticationToken: Equatable, CustomStringConvertible {
    /// The token represents a user session. User sessions are typically used in
    /// local environments where the user can be guided through an interactive
    /// authentication workflow
    case user(accessToken: JWT, refreshToken: JWT)

    /// The token represents a project session. Project sessions are typically used
    /// in CI environments where limited scopes are desired for security reasons.
    case project(String)

    /// The token represents an account session without a refresh token, typically obtained via OIDC
    /// from a CI provider. These tokens cannot be refreshed and are valid until expiry.
    case account(JWT)

    /// It returns the value of the token
    public var value: String {
        switch self {
        case .user(let accessToken, refreshToken: _):
            return accessToken.token
        case let .project(token):
            return token
        case let .account(accessToken):
            return accessToken.token
        }
    }

    public var description: String {
        switch self {
        case .user:
            return "User token: \(value)"
        case let .project(token):
            return "Project token: \(token)"
        case .account:
            return "Account token: \(value)"
        }
    }
}

private actor CredentialRefreshLock {
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func withLock<Value>(key: String, action: () async throws -> Value) async throws -> Value {
        if waiters[key] != nil {
            await withCheckedContinuation { continuation in
                waiters[key, default: []].append(continuation)
                #if canImport(TuistSupport)
                    Logger.current.debug("Waiting for credential refresh lock \(key)")
                #endif
            }
        } else {
            waiters[key] = []
        }
        defer {
            if waiters[key]?.isEmpty == false {
                waiters[key]?.removeFirst().resume()
            } else {
                waiters[key] = nil
            }
        }
        return try await action()
    }
}

#if canImport(TuistSupport)
    /// Actor responsible for serializing file system lock operations to prevent race conditions
    private actor FileSystemLockActor {
        private let fileSystem: FileSysteming

        init(fileSystem: FileSysteming) {
            self.fileSystem = fileSystem
        }

        func withLock<T>(
            lockfilePath: AbsolutePath,
            serverURL: URL,
            maxAttempts: Int = 30,
            retryInterval: UInt64 = 500, // Milliseconds
            action: (_ complete: () async throws -> Void) async throws -> Void,
            fetchActionResult: () async throws -> T?
        ) async throws -> T {
            return try await performLocked(
                lockfilePath: lockfilePath,
                serverURL: serverURL,
                attemptCount: 0,
                maxAttempts: maxAttempts,
                retryInterval: retryInterval,
                action: action,
                fetchActionResult: fetchActionResult
            )
        }

        private func performLocked<T>(
            lockfilePath: AbsolutePath,
            serverURL: URL,
            attemptCount: Int,
            maxAttempts: Int,
            retryInterval: UInt64,
            action: (_ complete: () async throws -> Void) async throws -> Void,
            fetchActionResult: () async throws -> T?
        ) async throws -> T {
            // Check if we already have the result
            if let result = try await fetchActionResult() {
                return result
            }

            if attemptCount >= maxAttempts {
                throw ServerAuthenticationControllerError.timedOut(
                    seconds: maxAttempts * Int(retryInterval) / 1000,
                    serverURL: serverURL
                )
            }

            let lockFileExists = try await fileSystem.exists(lockfilePath)
            let secondsSinceLastModified: Double? =
                if lockFileExists,
                let lastModificationDate = try await fileSystem
                .fileMetadata(at: lockfilePath)?.lastModificationDate {
                    Date().timeIntervalSince(lastModificationDate)
                } else {
                    nil
                }

            if !lockFileExists
                || (secondsSinceLastModified != nil && secondsSinceLastModified! > 10)
            {
                // Create directories if needed
                if !(try await fileSystem.exists(lockfilePath.parentDirectory)) {
                    try await fileSystem.makeDirectory(at: lockfilePath.parentDirectory)
                }

                // Remove stale lock file if it exists
                if try await fileSystem.exists(lockfilePath) {
                    try await fileSystem.remove(lockfilePath)
                }

                // Create lock file
                try? await fileSystem.touch(lockfilePath)

                // Perform the action
                try await action {
                    try? await fileSystem.remove(lockfilePath)
                }
            }

            // Check if result is now available
            if let result = try await fetchActionResult() {
                return result
            }

            // Wait and retry
            try await Task.sleep(nanoseconds: retryInterval * 1_000_000)

            return try await performLocked(
                lockfilePath: lockfilePath,
                serverURL: serverURL,
                attemptCount: attemptCount + 1,
                maxAttempts: maxAttempts,
                retryInterval: retryInterval,
                action: action,
                fetchActionResult: fetchActionResult
            )
        }
    }
#endif

// swiftlint:disable:next type_body_length
public struct ServerAuthenticationController: ServerAuthenticationControlling {
    private let refreshAuthTokenService: RefreshAuthTokenServicing
    private let refreshOAuthTokenService: RefreshOAuthTokenServicing
    private let exchangeOIDCTokenService: ExchangeOIDCTokenServicing
    private let fileSystem: FileSysteming
    private let cachedValueStore: CachedValueStoring
    private let authenticationSession = ServerAuthenticationSession.current
    private let sessionID = ServerAuthenticationSession.current.id
    private static let credentialRefreshLock = CredentialRefreshLock()
    #if canImport(TuistSupport)
        /// Shared actor instance across all ServerAuthenticationController instances
        private static let fileSystemLockActor: FileSystemLockActor = .init(
            fileSystem: FileSystem()
        )
    #endif

    #if canImport(TuistProcess)
        private let backgroundProcessRunner: BackgroundProcessRunning
    #endif

    #if canImport(TuistProcess)
        public init(
            refreshAuthTokenService: RefreshAuthTokenServicing = RefreshAuthTokenService(),
            refreshOAuthTokenService: RefreshOAuthTokenServicing = RefreshOAuthTokenService(),
            exchangeOIDCTokenService: ExchangeOIDCTokenServicing = ExchangeOIDCTokenService(),
            fileSystem: FileSysteming = FileSystem(),
            backgroundProcessRunner: BackgroundProcessRunning = BackgroundProcessRunner(),
            cachedValueStore: CachedValueStoring = CachedValueStore.current
        ) {
            self.refreshAuthTokenService = refreshAuthTokenService
            self.refreshOAuthTokenService = refreshOAuthTokenService
            self.exchangeOIDCTokenService = exchangeOIDCTokenService
            self.fileSystem = fileSystem
            self.backgroundProcessRunner = backgroundProcessRunner
            self.cachedValueStore = cachedValueStore
        }
    #else
        public init(
            refreshAuthTokenService: RefreshAuthTokenServicing = RefreshAuthTokenService(),
            refreshOAuthTokenService: RefreshOAuthTokenServicing = RefreshOAuthTokenService(),
            exchangeOIDCTokenService: ExchangeOIDCTokenServicing = ExchangeOIDCTokenService(),
            fileSystem: FileSysteming = FileSystem(),
            cachedValueStore: CachedValueStoring = CachedValueStore.current
        ) {
            self.refreshAuthTokenService = refreshAuthTokenService
            self.refreshOAuthTokenService = refreshOAuthTokenService
            self.exchangeOIDCTokenService = exchangeOIDCTokenService
            self.fileSystem = fileSystem
            self.cachedValueStore = cachedValueStore
        }
    #endif

    @discardableResult public func authenticationToken(serverURL: URL)
        async throws -> AuthenticationToken?
    {
        try await authenticationToken(serverURL: serverURL, refreshIfNeeded: true)
    }

    @discardableResult public func authenticationToken(
        serverURL: URL,
        refreshIfNeeded: Bool
    ) async throws -> AuthenticationToken? {
        try authenticationSession.validate(sessionID)
        let token = try await ServerAuthenticationSession.$expectedID.withValue(sessionID) {
            try await sessionAuthenticationToken(serverURL: serverURL, refreshIfNeeded: refreshIfNeeded)
        }
        try authenticationSession.validate(sessionID)
        return token
    }

    private func sessionAuthenticationToken(serverURL: URL, refreshIfNeeded: Bool) async throws -> AuthenticationToken? {
        #if canImport(TuistSupport)
            if let environmentToken = try await environmentToken() {
                return environmentToken
            }
        #endif

        try await signInWithWorkloadIdentityIfSignedOut(serverURL: serverURL)

        if !refreshIfNeeded {
            switch try await tokenStatus(serverURL: serverURL, forceRefresh: false) {
            case let .valid(token):
                return token
            case .expired, .absent:
                return nil
            }
        }

        // Memoize the resolved token in the shared value store, bounded by the
        // token's own expiry, so hot callers — chiefly `tuist auth token`, which
        // the CAS proxy shells out to for its bearer — don't re-resolve (a keychain
        // read on macOS, which serializes through securityd) on every call. The
        // refresh/rotation flow still runs whenever the memoized entry lapses
        // shortly before the token expires. Keyed distinctly from the refresh
        // lock so the two do not collide.
        return try await cachedValueStore.getValue(
            key: "authentication-token-\(serverURL.absoluteString)\(sessionID.map { "-\($0)" } ?? "")"
        ) { () -> (value: AuthenticationToken, expiresAt: Date?)? in
            guard let token = try await authenticationTokenRefreshingIfNeeded(
                serverURL: serverURL,
                forceRefresh: false,
                inBackground: ServerAuthenticationConfig.current.backgroundRefresh,
                locking: true
            ) else {
                // An absent result is not memoized, so a fresh login is picked up
                // on the next call.
                return nil
            }
            return (value: token, expiresAt: Self.memoizationExpiry(for: token))
        }
    }

    /// In-memory memoization horizon for a resolved token. User/account tokens are
    /// cached until shortly before their JWT expiry so the refresh path re-runs in
    /// time; project tokens carry no refreshable expiry so they get a short TTL.
    private static func memoizationExpiry(for token: AuthenticationToken) -> Date? {
        switch token {
        case let .user(accessToken, _):
            return accessToken.expiryDate.addingTimeInterval(-60)
        case let .account(accessToken):
            return accessToken.expiryDate.addingTimeInterval(-60)
        case .project:
            return Date().addingTimeInterval(300)
        }
    }

    private func preservingCredentialsOnUnauthorizedError<T>(
        serverURL: URL, action: () async throws -> T
    ) async throws -> T {
        // Snapshot the refresh token before the action so we can detect a peer
        // process rotating it while our refresh request was in flight. Without
        // this, two parallel `tuist` invocations can race: the slower one POSTs
        // a now-revoked refresh token, the server responds 401, and we used to
        // wipe the credentials file even though the on-disk credentials had
        // already been refreshed by the peer.
        let refreshTokenBeforeAction = try? await ServerCredentialsStore.current
            .read(serverURL: serverURL)?.refreshToken
        do {
            return try await action()
        } catch let error as RefreshAuthTokenServiceError {
            try authenticationSession.validate(sessionID)
            if case .unauthorized = error {
                let refreshTokenAfterAction = try? await ServerCredentialsStore.current
                    .read(serverURL: serverURL)?.refreshToken
                let credentialsChangedDuringRefresh = refreshTokenBeforeAction != refreshTokenAfterAction
                Logger.current.debug(
                    "Unauthorized refresh handled credentials_changed_during_refresh=\(credentialsChangedDuringRefresh)"
                )
                if credentialsChangedDuringRefresh {
                    #if canImport(TuistSupport)
                        Logger.current.debug(
                            "Refresh token for \(serverURL) was rotated by another process; preserving credentials"
                        )
                    #endif
                } else {
                    if let credentials = try await ServerCredentialsStore.current.read(serverURL: serverURL),
                       credentials.refreshToken == refreshTokenBeforeAction
                    {
                        try await ServerCredentialsStore.current.store(credentials: ServerCredentials(
                            accessToken: credentials.accessToken, refreshToken: credentials.refreshToken,
                            oauthClientID: credentials.oauthClientID, rejected: true
                        ), serverURL: serverURL)
                    }
                    Logger.current.debug("Marked rejected credentials for \(serverURL); sign in again or sign out explicitly")
                }
            }
            throw error
        } catch {
            throw error
        }
    }

    public func refreshToken(
        serverURL: URL, inBackground: Bool, locking: Bool, forceInProcessLock: Bool
    ) async throws {
        try authenticationSession.validate(sessionID)
        _ = try await ServerAuthenticationSession.$expectedID.withValue(sessionID) {
            try await authenticationTokenRefreshingIfNeeded(
                serverURL: serverURL,
                forceRefresh: true,
                inBackground: inBackground,
                locking: locking,
                forceInProcessLock: forceInProcessLock
            )
        }
        try authenticationSession.validate(sessionID)
    }

    public func refreshToken(serverURL: URL) async throws {
        try await refreshToken(
            serverURL: serverURL,
            inBackground: ServerAuthenticationConfig.current.backgroundRefresh,
            locking: true,
            forceInProcessLock: false
        )
    }

    @discardableResult private func authenticationTokenRefreshingIfNeeded(
        serverURL: URL,
        forceRefresh: Bool,
        inBackground: Bool,
        locking: Bool,
        forceInProcessLock: Bool = false
    ) async throws
        -> AuthenticationToken?
    {
        #if canImport(TuistSupport)
            Logger.current.debug("Refreshing authentication token for \(serverURL) if needed")
        #endif

        if forceRefresh, locking {
            return try await cachedValueStore.getValue(
                key: forceRefreshLockKey(serverURL: serverURL)
            ) {
                try await executeRefresh(serverURL: serverURL, forceRefresh: true)
            }
        }

        let fetchActionResult = { () async throws -> AuthenticationToken? in
            switch try await tokenStatus(serverURL: serverURL, forceRefresh: false) {
            case let .valid(token):
                return token
            case .expired, .absent:
                return nil
            }
        }

        let status = try await tokenStatus(serverURL: serverURL, forceRefresh: forceRefresh)
        // Nothing here can renew such a session, so fail at once instead of retrying the refresh under the
        // shared lock for its full timeout, which made every process that could renew it wait behind this one.
        if case .expired = status, try await isUnrenewableWorkloadSession(serverURL: serverURL) {
            throw ServerAuthenticationControllerError.workloadSessionExpired(serverURL: serverURL)
        }
        // A workload session renews with one exchange and has no refresh token to rotate, so it renews here, where
        // a refused identity reaches the caller, not in a background helper this process would poll until timing out.
        var inBackground = inBackground
        if inBackground, case .expired = status, case .account = try await fetchTokenFromStore(serverURL: serverURL) {
            inBackground = false
        }

        switch (status, inBackground, locking) {
        case let (.valid(token), _, _):
            return token
        case (.absent, _, _):
            return nil
        case (.expired, false, true): // Foreground with locking
            if forceInProcessLock {
                return try await inProcessLockedRefresh(
                    serverURL: serverURL, forceRefresh: forceRefresh
                )
            } else {
                #if canImport(TuistSupport)
                    return try await cachedValueStore.getValue(key: lockKey(serverURL: serverURL)) {
                        let token = try await fileSystemLocked(
                            serverURL: serverURL,
                            action: { deleteLockfile in
                                do {
                                    _ = try await executeRefresh(serverURL: serverURL, forceRefresh: forceRefresh)
                                    try await deleteLockfile()
                                } catch {
                                    try await deleteLockfile()
                                    throw error
                                }
                            }, fetchActionResult: fetchActionResult
                        )
                        switch token {
                        case .project:
                            return (token, nil as Date?)
                        case let .account(accessToken):
                            return (token, cacheExpirationDate(for: accessToken))
                        case let .user(accessToken: accessToken, refreshToken: _):
                            return (token, cacheExpirationDate(for: accessToken))
                        }
                    }
                #else
                    return try await inProcessLockedRefresh(
                        serverURL: serverURL, forceRefresh: forceRefresh
                    )
                #endif
            }
        case (.expired, false, false): // Foreground without locking
            return try await executeRefresh(serverURL: serverURL, forceRefresh: forceRefresh)?.value
        case (.expired, true, true): // Background with locking
            #if canImport(TuistProcess)
                return try await cachedValueStore.getValue(key: lockKey(serverURL: serverURL)) {
                    let token = try await Self.fileSystemLockActor.withLock(
                        lockfilePath: lockFilePath(serverURL: serverURL),
                        serverURL: serverURL,
                        action: { _ in
                            try await spawnRefreshProcess(serverURL: serverURL)
                        },
                        fetchActionResult: fetchActionResult
                    )
                    switch token {
                    case .project:
                        return (token, nil as Date?)
                    case let .account(accessToken):
                        return (token, cacheExpirationDate(for: accessToken))
                    case let .user(accessToken: accessToken, refreshToken: _):
                        return (token, cacheExpirationDate(for: accessToken))
                    }
                }
            #else
                return nil
            #endif
        case (.expired, true, false): // Background without locking
            throw ServerAuthenticationControllerError.cantRefreshWithLockingAndBackground
        }
    }

    func inProcessLockedRefresh(serverURL: URL, forceRefresh: Bool) async throws
        -> AuthenticationToken?
    {
        return try await cachedValueStore.getValue(key: lockKey(serverURL: serverURL)) {
            return try await executeRefresh(serverURL: serverURL, forceRefresh: forceRefresh)
        }
    }

    #if canImport(TuistSupport)
        func fileSystemLocked<T>(
            serverURL: URL,
            attemptCount: Int = 0,
            action: (_ complete: () async throws -> Void) async throws -> Void,
            fetchActionResult: () async throws -> T?
        ) async throws -> T {
            let lockfilePath = lockFilePath(serverURL: serverURL)
            let maxAttempts = 30
            let retryInterval: UInt64 = 500 // Miliseconds
            if let result = try await fetchActionResult() { return result }

            if attemptCount >= maxAttempts {
                throw ServerAuthenticationControllerError.timedOut(
                    seconds: maxAttempts * Int(retryInterval) / 1000,
                    serverURL: serverURL
                )
            }

            let lockFileExists = try await fileSystem.exists(lockfilePath)
            let secondsSinceLastModified: Double? =
                if lockFileExists,
                let lastModificationDate = try await fileSystem
                .fileMetadata(at: lockfilePath)?.lastModificationDate {
                    Date().timeIntervalSince(lastModificationDate)
                } else {
                    nil
                }

            if !lockFileExists
                || (secondsSinceLastModified != nil && secondsSinceLastModified! > 10)
            {
                if !(try await fileSystem.exists(lockfilePath.parentDirectory)) {
                    try await fileSystem.makeDirectory(at: lockfilePath.parentDirectory)
                }
                if try await fileSystem.exists(lockfilePath) {
                    try await fileSystem.remove(lockfilePath)
                }

                try? await fileSystem.touch(lockfilePath)

                try await action {
                    // When the action runs in the foreground, the action can use this closure
                    // to notify that the action has been completed and therefore the lockfile
                    // can be deleted.
                    // In the background, the lockfile is deleted by the background task.
                    try? await fileSystem.remove(lockfilePath)
                }
            }

            // In the case of actions running in the foreground, the result
            // will be available right after the action completion
            if let result = try await fetchActionResult() { return result }

            try await Task.sleep(nanoseconds: retryInterval * 1_000_000)

            return try await fileSystemLocked(
                serverURL: serverURL,
                attemptCount: attemptCount + 1,
                action: action,
                fetchActionResult: fetchActionResult
            )
        }

    #endif

    #if canImport(TuistProcess)
        func spawnRefreshProcess(serverURL: URL) async throws {
            try backgroundProcessRunner.runInBackground(
                [Environment.current.currentExecutablePath()?.pathString ?? ""] + [
                    "auth",
                    "refresh-token",
                    serverURL.absoluteString,
                ], environment: ProcessInfo.processInfo.environment
            )
        }
    #endif

    func tokenStatus(serverURL: URL, forceRefresh: Bool) async throws -> AuthenticationTokenStatus {
        guard let token = try await fetchTokenFromStore(serverURL: serverURL) else {
            recordTokenStatus("absent")
            return .absent
        }

        switch token {
        case .project:
            recordTokenStatus("valid_project")
            return .valid(token)
        case let .account(accessToken):
            let now = Date.now()
            let expiresIn = accessToken.expiryDate.timeIntervalSince(now)
            if expiresIn < 30 {
                recordTokenStatus("expired_account", accessToken: accessToken)
                return .expired
            }
            recordTokenStatus("valid_account", accessToken: accessToken)
            return .valid(token)
        case let .user(
            accessToken, refreshToken
        ):
            // We consider a token to be expired if the expiration date is in the past or 30 seconds from now
            let now = Date.now()
            let expiresIn = accessToken.expiryDate
                .timeIntervalSince(now)
            let refresh = expiresIn < 30 || forceRefresh
            if refresh {
                recordTokenStatus("expired_user", accessToken: accessToken, refreshToken: refreshToken)
                return .expired
            }
            recordTokenStatus("valid_user", accessToken: accessToken, refreshToken: refreshToken)
            return .valid(
                .user(
                    accessToken: accessToken,
                    refreshToken: refreshToken
                )
            )
        }
    }

    private func recordTokenStatus(
        _ status: String,
        accessToken: JWT? = nil,
        refreshToken: JWT? = nil
    ) {
        Logger.current.debug(
            "Token status evaluated status=\(status) \(expirationDescription(accessToken: accessToken, refreshToken: refreshToken))"
        )
    }

    func executeRefresh(serverURL: URL, forceRefresh: Bool) async throws -> (
        value: AuthenticationToken, expiresAt: Date?
    )? {
        let credentialKey = try (ServerCredentialsStore.current as? ServerCredentialsStore)?
            .storageKey(serverURL: serverURL) ?? serverURL.absoluteString

        // Background helpers and forced refreshes use different outer locks, but must
        // serialize rotation and credential cleanup against the same credential store.
        // Serialize before entering the cache so a forced refresh cannot inherit an
        // ordinary caller's in-flight result. The cache supplies cross-process locking.
        let key = "credential-refresh-\(Self.stableHash(credentialKey))"
        return try await Self.credentialRefreshLock.withLock(key: key) {
            try await cachedValueStore.getValue(key: key) {
                let result = try await refreshCredentials(serverURL: serverURL, forceRefresh: forceRefresh)
                return result.map { (value: $0, expiresAt: Date.distantPast) }
            }
        }
    }

    private func refreshCredentials(serverURL: URL, forceRefresh: Bool) async throws -> (
        value: AuthenticationToken, expiresAt: Date?
    )? {
        return try await preservingCredentialsOnUnauthorizedError(serverURL: serverURL) {
            guard let token = try await fetchTokenFromStore(serverURL: serverURL) else {
                return nil
            }

            let upToDateToken: AuthenticationToken
            var expiresAt: Date?

            switch token {
            case .project:
                upToDateToken = token
            case let .account(accessToken):
                let renewedAccessToken = try await renewedWorkloadAccessToken(
                    serverURL: serverURL,
                    accessToken: accessToken,
                    forceRefresh: forceRefresh
                )
                upToDateToken = .account(renewedAccessToken ?? accessToken)
                expiresAt = cacheExpirationDate(for: renewedAccessToken ?? accessToken)
            case let .user(
                accessToken, refreshToken
            ):
                // We consider a token to be expired if the expiration date is in the past or 30 seconds from now
                let now = Date.now()
                let expiresIn = accessToken.expiryDate
                    .timeIntervalSince(now)
                let refresh = expiresIn < 30 || forceRefresh

                #if canImport(TuistSupport)
                    if refresh {
                        Logger.current.debug(
                            "Access token expires in less than \(expiresIn) seconds. Renewing..."
                        )
                    } else {
                        Logger.current.debug(
                            "Access token expires in \(expiresIn) seconds and it is still valid"
                        )
                    }
                #endif
                if refresh {
                    Logger.current.debug(
                        "Token refresh started \(expirationDescription(accessToken: accessToken, refreshToken: refreshToken))"
                    )
                    let tokens = try await refreshTokens(
                        serverURL: serverURL, refreshToken: refreshToken
                    )
                    #if canImport(TuistSupport)
                        Logger.current.debug("Access token refreshed for \(serverURL)")
                    #endif
                    let accessToken = try JWT.parse(tokens.accessToken)
                    upToDateToken = .user(
                        accessToken: accessToken,
                        refreshToken: try JWT.parse(tokens.refreshToken)
                    )
                    expiresAt = cacheExpirationDate(for: accessToken)
                } else {
                    upToDateToken = .user(
                        accessToken: accessToken,
                        refreshToken: refreshToken
                    )
                    expiresAt = cacheExpirationDate(for: accessToken)
                }
            }

            return (value: upToDateToken, expiresAt: expiresAt)
        }
    }

    /// Account tokens exchanged from an OIDC token have no refresh token. Where the environment can mint a
    /// new workload identity, an expiring session is renewed by exchanging one, the way Amp's trust recipes
    /// re-mint before a cloud credential expires. A failed renewal keeps the session it had, unless the server
    /// refused the identity and the session is already read as expired: nothing would renew it then, and keeping
    /// it made the caller retry under the refresh lock until it timed out. An identity outlives its use, such as a
    /// sandbox command's token in a process left running after the command ended.
    private func renewedWorkloadAccessToken(
        serverURL: URL,
        accessToken: JWT,
        forceRefresh: Bool
    ) async throws -> JWT? {
        #if canImport(TuistOIDC)
            let expired = accessToken.expiryDate.timeIntervalSince(Date.now()) < 30
            guard CIOIDCAuthenticator().hasWorkloadIdentity, forceRefresh || expired else { return nil }
            Logger.current.debug("Renewing the workload identity session for \(serverURL)")
            do {
                return try JWT.parse(try await exchangeWorkloadIdentityToken(serverURL: serverURL))
            } catch let error as ExchangeOIDCTokenServiceError {
                Logger.current.debug("Renewing the workload identity session for \(serverURL) failed: \(error)")
                switch error {
                case let .unauthorized(reason), let .forbidden(reason):
                    guard expired else { return nil }
                    throw ServerAuthenticationControllerError.workloadSessionRenewalRefused(
                        serverURL: serverURL, reason: reason
                    )
                case .badRequest, .unknownError:
                    return nil
                }
            } catch {
                Logger.current.debug("Renewing the workload identity session for \(serverURL) failed: \(error)")
                return nil
            }
        #else
            return nil
        #endif
    }

    /// An expired account session without a refresh token, such as one exchanged from a workload identity, in an
    /// environment without a workload identity to exchange again: a process that outlives the identity's command,
    /// such as the cache proxy's agent. Reads the store again, so a session another process just renewed counts.
    private func isUnrenewableWorkloadSession(serverURL: URL) async throws -> Bool {
        guard case let .account(accessToken) = try await fetchTokenFromStore(serverURL: serverURL),
              accessToken.expiryDate.timeIntervalSince(Date.now()) < 30
        else { return false }
        #if canImport(TuistOIDC)
            return !CIOIDCAuthenticator().hasWorkloadIdentity
        #else
            return true
        #endif
    }

    /// Where the environment offers a workload identity (CI providers, Amp orbs, a supplied
    /// `TUIST_OIDC_TOKEN`), a signed-out CLI signs in on its own by exchanging it, so CI needs no
    /// `tuist auth login` step. A refused exchange, such as from a repository or workspace no account
    /// connected, leaves the CLI signed out and is not retried in this process.
    private func signInWithWorkloadIdentityIfSignedOut(serverURL: URL) async throws {
        #if canImport(TuistOIDC)
            guard CIOIDCAuthenticator().hasWorkloadIdentity else { return }
            _ = try await cachedValueStore.getValue(
                key: "workload-identity-sign-in-\(serverURL.absoluteString)\(sessionID.map { "-\($0)" } ?? "")"
            ) { () -> (value: Bool, expiresAt: Date?)? in
                guard try await ServerCredentialsStore.current.read(serverURL: serverURL) == nil else {
                    return (value: true, expiresAt: nil)
                }
                // Credential files are per host, so storing this session would sign the person out of the origin
                // they signed in to, such as when a repository names `http://` for their HTTPS server.
                if let store = ServerCredentialsStore.current as? ServerCredentialsStore,
                   try await store.holdsAnotherOrigin(serverURL: serverURL)
                {
                    return (value: false, expiresAt: nil)
                }
                do {
                    _ = try await exchangeWorkloadIdentityToken(serverURL: serverURL)
                    Logger.current.debug("Signed in to \(serverURL) with the workload identity")
                    return (value: true, expiresAt: nil)
                } catch {
                    Logger.current.debug("Signing in to \(serverURL) with the workload identity failed: \(error)")
                    return (value: false, expiresAt: nil)
                }
            }
        #endif
    }

    #if canImport(TuistOIDC)
        private func exchangeWorkloadIdentityToken(serverURL: URL) async throws -> String {
            let accessToken = try await exchangeOIDCTokenService.exchangeOIDCToken(
                oidcToken: try await CIOIDCAuthenticator().fetchOIDCToken(),
                serverURL: serverURL
            )
            try await ServerCredentialsStore.current.store(
                credentials: ServerCredentials(accessToken: accessToken),
                serverURL: serverURL
            )
            return accessToken
        }
    #endif

    #if canImport(TuistSupport)
        private func lockFilePath(serverURL: URL) -> AbsolutePath {
            let key = lockKey(serverURL: serverURL)
            // Use a sanitized version of the key for the filename
            let sanitizedKey = key.replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
                .replacingOccurrences(of: " ", with: "_")

            return Environment.current.stateDirectory
                .appending(component: "auth-locks")
                .appending(component: "\(sanitizedKey).lock")
        }
    #endif

    private func lockKey(serverURL: URL) -> String {
        "token_\(serverURL.absoluteString)\(sessionID.map { "-\($0)" } ?? "")"
    }

    private func forceRefreshLockKey(serverURL: URL) async throws -> String {
        guard let token = try await fetchTokenFromStore(serverURL: serverURL) else {
            return "\(lockKey(serverURL: serverURL))_force_refresh_absent"
        }

        return "\(lockKey(serverURL: serverURL))_force_refresh_\(Self.stableHash(token.value))"
    }

    private func fetchTokenFromStore(serverURL: URL) async throws -> AuthenticationToken? {
        try authenticationSession.validate(sessionID)
        let credentials: ServerCredentials? = try await ServerCredentialsStore.current.read(
            serverURL: serverURL
        )
        try authenticationSession.validate(sessionID)
        return try credentials.map {
            guard $0.rejected != true else { throw ServerReportPublishingError.invalidCredentials }
            let accessToken = try JWT.parse($0.accessToken)
            if accessToken.type == "account" {
                // Account tokens issued by the OAuth authorization server, such as the ones the Tuist app
                // signs in with, carry an account refresh token and go through the same refresh flow as user tokens.
                guard let refreshToken = $0.refreshToken.flatMap({ try? JWT.parse($0) }),
                      refreshToken.type == "account"
                else { return .account(accessToken) }
                return .user(accessToken: accessToken, refreshToken: refreshToken)
            } else {
                guard let refreshToken = $0.refreshToken else {
                    throw ServerReportPublishingError.invalidCredentials
                }
                return .user(
                    accessToken: accessToken,
                    refreshToken: try JWT.parse(refreshToken)
                )
            }
        }
    }

    static func stableHash(_ value: String) -> String {
        let hash = value.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private func cacheExpirationDate(for token: JWT) -> Date {
        token.expiryDate.addingTimeInterval(-30)
    }

    private func environmentToken() async throws -> AuthenticationToken? {
        #if canImport(TuistSupport)
            if let configToken = Environment.current.tuistVariables[
                Constants.EnvironmentVariables.token
            ] {
                return .project(configToken)
            } else if let deprecatedToken = Environment.current.tuistVariables[
                Constants.EnvironmentVariables.deprecatedToken
            ] {
                AlertController.current
                    .warning(
                        .alert(
                            "Use `TUIST_TOKEN` environment variable instead of `TUIST_CONFIG_TOKEN` to authenticate on the CI"
                        )
                    )
                return .project(deprecatedToken)
            } else if let deprecatedCloudToken = Environment.current.tuistVariables[
                "TUIST_CONFIG_CLOUD_TOKEN"
            ] {
                AlertController.current
                    .warning(
                        .alert(
                            "Use `TUIST_TOKEN` environment variable instead of `TUIST_CONFIG_CLOUD_TOKEN` to authenticate on the CI"
                        )
                    )
                return .project(deprecatedCloudToken)
            } else {
                return nil
            }
        #else
            return nil
        #endif
    }

    func isTuistDevURL(_ serverURL: URL) -> Bool {
        // URL fails if one of the URLs has a trailing slash and the other not.
        return serverURL.absoluteString.hasPrefix("https://tuist.dev")
    }

    private func refreshTokens(
        serverURL: URL,
        refreshToken: JWT
    ) async throws -> ServerAuthenticationTokens {
        try await authenticationSession.withRefresh(id: sessionID) {
            try await ServerAuthenticationSession.$expectedID.withValue(sessionID) {
                try await refreshSessionTokens(serverURL: serverURL, refreshToken: refreshToken)
            }
        }
    }

    private func refreshSessionTokens(serverURL: URL, refreshToken: JWT) async throws -> ServerAuthenticationTokens {
        try authenticationSession.validate(sessionID)
        do {
            let credentials = try await ServerCredentialsStore.current.read(serverURL: serverURL)
            let newTokens = if refreshToken.type == "account" || refreshToken.type == "personal" {
                try await refreshOAuthTokenService.refreshTokens(
                    serverURL: serverURL,
                    refreshToken: refreshToken.token
                )
            } else {
                try await refreshAuthTokenService.refreshTokens(
                    serverURL: serverURL,
                    refreshToken: refreshToken.token
                )
            }
            try authenticationSession.validate(sessionID)
            // The server answers a refresh token spent within the last minute with the pair that first
            // exchange minted, which a peer process may have rotated since. Storing it would replace the
            // peer's live pair with a revoked one, so the stored pair wins once it no longer holds the
            // refresh token this exchange spent.
            if let storedCredentials = try await ServerCredentialsStore.current.read(serverURL: serverURL),
               let storedRefreshToken = storedCredentials.refreshToken,
               storedRefreshToken != refreshToken.token,
               storedCredentials.rejected != true
            {
                Logger.current.debug("Refresh token for \(serverURL) was rotated by another process; keeping its credentials")
                return ServerAuthenticationTokens(
                    accessToken: storedCredentials.accessToken,
                    refreshToken: storedRefreshToken
                )
            }
            try await ServerCredentialsStore.current
                .store(
                    credentials: ServerCredentials(
                        accessToken: newTokens.accessToken,
                        refreshToken: newTokens.refreshToken,
                        oauthClientID: credentials?.oauthClientID
                    ),
                    serverURL: serverURL
                )
            let accessToken = try? JWT.parse(newTokens.accessToken)
            let refreshToken = try? JWT.parse(newTokens.refreshToken)
            Logger.current.debug(
                "Token refresh succeeded \(expirationDescription(accessToken: accessToken, refreshToken: refreshToken))"
            )
            return newTokens
        } catch let error as ClientError {
            if ServerErrorClassifier.isTransient(error) {
                Logger.current.debug(
                    "Token refresh deferred for transient error_type=\(String(reflecting: type(of: error.underlyingError)))"
                )
                throw error
            }
            Logger.current.error(
                "Token refresh failed error_type=\(String(reflecting: type(of: error.underlyingError)))"
            )
            throw ClientAuthenticationError.notAuthenticated
        } catch let error as RefreshAuthTokenServiceError {
            Logger.current.error(
                "Token refresh failed error_type=\(String(reflecting: type(of: error)))"
            )
            throw error
        } catch where ServerErrorClassifier.isTransient(error) {
            Logger.current.debug(
                "Token refresh deferred for transient error_type=\(String(reflecting: type(of: error)))"
            )
            throw error
        } catch {
            Logger.current.error(
                "Token refresh failed error_type=\(String(reflecting: type(of: error)))"
            )
            throw ClientAuthenticationError.notAuthenticated
        }
    }

    private func expirationDescription(accessToken: JWT?, refreshToken: JWT?) -> String {
        "access_token_expires_at=\(accessToken.map { format($0.expiryDate) } ?? "unknown") "
            + "refresh_token_expires_at=\(refreshToken.map { format($0.expiryDate) } ?? "unknown")"
    }

    private func format(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
