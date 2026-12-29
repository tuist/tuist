import AuthenticationServices
import Foundation
import LuftCore
import Network
import OSLog
import Security
import SwiftUI

private let coreLog = Logger(subsystem: "dev.tuist.guild", category: "core")

struct AppProfile: Decodable, Equatable, Identifiable {
    let id: String
    let server: String
    let handle: String?
    let email: String?
    let rejected: Bool
    /// Notifications are on for this profile on this device.
    let push_enabled: Bool
}

struct AppNavigation: Decodable, Equatable {
    enum Tab: String, Decodable, Hashable {
        case home, threads, lounges, dms, profile
    }

    var tab: Tab = .home
    var thread_id: String?
    /// The Lounges and DMs tabs' open conversations, kept while another tab is selected.
    var lounge_id: String?
    var dm_id: String?
    /// `text` or `dictation` while Start conversation is open, decided by the Rust core.
    var compose: String?
    /// The open thread's snooze choices show over it (`/threads/{id}/snooze`), decided by the Rust core.
    var snooze = false
    /// Profile offers to connect GitHub (`/profile/github`), decided by the Rust core.
    var connect_github = false
    var path: String = "/home"
    var revision: UInt64 = 0
}

/// A personal account or organization from any saved profile; selecting it
/// switches to the profile that owns it.
struct AppAccount: Decodable, Equatable, Identifiable {
    let profile_id: String
    let name: String
    let server: String
    let handle: String
    let personal: Bool
    let rejected: Bool
    let selected: Bool

    var id: String { "\(profile_id)/\(name)" }
}

/// A name and an icon the organization's people asked Luft for.
struct AppPlugin: Equatable, Identifiable {
    let id: String
    let name: String
    let symbol: String

    init?(_ data: [String: Any]) {
        guard let id = data["id"] as? String, let name = data["name"] as? String else { return nil }
        self.id = id
        self.name = name
        symbol = Self.symbol(data["icon"] as? String)
    }

    /// The core only passes on icons from its own list.
    static func symbol(_ icon: String?) -> String {
        switch icon {
        case "chart": "chart.bar"
        case "calendar": "calendar"
        case "chat": "bubble.left"
        case "check": "checkmark.circle"
        case "document": "doc.text"
        case "folder": "folder"
        case "globe": "globe"
        case "heart": "heart"
        case "lightbulb": "lightbulb"
        case "money": "dollarsign.circle"
        case "people": "person.2"
        case "star": "star"
        case "support": "lifepreserver"
        case "tag": "tag"
        case "wrench": "wrench"
        default: "puzzlepiece.extension"
        }
    }
}

struct AppSessionView: Decodable, Equatable {
    var profiles: [AppProfile] = []
    var accounts: [AppAccount] = []
    var active_profile_id: String?
    var generation: UInt64 = 0
    var navigation = AppNavigation()

    var active: AppProfile? { profiles.first { $0.id == active_profile_id } }
}

struct AppClientError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class HTTPRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession, task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class NativeHost: NSObject, @unchecked Sendable {
    private var response: UnsafeMutablePointer<CChar>?
    private let httpOnly: Bool

    init(httpOnly: Bool = false) {
        self.httpOnly = httpOnly
        super.init()
    }

    private let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.tuist.code.profiles",
        kSecAttrAccount as String: "profiles-v1",
        kSecAttrSynchronizable as String: false,
    ]
    // URLSession is thread safe. Share its connection pool across read hosts,
    // while keeping each callback's response buffer and presence socket separate.
    private static let session = URLSession(configuration: .ephemeral, delegate: HTTPRedirects(), delegateQueue: nil)
    private lazy var socket = PresenceSocket(session: Self.session)

    deinit { free(response) }

    func perform(_ input: String) -> UnsafeMutablePointer<CChar>? {
        let result: [String: Any]
        do {
            let action = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] ?? [:]
            guard !httpOnly || action["type"] as? String == "http" else {
                throw AppClientError(message: "Workspace host only supports HTTP")
            }
            switch action["type"] as? String {
            case "read":
                var query = keychain
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var value: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &value)
                if status == errSecItemNotFound {
                    result = ["value": NSNull()]
                } else if status == errSecSuccess, let data = value as? Data,
                          let text = String(data: data, encoding: .utf8)
                {
                    result = ["value": text]
                } else {
                    throw AppClientError(message: String(localized: "Your saved profiles could not be read."))
                }
            case "write":
                guard let text = action["value"] as? String else { throw AppClientError(message: "Invalid vault") }
                let value = [kSecValueData as String: Data(text.utf8)]
                var status = SecItemUpdate(keychain as CFDictionary, value as CFDictionary)
                if status == errSecItemNotFound {
                    var item = keychain.merging(value) { _, new in new }
                    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                    status = SecItemAdd(item as CFDictionary, nil)
                }
                guard status == errSecSuccess else {
                    throw AppClientError(
                        message: String(localized: "Your saved profiles could not be updated. Please try again.")
                    )
                }
                result = ["ok": true]
            case "log":
                // The core's own messages: boot steps and migrations, never tokens.
                let message = action["message"] as? String ?? ""
                coreLog.info("\(message, privacy: .public)")
                result = ["ok": true]
            case "store_directory":
                result = ["path": try storeDirectory().path]
            case "socket_open", "socket_send", "socket_read", "socket_close":
                result = try socket.perform(action)
            case "http":
                do {
                    result = try http(action)
                } catch let error as URLError where Self.offline.contains(error.code) {
                    // Only connectivity counts as offline; the core then answers
                    // from its store. TLS and other failures stay errors.
                    result = ["error": "offline"]
                }
            default:
                throw AppClientError(message: "Invalid host operation")
            }
        } catch {
            result = ["error": error.localizedDescription]
        }
        let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{\"error\":\"Native operation failed\"}".utf8)
        free(response)
        response = strdup(String(decoding: data, as: UTF8.self))
        return response
    }

    /// Where the core keeps its SQLite stores, one per profile: Application
    /// Support, out of backups because the server holds the authoritative copy.
    /// Files get the default protection class, so background wakes after the
    /// first unlock can open them.
    private func storeDirectory() throws -> URL {
        var directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("dev.tuist.guild/store", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        return directory
    }

    private static let offline: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
        .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    private func http(_ action: [String: Any]) throws -> [String: Any] {
        guard let text = action["url"] as? String, let url = URL(string: text),
              url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? ""))
        else { throw AppClientError(message: String(localized: "A secure server URL is required.")) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = action["method"] as? String ?? "GET"
        request.allHTTPHeaderFields = action["headers"] as? [String: String]
        request.setValue("Luft/0.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = (action["body"] as? String).map { Data($0.utf8) }
        let completed = DispatchSemaphore(value: 0)
        let box = HTTPResult()
        let task = Self.session.dataTask(with: request) { data, response, error in
            box.result = if let error {
                .failure(error)
            } else if (data?.count ?? 0) > 8 * 1024 * 1024 {
                .failure(URLError(.dataLengthExceedsMaximum))
            } else if let response = response as? HTTPURLResponse {
                .success(["status": response.statusCode, "body": String(decoding: data ?? Data(), as: UTF8.self)])
            } else {
                .failure(AppClientError(message: String(localized: "The server returned an invalid response.")))
            }
            completed.signal()
        }
        task.resume()
        guard completed.wait(timeout: .now() + 35) == .success else {
            task.cancel()
            throw URLError(.timedOut)
        }
        return try box.result!.get()
    }

    private final class HTTPResult: @unchecked Sendable {
        var result: Result<[String: Any], Error>?
    }
}

/// The core's presence WebSocket (`socket_*` host actions): one connection at a
/// time, whose text frames are buffered until the core reads them. The core
/// owns Phoenix's protocol; this only moves frames.
private final class PresenceSocket: @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var frames: [String] = []
    private var closed = true

    init(session: URLSession) { self.session = session }

    func perform(_ action: [String: Any]) throws -> [String: Any] {
        switch action["type"] as? String {
        case "socket_open":
            guard let text = action["url"] as? String, let url = URL(string: text),
                  url.scheme == "wss" || (url.scheme == "ws" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")),
                  let protocols = action["protocols"] as? [String]
            else { throw AppClientError(message: String(localized: "A secure server URL is required.")) }
            close()
            // The protocols carry the bearer credential; they are never logged.
            let task = session.webSocketTask(with: url, protocols: protocols)
            task.maximumMessageSize = 1024 * 1024
            lock.withLock {
                self.task = task
                frames = []
                closed = false
            }
            task.resume()
            receive(task)
            return ["ok": true]
        case "socket_send":
            guard let text = action["text"] as? String,
                  let task = lock.withLock({ closed ? nil : self.task }) else { throw AppClientError(message: "Closed") }
            task.send(.string(text)) { [weak self] error in
                if error != nil { self?.finish(task) }
            }
            return ["ok": true]
        case "socket_read":
            return lock.withLock {
                defer { frames = [] }
                return ["frames": frames, "closed": closed]
            }
        default:
            close()
            return ["ok": true]
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(.string(text)):
                lock.withLock {
                    // Bound what piles up while nobody reads, such as a suspended app.
                    if self.task === task, self.frames.count < 1000 { self.frames.append(text) }
                }
                receive(task)
            case .success:
                receive(task)
            case .failure:
                finish(task)
            }
        }
    }

    private func finish(_ task: URLSessionWebSocketTask) {
        lock.withLock { if self.task === task { closed = true } }
    }

    private func close() {
        let task = lock.withLock {
            defer { self.task = nil; closed = true; frames = [] }
            return self.task
        }
        task?.cancel(with: .normalClosure, reason: nil)
    }
}

@MainActor
private final class ResumeFlag {
    var value = false
}

@MainActor @Observable
final class AppClient: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// The app's one client. The app delegate boots it too, because iOS can
    /// launch the app in the background without a scene, such as to hand it a
    /// Live Activity the server started.
    static let shared = AppClient()

    private(set) var view = AppSessionView()
    /// Whether `boot` has loaded the saved profiles. Until then an empty `view`
    /// doesn't mean signed out.
    private(set) var booted = false
    var error: String?
    private(set) var signingIn = false
    /// In-memory presentation of the core's validated briefing, shared across destinations.
    private(set) var home: [String: Any]?
    private(set) var homeGeneration: UInt64?
    private(set) var homeFailed = false
    private(set) var homeOnline = false
    var homeRefresh = 0
    /// The selected organization's plugins, shown in the sidebar.
    private(set) var plugins: [AppPlugin] = []
    @ObservationIgnored private var consumedHomeRefresh = 0
    @ObservationIgnored private let homeMonitor = NWPathMonitor()
    @ObservationIgnored private let host = NativeHost()
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.tuist.code.core", qos: .userInitiated)
    @ObservationIgnored private let reads = DispatchQueue(label: "dev.tuist.code.reads", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored private var browser: ASWebAuthenticationSession?
    @ObservationIgnored private var mcpBrowser: ASWebAuthenticationSession?
    @ObservationIgnored private var browserAttempt: UUID?
    @ObservationIgnored private var started = false

    /// Launch arguments are consumed once, after the core boots.
    func start() async {
        guard !ProcessInfo.processInfo.arguments.contains("-LuftHomePreview") else { return }
        #if os(macOS) || targetEnvironment(simulator)
            if SettingsNavigationPreview.requested {
                guard !booted else { return }
                view = SettingsNavigationPreview.session
                booted = true
                await PushNotifications.shared.attach(self)
                await navigateFromLaunchArguments()
                return
            }
        #endif
        #if targetEnvironment(simulator)
            guard !WorkspacePreview.requested else { return }
        #endif
        guard !started else { return }
        started = true
        // Loads profiles and migrates local stores before any screen reads them.
        await perform("boot")
        booted = true
        homeMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                self?.homeOnline = path.status == .satisfied
                if path.status != .satisfied {
                    // Keep the last briefing, marked stale, while offline.
                    self?.home?["stale"] = true
                    self?.homeFailed = true
                }
            }
        }
        homeMonitor.start(queue: DispatchQueue(label: "luft.home.connectivity"))
        // A notification tap that launched the app opens once the core is up.
        await PushNotifications.shared.attach(self)
        ThreadLiveActivity.shared.attach(self)
        await navigateFromLaunchArguments()
    }

    private func navigateFromLaunchArguments() async {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--navigate"), index + 1 < arguments.count {
            await perform("navigate", ["url": arguments[index + 1]])
        }
    }

    func openURL(_ url: URL) async {
        // ASWebAuthenticationSession owns OAuth completion and state validation.
        // All other URLs go to the core, including validation of server origins.
        guard !(url.scheme?.lowercased() == "luft" && ["oauth-callback", "mcp-callback"].contains(url.host?.lowercased())) else {
            return
        }
        await perform("navigate", ["url": url.absoluteString])
    }

    func call(_ operation: String, _ args: [String: Any] = [:], profileID: String? = nil) async throws -> [String: Any] {
        guard !ProcessInfo.processInfo.arguments.contains("-LuftHomePreview") else {
            throw AppClientError(message: "Home preview has no production session")
        }
        var operation = operation
        var args = args
        if let profileID { args["profile_id"] = profileID }
        #if os(macOS) || targetEnvironment(simulator)
            if SettingsNavigationPreview.requested {
                return try SettingsNavigationPreview.call(operation, args, view: &view)
            }
        #endif
        #if targetEnvironment(simulator)
            if ModuleBuilderPreview.requested {
                // Exercise the normal thread UI without ever consulting a saved identity.
                args = ["action": "thread_call", "operation": operation, "args": args]
                operation = "builder_preview"
            } else if WorkspacePreview.requested {
                throw AppClientError(message: "Production identity is unavailable in workspace preview")
            }
        #endif
        // These GETs, and everything a plugin does, release the Rust client lock during
        // HTTP. Each gets its own host: NativeHost's callback buffer must not be shared
        // between calls.
        let parallel = [
            "read", "cached", "prefetch", "threads", "thread", "home", "prefetch_threads",
            "plugin", "plugin_page", "plugin_query", "plugin_act", "plugin_form",
        ].contains(operation)
        if parallel, args["if_generation"] == nil { args["if_generation"] = view.generation }
        let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "args": args])
        let host = parallel ? NativeHost() : host
        let queue = parallel ? reads : queue
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let text = String(decoding: request, as: UTF8.self)
                let pointer = text.withCString { request in
                    tuist_app_call(request, { action, context in
                        guard let action, let context else { return nil }
                        return Unmanaged<NativeHost>.fromOpaque(context).takeUnretainedValue().perform(String(cString: action))
                    }, Unmanaged.passUnretained(host).toOpaque())
                }
                guard let pointer else {
                    continuation.resume(throwing: AppClientError(message: "The Rust client could not respond."))
                    return
                }
                let data = Data(String(cString: pointer).utf8)
                tuist_app_free(pointer)
                continuation.resume(returning: data)
            }
        }
        let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let value = response["view"], !(value is NSNull) {
            let next = try JSONDecoder().decode(AppSessionView.self, from: JSONSerialization.data(withJSONObject: value))
            // Most calls, such as the presence heartbeat, leave the view as it was. Assigning it
            // anyway would redraw every screen that reads it, which makes scrolling stutter.
            if next != view, next.generation > view.generation ||
                (next.generation == view.generation && next.navigation.revision >= view.navigation.revision)
            {
                if next.generation != view.generation {
                    home = nil
                    homeGeneration = nil
                    homeFailed = false
                    plugins = []
                }
                view = next
            }
        }
        if let error = response["error"] as? String { throw AppClientError(message: error) }
        return response["data"] as? [String: Any] ?? [:]
    }

    func perform(_ operation: String, _ args: [String: Any] = [:]) async {
        do { _ = try await call(operation, args) }
        catch { self.error = error.localizedDescription }
    }

    /// Forward the inbox lifecycle; Rust owns selection, sequencing and stop policy.
    func prefetchThreads() async {
        let generation = view.generation
        let revision = view.navigation.revision
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return }
            _ = try? await call("prefetch_threads", ["if_generation": generation, "if_revision": revision])
        } onCancel: {
            Task { @MainActor in
                _ = try? await self.call("cancel_prefetch", ["if_generation": generation, "if_revision": revision])
            }
        }
    }

    /// The workspace follows Home even while another destination is visible.
    /// The core owns validation, expiry and the server's refresh cadence.
    func followHome() async {
        let expected = view.generation
        var manual = homeRefresh != consumedHomeRefresh
        consumedHomeRefresh = homeRefresh
        // The last briefing renders at once; the network answer replaces it.
        if homeGeneration != expected, let cached = try? await call("cached", ["operation": "home", "args": [String: Any](), "if_generation": expected]),
           !cached.isEmpty, expected == view.generation, homeGeneration != expected {
            homeGeneration = expected
            home = cached
            homeFailed = !homeOnline
        }
        guard homeOnline else { return }
        while !Task.isCancelled {
            do {
                let answer = try await call(manual ? "refresh_home" : "home", ["if_generation": expected])
                guard !Task.isCancelled, expected == view.generation, homeOnline else { return }
                manual = false
                homeGeneration = expected
                home = answer
                homeFailed = false
                try await Task.sleep(for: .seconds(answer["refresh_after_seconds"] as? Double ?? 60))
            } catch {
                guard !Task.isCancelled, expected == view.generation else { return }
                // The core already answers with the last briefing when it has one, so an error
                // here means there is nothing to show yet.
                homeFailed = true
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Keeps the sidebar's plugins current while it shows. The core answers with the
    /// last list while offline, so a failure keeps what is on screen.
    func followPlugins() async {
        let expected = view.generation
        var operation = "cached"
        while !Task.isCancelled {
            let answer = try? await call(operation, [
                "operation": "plugins", "args": [String: Any](), "if_generation": expected,
            ])
            guard !Task.isCancelled, expected == view.generation else { return }
            if let rows = answer?["plugins"] as? [[String: Any]] {
                let next = rows.compactMap(AppPlugin.init)
                if next != plugins { plugins = next }
            }
            if operation == "read" {
                try? await Task.sleep(for: .seconds(answer?["refresh_after_seconds"] as? Double ?? 15))
            }
            operation = "read"
        }
    }

    /// Signs in in the browser. With `profileID`, connects `provider` to that saved
    /// profile's account instead: for GitHub, the core asks Tuist to connect the
    /// GitHub account without signing in, so the profile's session stays as it was.
    func signIn(server: String, provider: String, profileID: String? = nil) async {
        guard !signingIn else { return }
        signingIn = true
        let attempt = UUID()
        browserAttempt = attempt
        do {
            let data = try await call("begin_sign_in", ["server": server, "provider": provider], profileID: profileID)
            guard browserAttempt == attempt, let text = data["url"] as? String, let url = URL(string: text) else {
                throw AppClientError(message: String(localized: "Sign-in could not be started."))
            }
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "luft") { [weak self] url, error in
                Task { @MainActor in
                    guard let self, self.browserAttempt == attempt else { return }
                    self.browserAttempt = nil
                    self.browser = nil
                    self.signingIn = false
                    if let url {
                        await self.perform("finish_sign_in", ["url": url.absoluteString])
                    } else {
                        await self.perform("cancel_sign_in")
                        if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                            self.error = error.localizedDescription
                        }
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            browser = session
            guard session.start() else { throw AppClientError(message: String(localized: "Sign-in could not be started.")) }
        } catch {
            browserAttempt = nil
            browser = nil
            signingIn = false
            self.error = error.localizedDescription
            await perform("cancel_sign_in")
        }
    }

    /// Signs in to an MCP server in the browser. The core remembers which list
    /// the sign-in belongs to; the browser's `luft://mcp-callback` completes it.
    /// Cancelling in the browser is not an error.
    func authorizeMCPServer(_ id: String, accountHandle: String?, profileID: String? = nil) async throws {
        var arguments: [String: Any] = ["id": id]
        if let accountHandle { arguments["account_handle"] = accountHandle }
        let data = try await call("authorize_mcp_server", arguments, profileID: profileID)
        #if os(macOS) || targetEnvironment(simulator)
            if SettingsNavigationPreview.requested { return }
        #endif
        guard let text = data["url"] as? String, let url = URL(string: text) else {
            throw AppClientError(message: String(localized: "Sign-in could not be started."))
        }
        let callback: URL? = try await withCheckedThrowingContinuation { continuation in
            // The handler may also run when start() fails, so only the first
            // outcome resumes.
            let resumed = ResumeFlag()
            let finish: @MainActor (Result<URL?, Error>) -> Void = { result in
                guard !resumed.value else { return }
                resumed.value = true
                continuation.resume(with: result)
            }
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "luft") { url, error in
                Task { @MainActor in
                    if let url {
                        finish(.success(url))
                    } else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        finish(.failure(error))
                    } else {
                        finish(.success(nil))
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            mcpBrowser = session
            if !session.start() {
                finish(.failure(AppClientError(message: String(localized: "Sign-in could not be started."))))
            }
        }
        mcpBrowser = nil
        guard let callback else { return }
        _ = try await call("complete_mcp_server", ["url": callback.absoluteString], profileID: profileID)
    }

    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(iOS)
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        #else
            NSApplication.shared.keyWindow ?? ASPresentationAnchor()
        #endif
    }

    func cancelSignIn() async {
        guard signingIn else { return }
        browserAttempt = nil
        browser?.cancel()
        browser = nil
        await perform("cancel_sign_in")
        signingIn = false
    }
}
