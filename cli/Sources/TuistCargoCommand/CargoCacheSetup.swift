import Crypto
import FileSystem
import Foundation
import TuistCAS
import TuistEnvironment
import TuistServer
#if os(Linux) || os(Windows)
    import TuistCoreCache
#else
    import TuistCore
#endif

struct CargoCacheSetup {
    private let cacheDirectoriesProvider: any CacheDirectoriesProviding
    private let fileSystem: any FileSysteming
    private let cacheURLStore: any CacheURLStoring
    private let getCacheTokenService: any GetCacheTokenServicing

    init(
        cacheDirectoriesProvider: any CacheDirectoriesProviding = CacheDirectoriesProvider(),
        fileSystem: any FileSysteming = FileSystem(),
        cacheURLStore: any CacheURLStoring = CacheURLStore(),
        getCacheTokenService: any GetCacheTokenServicing = GetCacheTokenService()
    ) {
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
        self.fileSystem = fileSystem
        self.cacheURLStore = cacheURLStore
        self.getCacheTokenService = getCacheTokenService
    }

    struct Session {
        let environment: [String: String]
        let refresh: Task<Void, Never>?
        /// Whether the cache token was written to `TUIST_CARGO_CACHE_TOKEN_FILE`. Fetched while Cargo starts: the
        /// remote connection waits for it, Cargo doesn't.
        var token: Task<Bool, Never>?

        /// Stops fetching and refreshing the token and waits until neither can write again. Both write into the
        /// session directory, so a session calls this before removing it: a build can end before the token arrives,
        /// and a write while the directory is removed fails the removal.
        func close() async {
            token?.cancel()
            refresh?.cancel()
            _ = await token?.value
            await refresh?.value
        }
    }

    static func protect(_ directory: URL) throws {
        #if os(Windows)
            try Environment.restrictAccess(to: directory.path)
        #else
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #endif
    }

    func prepare(_ context: CargoExecutionContext, root: URL) async -> Session? {
        guard context.environment["TUIST_CARGO_INNER_WRAPPER"] == nil else { return nil }
        do {
            let identity = SHA256.hash(data: Data(
                "swift-cargo-v1/\(context.reporting.serverURL.absoluteString)/\(context.reporting.handle.lowercased())".utf8
            )).map { String(format: "%02x", $0) }.joined()
            let path = try cacheDirectoriesProvider.cacheDirectory(for: .cargo).appending(component: identity)
            try await fileSystem.makeDirectory(at: path)
            // Walking every support cache costs more CPU than a warm build's own work, so a session prunes at most hourly.
            let pruned = path.parentDirectory.appending(component: ".tuist-cargo-pruned")
            let lastPruned = (try? FileManager.default.attributesOfItem(atPath: pruned.pathString))?[.modificationDate] as? Date
            if Date().timeIntervalSince(lastPruned ?? .distantPast) >= 3600 {
                try? await SupportCachePruner(cacheDirectoriesProvider: cacheDirectoriesProvider, fileSystem: fileSystem).prune()
                try? Data().write(to: URL(fileURLWithPath: pruned.pathString))
            }
            let cache = URL(fileURLWithPath: path.pathString)
            try Self.protect(cache)
            var environment = context.environment.filter {
                !$0.key.hasPrefix("TUIST_CARGO_CACHE_") && ![
                    "TUIST_CARGO_RECORDER", "TUIST_CARGO_SCRIPT", "TUIST_CARGO_NATIVE", "TUIST_CARGO_TARGET_DIR",
                    "TUIST_CARGO_WORKSPACE_ROOT", CargoReadRecorder.scriptLogVariable,
                ].contains($0.key)
            }
            environment["TUIST_CARGO_CACHE_DIR"] = cache.path
            var refresh: Task<Void, Never>?
            var written: Task<Bool, Never>?
            do {
                let endpoint = try await cacheURLStore.getCacheURL(
                    for: context.reporting.serverURL,
                    accountHandle: context.reporting.handle.split(separator: "/").first.map(String.init)
                )
                let service = getCacheTokenService
                let file = root.appendingPathComponent("cache-token")
                let fetched = Task { () -> CacheToken? in
                    guard let token = try? await service.getCacheToken(
                        serverURL: context.reporting.serverURL, fullHandle: context.reporting.handle
                    ), !Task.isCancelled, (try? Self.writeToken(token.token, file: file)) != nil else { return nil }
                    return token
                }
                // Cancelling the session's task cancels the fetch, which runs on its own so the refresh can wait for it.
                written = Task {
                    await withTaskCancellationHandler { await fetched.value != nil } onCancel: { fetched.cancel() }
                }
                environment["TUIST_CARGO_CACHE_REMOTE_URL"] = endpoint.absoluteString
                environment["TUIST_CARGO_CACHE_NAMESPACE"] = context.reporting.handle.lowercased()
                environment["TUIST_CARGO_CACHE_TOKEN_FILE"] = file.path
                refresh = Task {
                    guard let token = await fetched.value else { return }
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .seconds(max(1, min(60, token.expiresIn / 2))))
                            let refreshed = try await service.getCacheToken(
                                serverURL: context.reporting.serverURL, fullHandle: context.reporting.handle
                            )
                            try Task.checkCancellation()
                            try Self.writeToken(refreshed.token, file: file)
                        } catch { if Task.isCancelled { return } }
                    }
                }
            } catch {}
            return Session(environment: environment, refresh: refresh, token: written)
        } catch { return nil }
    }

    static func readOnlyMarker(environment: [String: String]) -> URL? {
        environment["TUIST_CARGO_CACHE_TOKEN_FILE"].map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("cache-read-only")
        }
    }

    private static func writeToken(_ token: String, file: URL) throws {
        let marker = file.deletingLastPathComponent().appendingPathComponent("cache-read-only")
        let parts = token.split(separator: ".")
        var readOnly = false
        // An advisory hint from the server-issued token; Kura still authorizes every request.
        if parts.count == 3, token.utf8.count <= 1_000_000 {
            var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            if let data = Data(base64Encoded: encoded),
               let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let grants = claims["cache_grants"] as? [String: Any],
               let project = grants["project"] as? [String: Any],
               let writes = project["write"] as? [String] { readOnly = writes.isEmpty }
        }
        if readOnly { try? Data().write(to: marker, options: .atomic) }
        try Data(token.utf8).write(to: file, options: .atomic)
        #if !os(Windows)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #endif
        if !readOnly { try? FileManager.default.removeItem(at: marker) }
    }
}
