import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Noora
import Path
import TuistEnvironment
import TuistHTTP
import TuistServer

/// `tuist simulator`: cloud simulators on the account's Macs and Android emulators on its Linux sandboxes, driven by
/// their ID through the simulator API, which shares its contract with the MCP simulator tools
/// (`server/lib/tuist/sandboxes/simulators.ex`).
extension SandboxCommandService {
    func listSimulators(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let simulators = try await simulatorsService.listSimulators(accountHandle: accountHandle, serverURL: serverURL)
        try output(simulators, options: options) { simulators in
            guard !simulators.isEmpty else { return "No simulators. Create one with `tuist simulator create`." }
            return simulators.map(Self.simulatorLine).joined(separator: "\n")
        }
    }

    /// Boots a simulator of `platform` (`ios` or `android`), on `runtime` (such as `iOS 27.2`) when given, and, with
    /// `previewID`, installs and launches that Preview on it.
    func createSimulator(
        options: SandboxOptions.Values,
        platform: String,
        device: String?,
        runtime: String? = nil,
        previewID: String? = nil,
        open: Bool = false
    ) async throws {
        let (accountHandle, serverURL, previewID) = try await resolve(options, preview: previewID)
        let booting = platform == "android" ? "an Android emulator" : device ?? "a simulator"
        let simulator = try await step("Booting \(booting)...", done: "Simulator booted", options: options) {
            let created = try await simulatorsService.createSimulator(
                accountHandle: accountHandle,
                serverURL: serverURL,
                platform: platform,
                device: device,
                runtime: runtime,
                waitSeconds: Self.createWaitSeconds
            )
            return try await awaitSimulator(created, accountHandle: accountHandle, serverURL: serverURL)
        }
        guard let previewID else {
            try output(simulator, options: options) { "\(Self.simulatorLine($0))\n\(Self.exportHint($0))" }
            if open, !options.json { try await openSimulator(options: options, simulatorID: simulator.id) }
            return
        }
        let installed = try await step("Installing the Preview...", done: "App launched", options: options) {
            try await simulatorsService.installSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulator.id,
                previewID: previewID,
                uploadID: nil,
                launch: true
            )
        }
        try output(SimulatorWithApp(simulator: simulator, appID: installed.app_id), options: options) {
            "\(Self.simulatorLine($0.simulator))\nLaunched \($0.appID).\n\(Self.exportHint($0.simulator))"
        }
        if open, !options.json { try await openSimulator(options: options, simulatorID: simulator.id) }
    }

    /// Installs a Preview, or a local .app (or a zip holding one) or Android APK, on the simulator.
    func installSimulatorApp(
        options: SandboxOptions.Values,
        simulatorID: String,
        previewID: String?,
        localPath: String?,
        launch: Bool
    ) async throws {
        let (accountHandle, serverURL, previewID) = try await resolve(options, preview: previewID)
        let installed = try await step(
            launch ? "Installing and launching the app..." : "Installing the app...",
            done: launch ? "App launched" : "App installed",
            options: options
        ) {
            var uploadID: String?
            if let localPath {
                let path = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
                uploadID = try await uploadApp(path, accountHandle: accountHandle, serverURL: serverURL, simulatorID: simulatorID)
            }
            return try await simulatorsService.installSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                previewID: previewID,
                uploadID: uploadID,
                launch: launch
            )
        }
        try output(installed, options: options) { "\($0.launched ? "Launched" : "Installed") \($0.app_id)." }
    }

    /// A zip or APK goes up as it is; an .app is packed into a gzipped tar first, as `tuist sandbox cp` packs directories.
    private func uploadApp(
        _ path: AbsolutePath,
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.pathString, isDirectory: &isDirectory) else {
            throw SandboxCommandError.stepFailed("Installing the app", "\(path.pathString) does not exist.")
        }
        if !isDirectory.boolValue, ["zip", "apk"].contains(path.extension) {
            return try await simulatorsService.uploadSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                file: path.url
            )
        }
        guard isDirectory.boolValue, path.extension == "app" else {
            throw SandboxCommandError.stepFailed(
                "Installing the app",
                "Pass a simulator .app, a .zip holding one, or an Android .apk. An .ipa is a device build and does not run on a simulator."
            )
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-simulator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let archive = scratch.appendingPathComponent("app.tar.gz")
        try await commandRunner.run(
            arguments: ["tar", "-czf", archive.path, "-C", path.parentDirectory.pathString, path.basename],
            environment: ProcessInfo.processInfo.environment.merging(["COPYFILE_DISABLE": "1"]) { $1 }
        ).awaitCompletion()
        return try await simulatorsService.uploadSimulatorApp(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            file: archive
        )
    }

    func deleteSimulator(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.deleteSimulator(accountHandle: accountHandle, serverURL: serverURL, simulatorID: simulatorID)
        try output(SimulatorDeleted(id: simulatorID, deleted: true), options: options) { _ in
            "Deleted simulator \(simulatorID)."
        }
    }

    func sendSimulatorInput(
        options: SandboxOptions.Values,
        simulatorID: String,
        input: ServerSimulatorInput,
        done: String
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sent = try await simulatorsService.sendSimulatorInput(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            input: input
        )
        // The screen an input left is for a program to read, so it prints as JSON either way, like describe-ui.
        if sent.screen != nil { return try Noora.current.json(sent) }
        try output(SimulatorInputSent(id: simulatorID, input: input.input.rawValue), options: options) { _ in done }
    }

    /// Prints the accessibility tree as JSON either way: its frames are what `tap` and `swipe` take. With `short`,
    /// only what to act on (`screen`).
    func describeSimulatorUI(options: SandboxOptions.Values, simulatorID: String, short: Bool) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let ui = try await simulatorsService.getSimulatorUI(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            short: short
        )
        try Noora.current.json(ui)
    }

    func simulatorScreenshot(options: SandboxOptions.Values, simulatorID: String, localPath: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let local = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
        let screenshot = try await simulatorsService.getSimulatorScreenshot(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try Data(screenshot.data.data).write(to: URL(fileURLWithPath: local.pathString))
        let saved = SimulatorScreenshotSaved(
            path: local.pathString,
            width: screenshot.width,
            height: screenshot.height,
            mimeType: screenshot.mime_type
        )
        try output(saved, options: options) { "Saved the screenshot (\($0.width)×\($0.height), \($0.mimeType)) to \($0.path)." }
    }

    /// Shows the simulator in a window until it closes, or with `--json` prints the view for another program.
    func openSimulator(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let (service, now, sleep, onWait) = (simulatorsService, now, sleep, onWait)
        let open = { @Sendable in
            try await Self.waitingForRestore(now: now, sleep: sleep, onWait: onWait) {
                try await service.openSimulatorView(accountHandle: accountHandle, serverURL: serverURL, simulatorID: simulatorID)
            }
        }
        if options.json {
            return try output(try await open(), options: options) { $0.websocket_url }
        }
        #if os(macOS)
            // The device type picks Xcode's frame for the window, and the platform its controls; a failed lookup
            // only costs those and the subtitle, and the view's own frame still draws the device.
            let simulators = try? await simulatorsService.listSimulators(accountHandle: accountHandle, serverURL: serverURL)
            let simulator = simulators?.first(where: { $0.id == simulatorID })
            Noora.current.passthrough("Showing simulator \(simulatorID). Closing the window leaves it running.\n")
            try await SimulatorWindow.show(
                title: simulator?.device_type ?? "Simulator \(simulatorID.prefix(8))",
                subtitle: simulator?.runtime ?? "",
                deviceType: simulator?.device_type,
                platform: simulator?.platform
            ) {
                let view = try await open()
                guard let url = URL(string: view.websocket_url) else { throw URLError(.badURL) }
                return .init(
                    url: url,
                    accessToken: view.access_token,
                    streamToken: view.stream_token,
                    frame: view.frame.map(SimulatorFrame.init)
                )
            }
        #else
            throw SandboxCommandError.simulatorWindowUnsupported
        #endif
    }

    /// How long a paused simulator's restore is followed: the server gives one up after 15 minutes.
    static let restoreDeadline: TimeInterval = 15 * 60

    /// Repeats `open` while the server answers that it is still restoring the paused simulator, until it is ready or
    /// its restore failed. Each request already waits about 45 seconds on the server. Once a restore is under way, a
    /// request a deploy cuts off is repeated too, up to five times in a row.
    private static func waitingForRestore<Output>(
        now: @Sendable () -> Date,
        sleep: @Sendable (TimeInterval) async throws -> Void,
        onWait: @Sendable (String) -> Void,
        _ open: () async throws -> Output
    ) async throws -> Output {
        let deadline = now().addingTimeInterval(restoreDeadline)
        var restoring = false
        var dropped = 0
        while true {
            let attempted = now()
            do {
                return try await open()
            } catch {
                let failure = error as? SandboxesServiceError
                if failure?.code == "simulator_resuming" {
                    if !restoring { onWait("The simulator was paused. Restoring it, which can take a few minutes...") }
                    restoring = true
                    dropped = 0
                } else {
                    dropped += 1
                    // A 503 is the restore's own answer: no Mac had room for the simulator.
                    if case .unavailable = failure { throw error }
                    guard restoring, dropped <= 5, SandboxRemote.isTransient(error) else { throw error }
                }
                guard now() < deadline else { throw error }
                let delay = 5 - now().timeIntervalSince(attempted)
                if delay > 0 { try await sleep(delay) }
            }
        }
    }

    func launchSimulatorApp(options: SandboxOptions.Values, simulatorID: String, appID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.launchSimulatorApp(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            appID: appID
        )
        try output(SimulatorAppLaunched(id: simulatorID, appID: appID), options: options) { "Launched \($0.appID)." }
    }

    func openSimulatorURL(options: SandboxOptions.Values, simulatorID: String, url: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.openSimulatorURL(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            url: url
        )
        try output(SimulatorURLOpened(id: simulatorID, url: url), options: options) { "Opened \($0.url)." }
    }

    /// Prints the app's log lines as they are, or the whole response with `--json`.
    func simulatorLogs(options: SandboxOptions.Values, simulatorID: String, appID: String, sinceSeconds: Int?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let logs = try await simulatorsService.getSimulatorLogs(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            appID: appID,
            sinceSeconds: sinceSeconds
        )
        try output(logs, options: options) { logs in
            let note = logs.truncated ? "(Older lines were cut; pass a shorter --since.)\n" : ""
            return logs.logs.isEmpty ? "\(appID) logged nothing in the last \(logs.since_seconds) seconds." : note + logs.logs
        }
    }

    func simulatorCrashes(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let crashes = try await simulatorsService.listSimulatorCrashes(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try output(crashes, options: options) { crashes in
            guard !crashes.crashes.isEmpty else {
                return "No crash reports. A report appears about 15 seconds after the crash."
            }
            return crashes.crashes.map { crash in
                [crash.name, crash.bundle_id ?? crash.app_name, crash.timestamp].compactMap { $0 }.joined(separator: "  ")
            }.joined(separator: "\n")
        }
    }

    /// Prints the .ips report itself, which is JSON, or the whole response with `--json`.
    func simulatorCrash(options: SandboxOptions.Values, simulatorID: String, name: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let crash = try await simulatorsService.getSimulatorCrash(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            name: name
        )
        try output(crash, options: options) { $0.report }
    }

    func startSimulatorRecording(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let recording = try await simulatorsService.startSimulatorRecording(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try output(recording, options: options) {
            "Recording. Stop it with `tuist simulator record stop --out <file>.mp4`; it stops by itself after \($0.max_seconds) seconds."
        }
    }

    /// Starts a recording, waits for Ctrl+C (or SIGTERM) or `duration` seconds, at most the server's limit, then
    /// stops it and saves it to `localPath`. The signal ends the wait instead of the process, so the file is saved.
    func recordSimulator(options: SandboxOptions.Values, simulatorID: String, localPath: String, duration: Int?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let recording = try await simulatorsService.startSimulatorRecording(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        let seconds = min(duration ?? recording.max_seconds, recording.max_seconds)
        if !options.json {
            let until = duration == nil ? "Press Ctrl+C to stop (at most \(seconds) seconds)." : "Stopping in \(seconds) seconds."
            Self.note("Recording. \(until)")
        }
        let (interrupted, continuation) = AsyncStream<Void>.makeStream()
        #if os(Windows)
            let interrupt = Interrupt.push { continuation.yield() }
            defer { interrupt.cancel() }
        #else
            let sources = [SIGINT, SIGTERM].map { signalNumber in
                signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
                source.setEventHandler { continuation.yield() }
                source.setCancelHandler { signal(signalNumber, SIG_DFL) }
                source.resume()
                return source
            }
            defer { sources.forEach { $0.cancel() } }
        #endif
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) }
            group.addTask { _ = await interrupted.first { _ in true } }
            await group.next()
            group.cancelAll()
        }
        continuation.finish()
        try await stopSimulatorRecording(options: options, simulatorID: simulatorID, localPath: localPath)
    }

    /// Stops the recording and downloads the MP4 to `localPath`, or only prints its URL without one.
    func stopSimulatorRecording(options: SandboxOptions.Values, simulatorID: String, localPath: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let local: AbsolutePath?
        if let localPath { local = try await Environment.current.pathRelativeToWorkingDirectory(localPath) } else { local = nil }
        let recorded = try await step("Stopping the recording...", done: "Recording saved", options: options) {
            let recorded = try await simulatorsService.stopSimulatorRecording(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID
            )
            if let local { try await save(recorded.url, to: local, step: "Saving the recording") }
            return recorded
        }
        let saved = SimulatorRecordingSaved(path: local?.pathString, url: recorded.url, sizeBytes: recorded.size_bytes)
        try output(saved, options: options) { saved in
            if let path = saved.path { return "Saved the recording (\(saved.sizeBytes) bytes) to \(path)." }
            return "Download the recording within an hour: \(saved.url)"
        }
    }

    /// Downloads `url` to `local`, replacing what is there.
    private func save(_ url: String, to local: AbsolutePath, step: String) async throws {
        guard let url = URL(string: url) else { throw SandboxCommandError.stepFailed(step, "The server answered no URL.") }
        // `FileClient` is Apple-only; this transfer also runs in the Linux CLI.
        let (file, response) = try await RetryingURLTransfer(urlSession: .tuistLargeTransfer).download(URLRequest(url: url))
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(statusCode) else {
            try? FileManager.default.removeItem(at: file)
            throw SandboxCommandError.stepFailed(step, "The download failed with status \(statusCode).")
        }
        try? FileManager.default.removeItem(atPath: local.pathString)
        try FileManager.default.moveItem(at: file, to: URL(fileURLWithPath: local.pathString))
    }

    func simulatorNetworkRequests(options: SandboxOptions.Values, simulatorID: String, cursor: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let read = try await simulatorsService.listSimulatorNetworkRequests(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            cursor: cursor
        )
        try output(read, options: options) { read in
            let resume = "Recording is paused; resume it with `tuist simulator network configure --paused false`.\n"
            let state = read.paused ? resume : ""
            guard !read.requests.isEmpty else {
                return state + (cursor == nil ? "No requests yet. Apps record theirs from launch." : "No new requests.")
            }
            let lines = read.requests.map { request in
                let status = request.status.map(String.init) ?? (request.state == .pending ? "..." : "ERR")
                let duration = request.duration_ms.map { "\($0) ms" } ?? ""
                return [request.id, status, request.method, request.url, duration].filter { !$0.isEmpty }.joined(separator: "  ")
            }
            let more = read.more ? "\nMore requests are past these; pass --cursor \(read.cursor)." : ""
            return state + lines.joined(separator: "\n") + more + "\nNext: --cursor \(read.cursor)"
        }
    }

    /// Prints the request with its headers and bodies, as the server answers it.
    func simulatorNetworkRequest(options: SandboxOptions.Values, simulatorID: String, requestID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let request = try await simulatorsService.getSimulatorNetworkRequest(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            requestID: requestID
        )
        try output(request, options: options) { request in
            var lines = ["\(request.method) \(request.url)"]
            lines.append(request.status.map { "Status \($0)" } ?? request.error.map { "Failed: \($0)" } ?? "Pending")
            if let duration = request.duration_ms { lines.append("Took \(duration) ms") }
            guard request.headers_and_bodies else {
                lines.append("Recorded without headers and bodies.")
                lines.append("Turn them on for new requests with `tuist simulator network configure --headers-and-bodies true`.")
                return lines.joined(separator: "\n")
            }
            // The generated client gives each side its own types, so each passes its parts.
            func side(_ title: String, headers: [String], base64: String?, size: Int, mime: String?, truncated: Bool) {
                lines.append("\n\(title) headers:")
                lines += headers.map { "  \($0)" }
                guard let base64, let data = Data(base64Encoded: base64) else { return }
                let text = String(bytes: data, encoding: .utf8) ?? "(\(size) bytes of \(mime ?? "binary data"))"
                lines.append("\(title) body\(truncated ? ", cut" : ""):\n\(text)")
            }
            let requestBody = request.request_body
            side(
                "Request",
                headers: (request.request_headers ?? []).map { "\($0.name): \($0.value)" },
                base64: requestBody?.base64,
                size: requestBody?.size ?? 0,
                mime: requestBody?.mime_type,
                truncated: requestBody?.truncated ?? false
            )
            let responseBody = request.response_body
            side(
                "Response",
                headers: (request.response_headers ?? []).map { "\($0.name): \($0.value)" },
                base64: responseBody?.base64,
                size: responseBody?.size ?? 0,
                mime: responseBody?.mime_type,
                truncated: responseBody?.truncated ?? false
            )
            return lines.joined(separator: "\n")
        }
    }

    func configureSimulatorNetwork(
        options: SandboxOptions.Values,
        simulatorID: String,
        paused: Bool?,
        headersAndBodies: Bool?
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let settings = try await simulatorsService.updateSimulatorNetwork(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            paused: paused,
            headersAndBodies: headersAndBodies
        )
        try output(settings, options: options) { settings in
            let recording = settings.paused ? "Recording is paused." : "Recording."
            let detail = settings.headers_and_bodies ? "New requests keep their headers and bodies." :
                "New requests keep only their method, URL, status, timing and size."
            return "\(recording) \(detail)"
        }
    }

    func clearSimulatorNetwork(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.clearSimulatorNetwork(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        if !options.json { Self.note("Cleared the recorded requests. Recording goes on.") }
    }

    /// Exports the requests as an HTTP Archive and downloads it to `localPath`, or only prints its URL without one.
    func exportSimulatorNetworkHar(options: SandboxOptions.Values, simulatorID: String, localPath: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let local: AbsolutePath?
        if let localPath { local = try await Environment.current.pathRelativeToWorkingDirectory(localPath) } else { local = nil }
        let har = try await step("Exporting the requests...", done: "Requests exported", options: options) {
            let har = try await simulatorsService.exportSimulatorNetworkHar(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID
            )
            if let local { try await save(har.url, to: local, step: "Saving the HAR") }
            return har
        }
        let saved = SimulatorRecordingSaved(path: local?.pathString, url: har.url, sizeBytes: har.size_bytes)
        try output(saved, options: options) { saved in
            if let path = saved.path { return "Saved the HAR (\(saved.sizeBytes) bytes) to \(path)." }
            return "Download the HAR within an hour: \(saved.url)"
        }
    }

    func setSimulatorLocation(
        options: SandboxOptions.Values,
        simulatorID: String,
        location: ServerSimulatorLocationChange,
        done: String
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let set = try await simulatorsService.setSimulatorLocation(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            location: location
        )
        try output(set, options: options) { _ in done }
    }

    func pushSimulatorNotification(
        options: SandboxOptions.Values,
        simulatorID: String,
        appID: String,
        payload: ServerSimulatorPushPayload
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sent = try await simulatorsService.pushSimulatorNotification(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            appID: appID,
            payload: payload
        )
        try output(sent, options: options) { "Delivered the notification to \($0.app_id)." }
    }

    /// Changes the settings `change` names, if any, and prints all of them.
    func simulatorSettings(
        options: SandboxOptions.Values,
        simulatorID: String,
        change: ServerSimulatorSettingsChange?
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let settings = if let change {
            try await simulatorsService.updateSimulatorSettings(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                settings: change
            )
        } else {
            try await simulatorsService.getSimulatorSettings(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID
            )
        }
        try output(settings, options: options) { settings in
            let contrast = settings.increase_contrast.map { $0 ? "on" : "off" }
            return [
                "Appearance: \(settings.appearance ?? "unknown")",
                "Increased contrast: \(contrast ?? "unknown")",
                "Text size: \(settings.content_size ?? "unknown")",
            ].joined(separator: "\n")
        }
    }

    func setSimulatorStatusBar(
        options: SandboxOptions.Values,
        simulatorID: String,
        statusBar: ServerSimulatorStatusBarChange
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let set = try await simulatorsService.setSimulatorStatusBar(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            statusBar: statusBar
        )
        try output(set, options: options) { set in
            set.cleared ? "Cleared the status bar overrides." : "Overrode the status bar."
        }
    }

    /// Prints the clipboard's text as it is, or with `text` replaces it first.
    func simulatorClipboard(options: SandboxOptions.Values, simulatorID: String, text: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        if let text {
            let set = try await simulatorsService.setSimulatorClipboard(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                text: text
            )
            return try output(set, options: options) { "Copied \($0.text.count) characters to the simulator's clipboard." }
        }
        let clipboard = try await simulatorsService.getSimulatorClipboard(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try output(clipboard, options: options) { clipboard in
            clipboard.truncated ? "\(clipboard.text)\n(The clipboard holds more; only its start is shown.)" : clipboard.text
        }
    }

    func setSimulatorPrivacy(
        options: SandboxOptions.Values,
        simulatorID: String,
        privacy: ServerSimulatorPrivacyChange
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let set = try await simulatorsService.setSimulatorPrivacy(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            privacy: privacy
        )
        try output(set, options: options) { set in
            let app = set.app_id.map { " for \($0)" } ?? " for every app"
            let verb = ["grant": "Granted", "revoke": "Revoked", "reset": "Reset"][set.action] ?? set.action
            return "\(verb) \(set.service)\(app)."
        }
    }

    func simulatorApps(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let apps = try await simulatorsService.listSimulatorApps(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try output(apps, options: options) { apps in
            guard !apps.apps.isEmpty else { return "No apps installed. Install one with `tuist simulator install`." }
            return apps.apps.map { app in
                let schemes = app.url_schemes.isEmpty ? "" : "  schemes: \(app.url_schemes.joined(separator: ", "))"
                return [app.app_id, app.name, app.version].compactMap { $0 }.joined(separator: "  ") + schemes
            }.joined(separator: "\n")
        }
    }

    /// `--preview` takes a Preview's ID or, as `tuist run` does, its link
    /// (`https://tuist.dev/<account>/<project>/previews/<id>`), whose server and account then apply;
    /// `--account` still names the account.
    private func resolve(_ options: SandboxOptions.Values, preview: String?) async throws -> (String, URL, String?) {
        guard let preview, let link = URL(string: preview), let scheme = link.scheme, let host = link.host else {
            let (accountHandle, serverURL) = try await resolve(options)
            return (accountHandle, serverURL, preview)
        }
        guard link.pathComponents.count == 5, link.pathComponents[3] == "previews",
              let serverURL = URL(string: "\(scheme)://\(host)\(link.port.map { ":\($0)" } ?? "")")
        else { throw SandboxCommandError.invalidPreviewURL(preview) }
        return (options.account ?? link.pathComponents[1], serverURL, link.lastPathComponent)
    }

    /// How long one create request waits for the simulator, under the 100 seconds Cloudflare gives a response
    /// before it answers 524 in the server's place.
    static let createWaitSeconds = 50
    /// How long a simulator answered `creating` is followed: the server reaps a create stuck for 5 minutes.
    static let createPollDeadline: TimeInterval = 6 * 60

    /// Follows a simulator the server answered `creating` until it is `ready`, by listing the account's simulators,
    /// and fails with the server's error when its create failed.
    private func awaitSimulator(
        _ created: ServerSimulator,
        accountHandle: String,
        serverURL: URL
    ) async throws -> ServerSimulator {
        var simulator = created
        let deadline = now().addingTimeInterval(Self.createPollDeadline)
        while simulator.state == "creating" {
            guard now() < deadline else { throw SimulatorCreateError.timedOut(simulator.id) }
            try await sleep(5)
            let simulators = try await simulatorsService.listSimulators(accountHandle: accountHandle, serverURL: serverURL)
            guard let current = simulators.first(where: { $0.id == simulator.id }) else {
                throw SimulatorCreateError.gone(simulator.id)
            }
            simulator = current
        }
        if simulator.state == "failed" {
            throw SandboxesServiceError.refused(.init(
                message: simulator.error_message ?? "The simulator's create failed.",
                code: simulator.error_code
            ))
        }
        return simulator
    }

    private static func exportHint(_ simulator: ServerSimulator) -> String {
        "Run `export \(SimulatorID.environmentVariable)=\(simulator.id)` to leave the ID out of later commands."
    }

    private static func simulatorLine(_ simulator: ServerSimulator) -> String {
        let runtime = simulator.runtime.map { " (\($0))" } ?? ""
        // A simulator still waiting for a Mac, or whose create failed, has none.
        let host = simulator.sandbox_id.map { "  on sandbox \($0)" } ?? ""
        let error = simulator.error_message.map { ": \($0)" } ?? ""
        return "\(simulator.id)  \(simulator.device_type)\(runtime)  \(simulator.state)\(error)\(host)"
    }
}

enum SimulatorCreateError: LocalizedError, Equatable {
    case timedOut(String)
    case gone(String)

    var errorDescription: String? {
        switch self {
        case let .timedOut(id):
            return "Simulator \(id) is still booting after \(Int(SandboxCommandService.createPollDeadline / 60)) minutes. Check it with `tuist simulator list`."
        case let .gone(id):
            return "Simulator \(id) was deleted before it booted. Create another one."
        }
    }
}

private struct SimulatorDeleted: Codable {
    let id: String
    let deleted: Bool
}

private struct SimulatorInputSent: Codable {
    let id: String
    let input: String
}

private struct SimulatorScreenshotSaved: Codable {
    let path: String
    let width: Int
    let height: Int
    let mimeType: String

    enum CodingKeys: String, CodingKey {
        case path, width, height
        case mimeType = "mime_type"
    }
}

private struct SimulatorAppLaunched: Codable {
    let id: String
    let appID: String

    enum CodingKeys: String, CodingKey {
        case id
        case appID = "app_id"
    }
}

private struct SimulatorWithApp: Codable {
    let simulator: ServerSimulator
    let appID: String

    enum CodingKeys: String, CodingKey {
        case simulator
        case appID = "app_id"
    }
}

/// A file the server exported, such as a recording, and where it was saved.
private struct SimulatorRecordingSaved: Codable {
    let path: String?
    let url: String
    let sizeBytes: Int

    enum CodingKeys: String, CodingKey {
        case path, url
        case sizeBytes = "size_bytes"
    }
}

private struct SimulatorURLOpened: Codable {
    let id: String
    let url: String
}

#if os(macOS)
    extension SimulatorFrame {
        init(_ frame: ServerSimulatorView.framePayload) {
            self.init(
                kind: frame.kind,
                screenWidth: frame.screen_width,
                screenHeight: frame.screen_height,
                bezelX: frame.bezel_x,
                bezelY: frame.bezel_y,
                radius: frame.radius,
                bodyRadius: frame.body_radius,
                homeButton: frame.home_button,
                cutout: frame.cutout.map { .init(kind: $0.kind, width: $0.width, height: $0.height, top: $0.top) },
                buttons: frame.buttons.map { .init(side: $0.side, start: $0.start, length: $0.length) }
            )
        }
    }
#endif
