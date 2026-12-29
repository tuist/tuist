#if os(macOS)
    import AppKit
    import CoreImage
    import CoreMedia
    import Foundation
    import VideoToolbox

    /// A window that shows a cloud simulator's live view and sends it the mouse and keyboard, like Simulator.app.
    ///
    /// The view is simstream's WebSocket (`infra/simstream/README.md`): binary `[1 avcC | 2 key | 3 delta]` H.264
    /// frames in AVCC, which VideoToolbox decodes in hardware, and JSON input. The window asks for `[4 key | 5 delta]`,
    /// which carry each frame's capture time, and shows them on the display's refresh as evenly as they were captured
    /// (`SimulatorFramePacer`); a simstream without them sends 2 and 3, shown as they decode. A click is a touch,
    /// Option adds a second finger mirrored through the center, keys go as HID usages by their physical position,
    /// Cmd+V pastes this Mac's clipboard, and the Device menu and the toolbar press Home and the side button, turn
    /// and shake the device and open the app switcher, with Simulator.app's shortcuts. The window opens at once with a
    /// spinner, since starting the stream on the remote Mac takes seconds, and draws the device's frame from Xcode's
    /// DeviceKit chrome when this Mac has it (`DeviceChrome`). simstream reports the device's orientation; its
    /// framebuffer stays portrait and draws a turned app on its side, so the whole device turns in the window.
    @MainActor
    final class SimulatorWindow: NSObject, NSWindowDelegate { // swiftlint:disable:this type_body_length
        struct Endpoint: Sendable {
            let url: URL
            let accessToken: String
            let streamToken: String
            /// The frame the window draws when Xcode has none for the device; nil from servers that predate it.
            let frame: SimulatorFrame?
        }

        /// Shows the window, opens the view behind its spinner, and runs until the window closes; throws what
        /// ended it otherwise. `subtitle` is the runtime, such as "iOS 27.2", under the device's name. An `android`
        /// `platform` gets Android's controls: Back, Home and the app switcher, and no rotating or shaking. A
        /// `desktop` view is a macOS sandbox's whole screen from simstream's `display` mode: no device frame or
        /// device controls, and the mouse, scroll wheel and keys, Command included, go to the Mac as its desktop
        /// input (`DesktopScreen.js` in the dashboard does the same).
        static func show(
            title: String,
            subtitle: String,
            deviceType: String?,
            platform: String?,
            desktop: Bool = false,
            open: @escaping @Sendable () async throws -> Endpoint
        ) async throws {
            try await MainActor.run {
                SimulatorAppIdentity.name()
                let app = NSApplication.shared
                app.setActivationPolicy(.regular)
                SimulatorAppIdentity.apply(to: app)
                let viewer = SimulatorWindow(
                    title: title,
                    subtitle: subtitle,
                    chrome: deviceType.flatMap(DeviceChrome.load),
                    android: platform == "android",
                    desktop: desktop,
                    open: open
                )
                app.mainMenu = viewer.mainMenu()
                viewer.start()
                app.activate(ignoringOtherApps: true)
                app.run()
                if let failure = viewer.failure { throw failure }
            }
        }

        private let title: String
        private let android: Bool
        private let desktop: Bool
        /// Desktop keys sent down and not yet up, released when the window stops being key so none stays down on the Mac.
        private var heldKeys = Set<Int>()
        private let open: @Sendable () async throws -> Endpoint
        private let window: NSWindow
        private let rotator: RotatingView
        private let backdrop: TitlebarBackdropView
        /// The device's shape as shown: its frame's, or the stream's without one, turned when sideways.
        private var shape: NSSize
        private let device: DeviceView
        private var screen: SimulatorScreenView { device.screen }
        private let session = URLSession(configuration: .ephemeral)
        private var socket: URLSessionWebSocketTask?
        private var format: CMVideoFormatDescription?
        private var decoder: VTDecompressionSession?
        private var dimensions: CMVideoDimensions?
        private var waitingForKeyFrame = true
        private var failedAttempts = 0
        private var failure: Error?
        private var closed = false
        private var pinger: Timer?
        /// Counterclockwise degrees the device is turned on screen: simstream's orientation.
        private var rotation: CGFloat = 0
        private var recorder: SimulatorScreenRecorder?
        private var recordButton: NSButton?
        private var thumbnail: CaptureThumbnailView?
        /// Stream statistics since the overlay last drew them (Device > Show Stream Stats).
        private var received = (frames: 0, bytes: 0, decodeSeconds: 0.0)
        private var statsLabel: NSTextField?
        private var statsTimer: Timer?
        private var statsSince: CFTimeInterval = 0
        private var pacer = SimulatorFramePacer<CVImageBuffer>()
        private var displayLink: CADisplayLink?
        /// Refreshes in a row that had no frame waiting.
        private var idleRefreshes = 0
        /// The display link pauses after this many idle refreshes, about half a second at 60 Hz. Pausing as soon as the
        /// pacer is empty, which at 60 fps is after nearly every frame, makes the next frame wait for the link to start
        /// again, which can cost a refresh, more so on a ProMotion display that has dropped its refresh rate.
        private static let pauseAfterIdleRefreshes = 30

        /// Like Simulator.app: the device's frame is the window, under a title bar with the device and its runtime on
        /// the left and Home, Screenshot and Rotate on the right; dragging the frame moves the window (`DeviceView`).
        /// Everything else is in the Device menu.
        private init(
            title: String,
            subtitle: String,
            chrome: DeviceChrome?,
            android: Bool,
            desktop: Bool,
            open: @escaping @Sendable () async throws -> Endpoint
        ) {
            self.title = title
            self.android = android
            self.desktop = desktop
            self.open = open
            device = DeviceView(chrome: chrome)
            rotator = RotatingView(content: device)
            backdrop = TitlebarBackdropView(content: rotator)
            // A sandbox's display is 2560x1600 until the stream says otherwise.
            shape = chrome?.size ?? (desktop ? NSSize(width: 1440, height: 900) : NSSize(width: 390, height: 844))
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window = NSWindow(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
            // Swift owns the window; AppKit's default release on close would free it a second time, which crashed
            // when `show`'s autorelease pool drained after the window closed.
            window.isReleasedWhenClosed = false
            super.init()
            window.title = title
            window.subtitle = subtitle
            window.contentView = backdrop
            window.delegate = self
            // An empty toolbar puts the title and subtitle on the left. The buttons are a trailing accessory, which
            // stays whole on a window as narrow as the device, where toolbar items fold into an overflow menu.
            window.toolbar = NSToolbar(identifier: "simulator")
            window.toolbarStyle = .unifiedCompact
            let entries = desktop ? Self.desktopTitlebarButtons : android ? Self.androidTitlebarButtons : Self.titlebarButtons
            let buttons = NSStackView(views: entries.map { entry in
                let button = NSButton(
                    image: NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.title) ?? NSImage(),
                    target: self,
                    action: entry.selector
                )
                button.isBordered = false
                button.toolTip = entry.title
                button.contentTintColor = .secondaryLabelColor
                button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
                return button
            })
            recordButton = buttons.views
                .compactMap { $0 as? NSButton }
                .first { $0.action == #selector(SimulatorWindow.toggleRecording) }
            buttons.spacing = 10
            buttons.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 12)
            buttons.frame.size = buttons.fittingSize
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = buttons
            accessory.layoutAttribute = .trailing
            window.addTitlebarAccessoryViewController(accessory)
            // Only the title bar has a background: the frame's rounded corners and the space around it show the
            // desktop.
            window.isOpaque = false
            window.backgroundColor = .clear
            let height = ((NSScreen.main?.visibleFrame.height ?? 900) * 0.85).rounded()
            window.setContentSize(windowSize(forHeight: height))
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(screen)
            if desktop {
                screen.onMouse = { [weak self] point, phase, button in
                    var message: [String: Any] = ["t": "mouse", "x": point.x, "y": point.y, "p": phase]
                    if let button { message["b"] = button }
                    self?.send(message)
                }
                screen.onScroll = { [weak self] point, dx, dy in
                    self?.send(["t": "scroll", "x": point.x, "y": point.y, "dx": dx, "dy": dy])
                }
            } else {
                screen.onTouch = { [weak self] point, phase, twoFingers, sentAt in
                    self?.touch(point, phase: phase, twoFingers: twoFingers, sentAt: sentAt)
                }
            }
            screen.onKey = { [weak self] event, down in self?.key(event, down: down) }
            screen.onModifiers = { [weak self] event in self?.modifiers(event) }
            screen.onKeyEquivalent = { event in NSApp.mainMenu?.performKeyEquivalent(with: event) == true }
            // simstream presses Home and the side button; the frame's volume and action buttons are drawn only.
            device.onButton = { [weak self] name in if name == "power" { self?.button("lock") } }
            // The ports gateway closes idle WebSockets; frames only flow while the screen changes.
            pinger = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.socket?.sendPing { _ in } }
            }
        }

        /// Opens the view in the background: the server starts simstream on the simulator's Mac first.
        private func start() {
            screen.showStatus("Starting the stream…")
            let open = open
            Task.detached { [weak self] in
                do {
                    let endpoint = try await open()
                    Self.onMain { [weak self] in
                        guard let self, !closed else { return }
                        screen.showStatus("Connecting…")
                        if device.chrome == nil, let frame = endpoint.frame { applyChrome(.drawn(frame)) }
                        connect(endpoint)
                    }
                } catch {
                    Self.onMain { [weak self] in
                        guard let self, !closed else { return }
                        failure = error
                        window.close()
                    }
                }
            }
        }

        /// Draws the server's frame once the view brings it, and gives the window its shape.
        private func applyChrome(_ chrome: DeviceChrome) {
            device.apply(chrome)
            shape = sideways ? NSSize(width: chrome.size.height, height: chrome.size.width) : chrome.size
            window.setContentSize(windowSize(forHeight: window.frame.height))
        }

        // MARK: Connection

        private func connect(_ endpoint: Endpoint) {
            var request = URLRequest(url: endpoint.url)
            request.setValue(endpoint.accessToken, forHTTPHeaderField: "X-Tuist-Port-Token")
            request.setValue("token.\(endpoint.streamToken)", forHTTPHeaderField: "Sec-WebSocket-Protocol")
            let socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = 32 << 20
            self.socket = socket
            waitingForKeyFrame = true
            pacer.reset()
            socket.resume()
            socket.send(.string(#"{"t":"hello","timestamps":true}"#)) { _ in }
            receive(on: socket)
        }

        /// Runs `block` on the main thread through its run loop. `show` runs `NSApplication.run()` inside a main
        /// actor job, which holds the serial main dispatch queue for the window's life, so neither
        /// `DispatchQueue.main` nor a `@MainActor` task would ever run; the run loop keeps turning.
        private nonisolated static func onMain(_ block: @escaping @MainActor () -> Void) {
            let loop = CFRunLoopGetMain()
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { block() } }
            CFRunLoopWakeUp(loop)
        }

        private func receive(on socket: URLSessionWebSocketTask) {
            socket.receive { [weak self] result in
                Self.onMain {
                    guard let self, self.socket === socket else { return }
                    switch result {
                    case let .success(.data(data)):
                        self.frame(data)
                        self.receive(on: socket)
                    case let .success(.string(text)):
                        self.message(text)
                        self.receive(on: socket)
                    case .success:
                        self.receive(on: socket)
                    case let .failure(error):
                        self.reconnect(after: error)
                    }
                }
            }
        }

        /// A deploy or the gateway's periodic access check can end the WebSocket; the view is opened again,
        /// which gives a fresh access token, up to five times in a row without a frame in between.
        private func reconnect(after error: Error) {
            guard !closed else { return }
            socket = nil
            failedAttempts += 1
            guard failedAttempts <= 5 else {
                failure = error
                window.close()
                return
            }
            screen.showStatus("Reconnecting…")
            let open = open
            Task.detached { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                do {
                    let endpoint = try await open()
                    Self.onMain { [weak self] in
                        guard let self, !closed else { return }
                        connect(endpoint)
                    }
                } catch {
                    Self.onMain { [weak self] in self?.reconnect(after: error) }
                }
            }
        }

        // MARK: Video

        private func frame(_ data: Data) {
            guard let type = data.first else { return }
            received.bytes += data.count
            let payload = data.dropFirst()
            switch type {
            case 1:
                guard let format = Self.formatDescription(avcC: payload) else { return }
                self.format = format
                startDecoder(format)
                resize(to: CMVideoFormatDescriptionGetDimensions(format))
            case 2, 3, 4, 5:
                var payload = payload
                var captured: Double?
                if type >= 4 {
                    guard payload.count > 8 else { return }
                    captured = Double(payload.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) / 1_000_000
                    payload = payload.dropFirst(8)
                }
                if type == 2 || type == 4 { waitingForKeyFrame = false }
                guard !waitingForKeyFrame, let decoder, let format,
                      let sample = Self.sampleBuffer(payload, format: format)
                else { return }
                let submitted = CACurrentMediaTime()
                let status = VTDecompressionSessionDecodeFrame(
                    decoder,
                    sampleBuffer: sample,
                    flags: [._EnableAsynchronousDecompression],
                    infoFlagsOut: nil
                ) { [weak self] status, _, image, _, _ in
                    guard status == noErr, let image else {
                        Self.onMain { self?.waitingForKeyFrame = true }
                        return
                    }
                    let decoded = CACurrentMediaTime()
                    Self.onMain {
                        guard let self else { return }
                        if let captured {
                            self.pacer.add(image, captured: captured, arrived: decoded)
                            self.startDisplayLink()
                        } else {
                            self.display(image)
                        }
                        self.received.frames += 1
                        self.received.decodeSeconds += decoded - submitted
                    }
                }
                if status != noErr { waitingForKeyFrame = true }
                failedAttempts = 0
            default:
                break
            }
        }

        private func display(_ image: CVImageBuffer) {
            screen.show(image)
            recorder?.append(image)
        }

        private func startDisplayLink() {
            idleRefreshes = 0
            if let displayLink {
                displayLink.isPaused = false
                return
            }
            let link = screen.displayLink(target: self, selector: #selector(SimulatorWindow.refresh(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        /// Each refresh of the display the screen is on shows the newest frame due by the time it reaches the glass.
        @objc private func refresh(_ link: CADisplayLink) {
            if let image = pacer.frame(dueBy: link.targetTimestamp) {
                display(image)
                idleRefreshes = 0
            } else if pacer.isEmpty {
                idleRefreshes += 1
                if idleRefreshes >= Self.pauseAfterIdleRefreshes { link.isPaused = true }
            }
        }

        /// Without a device frame, the window takes the stream's aspect ratio.
        private func resize(to size: CMVideoDimensions) {
            guard device.chrome == nil, size.width > 0, size.height > 0,
                  size.width != dimensions?.width || size.height != dimensions?.height
            else { return }
            dimensions = size
            shape = NSSize(width: Int(size.width), height: Int(size.height))
            if sideways { shape = NSSize(width: shape.height, height: shape.width) }
            window.setContentSize(windowSize(forHeight: window.frame.height))
        }

        /// The window's size `height` tall that shows the device whole under the title bar.
        private func windowSize(forHeight height: CGFloat) -> NSSize {
            let device = max(100, height - backdrop.titlebarHeight)
            return NSSize(width: (device * shape.width / shape.height).rounded(), height: height.rounded())
        }

        private var sideways: Bool { abs(rotation) == 90 }

        /// simstream's text messages: acks, which the window doesn't ask for, and the device's orientation.
        private func message(_ text: String) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let orientation = json["orientation"] as? String,
                  let degrees = Self.rotations[orientation], degrees != rotation
            else { return }
            let wasSideways = sideways
            rotation = degrees
            rotator.rotation = degrees
            guard sideways != wasSideways else { return }
            // Turns the device in place: its width becomes its height, about the window's center, smaller when the
            // turned device would not fit on the display.
            shape = NSSize(width: shape.height, height: shape.width)
            let deviceHeight = rotator.frame.width
            var size = windowSize(forHeight: deviceHeight + backdrop.titlebarHeight)
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
               size.width > visible.width || size.height > visible.height
            {
                let scale = min(visible.width / size.width, visible.height / size.height)
                size = windowSize(forHeight: (deviceHeight * scale).rounded() + backdrop.titlebarHeight)
            }
            var frame = NSRect(
                x: window.frame.midX - size.width / 2,
                y: window.frame.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
                frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
            }
            window.setFrame(frame, display: true, animate: true)
        }

        /// Counterclockwise degrees on screen for each orientation simstream reports.
        private static let rotations: [String: CGFloat] = [
            "portrait": 0, "landscapeLeft": 90, "landscapeRight": -90, "portraitUpsideDown": 180,
        ]

        private static func formatDescription(avcC: Data) -> CMVideoFormatDescription? {
            let bytes = [UInt8](avcC)
            var index = 5
            var sets: [[UInt8]] = []
            func readSets(count: Int) -> Bool {
                for _ in 0 ..< count {
                    guard index + 2 <= bytes.count else { return false }
                    let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
                    index += 2
                    guard index + length <= bytes.count else { return false }
                    sets.append(Array(bytes[index ..< index + length]))
                    index += length
                }
                return true
            }
            guard bytes.count > 6 else { return nil }
            let spsCount = Int(bytes[index] & 0x1F)
            index += 1
            guard readSets(count: spsCount), index < bytes.count else { return nil }
            let ppsCount = Int(bytes[index])
            index += 1
            guard readSets(count: ppsCount), !sets.isEmpty else { return nil }

            let pointers = sets.map { set -> UnsafeMutablePointer<UInt8> in
                let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
                pointer.initialize(from: set, count: set.count)
                return pointer
            }
            defer { pointers.forEach { $0.deallocate() } }
            var format: CMFormatDescription?
            let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: sets.count,
                parameterSetPointers: pointers.map { UnsafePointer($0) },
                parameterSetSizes: sets.map(\.count),
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
            return status == noErr ? format : nil
        }

        private static func sampleBuffer(_ frame: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
            let length = frame.count
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: length,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: length,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block
            ) == noErr, let block else { return nil }
            let copied = frame.withUnsafeBytes { bytes in
                CMBlockBufferReplaceDataBytes(
                    with: bytes.baseAddress!,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: length
                )
            }
            guard copied == noErr else { return nil }
            var sample: CMSampleBuffer?
            var size = length
            guard CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: format,
                sampleCount: 1,
                sampleTimingEntryCount: 0,
                sampleTimingArray: nil,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &size,
                sampleBufferOut: &sample
            ) == noErr, let sample else { return nil }
            return sample
        }

        /// Hardware H.264 decoding into IOSurface-backed BGRA frames, which the screen shows as layer contents.
        /// AVSampleBufferDisplayLayer decoded these untimed frames but showed nothing on macOS 27.
        private func startDecoder(_ format: CMVideoFormatDescription) {
            if let decoder { VTDecompressionSessionInvalidate(decoder) }
            decoder = nil
            waitingForKeyFrame = true
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ]
            var session: VTDecompressionSession?
            guard VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: format,
                decoderSpecification: nil,
                imageBufferAttributes: attributes as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &session
            ) == noErr else { return }
            decoder = session
        }

        // MARK: Input

        private func send(_ message: [String: Any]) {
            guard let socket,
                  let data = try? JSONSerialization.data(withJSONObject: message),
                  let text = String(data: data, encoding: .utf8)
            else { return }
            socket.send(.string(text)) { _ in }
        }

        /// `sentAt` is the mouse event's time, in seconds; simstream applies touches spaced as these say.
        private func touch(_ point: CGPoint, phase: Int, twoFingers: Bool, sentAt: TimeInterval) {
            var message: [String: Any] = ["t": "touch", "x": point.x, "y": point.y, "p": phase, "ts": sentAt * 1000]
            if twoFingers {
                message["x2"] = 1 - point.x
                message["y2"] = 1 - point.y
            }
            send(message)
        }

        private func key(_ event: NSEvent, down: Bool) {
            if desktop { return desktopKey(event, down: down) }
            if event.modifierFlags.contains(.command) {
                if down { shortcut(event) }
                return
            }
            guard !(down && event.isARepeat), let usage = Self.usages[event.keyCode] else { return }
            send(["t": "key", "u": usage, "d": down])
        }

        private func shortcut(_ event: NSEvent) {
            // The Device menu's shortcuts never get here (`SimulatorScreenView.performKeyEquivalent`).
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v":
                if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { send(["t": "paste", "s": text]) }
            default:
                // Other shortcuts, such as Cmd+A or Cmd+Z, go to iOS as they are.
                guard let usage = Self.usages[event.keyCode] else { return }
                for (key, down) in [(Self.leftCommand, true), (usage, true), (usage, false), (Self.leftCommand, false)] {
                    send(["t": "key", "u": key, "d": down])
                }
            }
        }

        /// As the dashboard sends them: printable characters as text, so this Mac's keyboard layout decides what is
        /// typed; other keys, and keys pressed with Command or Control, as HID usages, so shortcuts reach the Mac.
        private func desktopKey(_ event: NSEvent, down: Bool) {
            let flags = event.modifierFlags
            if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v" {
                if down, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                    send(["t": "paste", "s": text])
                }
                return
            }
            if !flags.contains(.command), !flags.contains(.control), let text = event.characters,
               text.count == 1, let scalar = text.unicodeScalars.first,
               scalar.value >= 0x20, scalar.value != 0x7F, !(0xF700 ... 0xF8FF).contains(scalar.value)
            {
                if down { send(["t": "text", "s": text]) }
                return
            }
            guard let usage = Self.usages[event.keyCode] ?? Self.desktopUsages[event.keyCode] else { return }
            // AppKit sends no key up for a key pressed while Command is down, so a shortcut's key goes down and up at
            // once; Command itself is held through `modifiers`.
            if flags.contains(.command) {
                if down { [true, false].forEach { send(["t": "key", "u": usage, "d": $0]) } }
                return
            }
            if down { heldKeys.insert(usage) } else { heldKeys.remove(usage) }
            send(["t": "key", "u": usage, "d": down])
        }

        private func button(_ name: String) {
            send(["t": "button", "b": name, "d": true])
            send(["t": "button", "b": name, "d": false])
        }

        // MARK: Device menu and control bar

        @objc private func pressBack() { button("back") }
        @objc private func pressHome() { button("home") }
        @objc private func pressLock() { button("lock") }
        @objc private func rotateLeft() { send(["t": "rotate", "dir": "left"]) }
        @objc private func rotateRight() { send(["t": "rotate", "dir": "right"]) }
        @objc private func shake() { send(["t": "shake"]) }
        @objc private func appSwitcher() { send(["t": "appswitcher"]) }
        @objc private func closeWindow() { window.close() }

        /// Saves what the screen shows, turned the way the device faces, to the Desktop, as Device Hub does.
        @objc private func saveScreenshot() {
            guard let frame = screen.currentFrame else { return }
            let quarterTurns = Int((rotation / 90).rounded())
            let image = CIImage(cvImageBuffer: frame).oriented(Self.orientation(forQuarterTurns: quarterTurns))
            let rep = NSBitmapImageRep(ciImage: image)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let name = "\(desktop ? "Sandbox" : "Simulator") Screenshot - \(title) - \(formatter.string(from: Date())).png"
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            let url = desktop.appendingPathComponent(name)
            do {
                try png.write(to: url)
                NSSound(named: "Grab")?.play()
                screen.flash()
                if let cgImage = rep.cgImage { showThumbnail(cgImage, url: url, isMovie: false) }
            } catch {
                NSSound.beep()
            }
        }

        /// Starts or stops recording the screen to a movie on the Desktop. The button turns into a red Stop while it
        /// records, and the finished movie leaves a thumbnail like a screenshot's.
        @objc private func toggleRecording() {
            if let recorder {
                self.recorder = nil
                updateRecordingControls(recording: false)
                let quarterTurns = Int((rotation / 90).rounded())
                let poster = recorder.poster.flatMap { Self.cgImage($0, quarterTurns: quarterTurns) }
                recorder.finish { [weak self] url in
                    Self.onMain {
                        guard let self, let url else { return NSSound.beep() }
                        if let poster { self.showThumbnail(poster, url: url, isMovie: true) }
                    }
                }
                return
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let name = "Simulator Screen Recording - \(title) - \(formatter.string(from: Date())).mov"
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            do {
                let recorder = try SimulatorScreenRecorder(url: desktop.appendingPathComponent(name), rotation: rotation)
                if let frame = screen.currentFrame { recorder.append(frame) }
                self.recorder = recorder
                updateRecordingControls(recording: true)
            } catch {
                NSSound.beep()
            }
        }

        /// Frames a second, the stream's bitrate and the mean decode time, under the Dynamic Island.
        @objc private func toggleStats() {
            if let statsLabel {
                statsLabel.removeFromSuperview()
                self.statsLabel = nil
                statsTimer?.invalidate()
                statsTimer = nil
                return
            }
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            label.textColor = .white
            label.drawsBackground = true
            label.backgroundColor = NSColor.black.withAlphaComponent(0.6)
            // Below the status bar and Dynamic Island, which the screen's rounded corners would clip.
            label.translatesAutoresizingMaskIntoConstraints = false
            screen.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
                label.topAnchor.constraint(equalTo: screen.topAnchor, constant: 56),
            ])
            statsLabel = label
            received = (0, 0, 0)
            statsSince = CACurrentMediaTime()
            statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let label = self.statsLabel else { return }
                    let now = CACurrentMediaTime()
                    let elapsed = max(0.001, now - self.statsSince)
                    self.statsSince = now
                    let frames = self.received.frames
                    let decode = frames > 0 ? self.received.decodeSeconds / Double(frames) * 1000 : 0
                    label.stringValue = String(
                        format: " %.0f fps  %.1f Mbit/s  decode %.1f ms  buffer %.0f ms ",
                        Double(frames) / elapsed,
                        Double(self.received.bytes) * 8 / elapsed / 1_000_000,
                        decode,
                        self.pacer.delay * 1000
                    )
                    self.received = (0, 0, 0)
                }
            }
        }

        private func updateRecordingControls(recording: Bool) {
            let symbol = recording ? "stop.circle.fill" : "record.circle"
            let title = recording ? "Stop Recording" : "Record Screen"
            recordButton?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            recordButton?.contentTintColor = recording ? .systemRed : .secondaryLabelColor
            recordButton?.toolTip = title
            NSApp.mainMenu?.items
                .compactMap(\.submenu)
                .flatMap(\.items)
                .filter { $0.action == #selector(SimulatorWindow.toggleRecording) }
                .forEach { $0.title = title }
        }

        private static func cgImage(_ frame: CVImageBuffer, quarterTurns: Int) -> CGImage? {
            let image = CIImage(cvImageBuffer: frame).oriented(orientation(forQuarterTurns: quarterTurns))
            return CIContext().createCGImage(image, from: image.extent)
        }

        /// The capture's thumbnail in the window's bottom-right corner, replacing the previous one.
        private func showThumbnail(_ image: CGImage, url: URL, isMovie: Bool) {
            thumbnail?.removeFromSuperview()
            let view = CaptureThumbnailView(image: image, url: url, isMovie: isMovie)
            let width = min(160, max(90, (backdrop.bounds.width * 0.28).rounded()))
            let height = (width * CGFloat(image.height) / CGFloat(max(1, image.width))).rounded()
            view.onDismiss = { [weak self, weak view] in if self?.thumbnail === view { self?.thumbnail = nil } }
            view.present(in: backdrop, size: NSSize(width: width, height: height), margin: 14)
            thumbnail = view
        }

        /// The orientation that turns the unturned frame `turns` quarter turns counterclockwise.
        private static func orientation(forQuarterTurns turns: Int) -> CGImagePropertyOrientation {
            switch (turns % 4 + 4) % 4 {
            case 1: .left
            case 2: .down
            case 3: .right
            default: .up
            }
        }

        private struct Action {
            let title: String
            let selector: Selector
            let key: String
            let modifiers: NSEvent.ModifierFlags
        }

        private static let arrowLeft = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        private static let arrowRight = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))

        /// The Device menu, with Simulator.app's shortcuts, in groups. An Android emulator's has Back, with the Android
        /// Emulator's shortcut, and no rotating or shaking, which emuview can't do yet.
        private static func actions(android: Bool) -> [[Action]] {
            android ? androidActions : actions
        }

        private static let androidActions: [[Action]] = [
            [
                Action(title: "Back", selector: #selector(SimulatorWindow.pressBack), key: "\u{8}", modifiers: [.command]),
            ] + actions[0],
        ] + actions.dropFirst(2)

        /// A sandbox's screen has no device to press, turn or shake, and its menu items take no shortcuts, so Cmd+S, Cmd+R
        /// and the rest reach the Mac.
        private static let desktopActions: [[Action]] = actions.dropFirst(2).map { group in
            group.map { Action(title: $0.title, selector: $0.selector, key: "", modifiers: []) }
        }

        private static let actions: [[Action]] = [
            [
                Action(title: "Home", selector: #selector(SimulatorWindow.pressHome), key: "h", modifiers: [.command, .shift]),
                Action(
                    title: "App Switcher",
                    selector: #selector(SimulatorWindow.appSwitcher),
                    key: "h",
                    modifiers: [.command, .control, .shift]
                ),
                Action(title: "Lock", selector: #selector(SimulatorWindow.pressLock), key: "l", modifiers: [.command]),
            ],
            [
                Action(
                    title: "Rotate Left",
                    selector: #selector(SimulatorWindow.rotateLeft),
                    key: arrowLeft,
                    modifiers: [.command]
                ),
                Action(
                    title: "Rotate Right",
                    selector: #selector(SimulatorWindow.rotateRight),
                    key: arrowRight,
                    modifiers: [.command]
                ),
                Action(title: "Shake", selector: #selector(SimulatorWindow.shake), key: "z", modifiers: [.command, .control]),
            ],
            [
                Action(
                    title: "Save Screen",
                    selector: #selector(SimulatorWindow.saveScreenshot),
                    key: "s",
                    modifiers: [.command]
                ),
                Action(
                    title: "Record Screen",
                    selector: #selector(SimulatorWindow.toggleRecording),
                    key: "r",
                    modifiers: [.command]
                ),
            ],
            [
                Action(
                    title: "Show Stream Stats",
                    selector: #selector(SimulatorWindow.toggleStats),
                    key: "i",
                    modifiers: [.command, .option]
                ),
            ],
        ]

        fileprivate func mainMenu() -> NSMenu {
            let name = SimulatorAppIdentity.name
            func item(
                _ title: String,
                _ selector: Selector?,
                _ key: String = "",
                _ modifiers: NSEvent.ModifierFlags = [.command]
            ) -> NSMenuItem {
                let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                if let selector, responds(to: selector) { item.target = self }
                return item
            }
            func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
                let menu = NSMenu(title: title)
                items.forEach(menu.addItem)
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = menu
                return item
            }
            let main = NSMenu()
            main.addItem(submenu(name, [
                item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
                .separator(),
                item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
                .separator(),
                item("Quit \(name)", #selector(SimulatorWindow.closeWindow), "q"),
            ]))
            let actions = desktop ? Self.desktopActions : Self.actions(android: android)
            let device = actions.enumerated().flatMap { index, group in
                (index > 0 ? [NSMenuItem.separator()] : []) + group.map { item($0.title, $0.selector, $0.key, $0.modifiers) }
            }
            main.addItem(submenu(desktop ? "Screen" : "Device", device))
            main.addItem(submenu("Window", [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Close", #selector(SimulatorWindow.closeWindow), "w"),
            ]))
            return main
        }

        /// Simulator.app's title bar buttons: symbol, tooltip and action.
        private struct TitlebarButton {
            let symbol: String
            let title: String
            let selector: Selector
        }

        private static let titlebarButtons = [
            TitlebarButton(symbol: "house", title: "Home", selector: #selector(SimulatorWindow.pressHome)),
            TitlebarButton(symbol: "camera", title: "Save Screen", selector: #selector(SimulatorWindow.saveScreenshot)),
            TitlebarButton(symbol: "record.circle", title: "Record Screen", selector: #selector(SimulatorWindow.toggleRecording)),
            TitlebarButton(symbol: "rotate.left", title: "Rotate", selector: #selector(SimulatorWindow.rotateLeft)),
        ]

        /// The dashboard's Android controls (`TuistWeb.SimulatorLive.device_control_groups/1`): Back, Home and the app
        /// switcher in Android's order, then Save Screen. Recording stays in the Device menu: a fifth button leaves no
        /// room for the title on a window as narrow as a phone.
        private static let androidTitlebarButtons = [
            TitlebarButton(symbol: "chevron.backward", title: "Back", selector: #selector(SimulatorWindow.pressBack)),
            TitlebarButton(symbol: "house", title: "Home", selector: #selector(SimulatorWindow.pressHome)),
            TitlebarButton(symbol: "square.on.square", title: "App Switcher", selector: #selector(SimulatorWindow.appSwitcher)),
            TitlebarButton(symbol: "camera", title: "Save Screen", selector: #selector(SimulatorWindow.saveScreenshot)),
        ]

        /// A sandbox's screen has no Home or Rotate; the window keeps Save Screen and Record Screen.
        private static let desktopTitlebarButtons = [
            TitlebarButton(symbol: "camera", title: "Save Screen", selector: #selector(SimulatorWindow.saveScreenshot)),
            TitlebarButton(symbol: "record.circle", title: "Record Screen", selector: #selector(SimulatorWindow.toggleRecording)),
        ]

        /// Shift, Option, Control and Caps Lock, by side. Command stays on this Mac for the shortcuts above, except on a
        /// sandbox's screen, where it is held on the Mac too.
        private func modifiers(_ event: NSEvent) {
            var flags: [UInt16: NSEvent.ModifierFlags] = [
                0x38: .shift, 0x3C: .shift, 0x3A: .option, 0x3D: .option, 0x3B: .control, 0x3E: .control,
            ]
            if desktop {
                flags[0x37] = .command
                flags[0x36] = .command
            }
            guard let usage = Self.usages[event.keyCode] ?? (desktop ? Self.desktopUsages[event.keyCode] : nil) else { return }
            if event.keyCode == 0x39 {
                send(["t": "key", "u": usage, "d": true])
                send(["t": "key", "u": usage, "d": false])
            } else if let flag = flags[event.keyCode] {
                let down = event.modifierFlags.contains(flag)
                if desktop, down { heldKeys.insert(usage) } else { heldKeys.remove(usage) }
                send(["t": "key", "u": usage, "d": down])
            }
        }

        private static let leftCommand = 0xE3

        /// macOS virtual key codes (`kVK_*`, physical positions) to HID keyboard usages (page 0x07).
        private static let usages: [UInt16: Int] = [
            0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09, 0x05: 0x0A, 0x04: 0x0B,
            0x22: 0x0C, 0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F, 0x2E: 0x10, 0x2D: 0x11, 0x1F: 0x12, 0x23: 0x13,
            0x0C: 0x14, 0x0F: 0x15, 0x01: 0x16, 0x11: 0x17, 0x20: 0x18, 0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B,
            0x10: 0x1C, 0x06: 0x1D, 0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21, 0x17: 0x22, 0x16: 0x23,
            0x1A: 0x24, 0x1C: 0x25, 0x19: 0x26, 0x1D: 0x27, 0x24: 0x28, 0x35: 0x29, 0x33: 0x2A, 0x30: 0x2B,
            0x31: 0x2C, 0x1B: 0x2D, 0x18: 0x2E, 0x21: 0x2F, 0x1E: 0x30, 0x2A: 0x31, 0x29: 0x33, 0x27: 0x34,
            0x32: 0x35, 0x2B: 0x36, 0x2F: 0x37, 0x2C: 0x38, 0x39: 0x39, 0x0A: 0x64, 0x4C: 0x58,
            0x73: 0x4A, 0x74: 0x4B, 0x75: 0x4C, 0x77: 0x4D, 0x79: 0x4E, 0x7C: 0x4F, 0x7B: 0x50, 0x7D: 0x51,
            0x7E: 0x52, 0x3B: 0xE0, 0x38: 0xE1, 0x3A: 0xE2, 0x3E: 0xE4, 0x3C: 0xE5, 0x3D: 0xE6,
        ]

        /// Keys a sandbox's screen takes beyond a simulator's: both Command keys and F1-F12.
        private static let desktopUsages: [UInt16: Int] = [
            0x37: 0xE3, 0x36: 0xE7,
            0x7A: 0x3A, 0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F,
            0x62: 0x40, 0x64: 0x41, 0x65: 0x42, 0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45,
        ]

        // MARK: NSWindowDelegate

        /// Keys still down when the window stops being key, such as Command after Cmd+Tab, would stay down on the Mac.
        func windowDidResignKey(_: Notification) {
            for usage in heldKeys {
                send(["t": "key", "u": usage, "d": false])
            }
            heldKeys.removeAll()
        }

        /// Keeps the device's shape while the window resizes.
        func windowWillResize(_: NSWindow, to size: NSSize) -> NSSize {
            windowSize(forHeight: size.height)
        }

        func windowWillClose(_: Notification) {
            closed = true
            statsTimer?.invalidate()
            displayLink?.invalidate()
            displayLink = nil
            // The process ends with the window, so a recording is finished before it does.
            if let recorder {
                self.recorder = nil
                let done = DispatchSemaphore(value: 0)
                recorder.finish { _ in done.signal() }
                _ = done.wait(timeout: .now() + 5)
            }
            pinger?.invalidate()
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
            session.invalidateAndCancel()
            if let decoder { VTDecompressionSessionInvalidate(decoder) }
            decoder = nil
            NSApp.stop(nil)
            // `stop` takes effect after the next event.
            if let wake = NSEvent.otherEvent(
                with: .applicationDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 0,
                data1: 0,
                data2: 0
            ) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
    }

    /// The device's screen: the decoded frames, and mouse and keyboard events in its coordinates.
    final class SimulatorScreenView: NSView {
        private let display = CALayer()
        /// The frame on screen, kept until the next replaces it so the decoder doesn't reuse its surface.
        private(set) var currentFrame: CVImageBuffer?
        var onTouch: ((CGPoint, Int, Bool, TimeInterval) -> Void)?
        /// A desktop's mouse instead of touches: the point, the phase (0 down, 1 move, 2 up) and the DOM's button number
        /// (0 left, 1 middle, 2 right), nil for a move without one pressed.
        var onMouse: ((CGPoint, Int, Int?) -> Void)? {
            didSet { updateTrackingAreas() }
        }

        /// A desktop's scroll wheel: the point and the distance in pixels, signed as a browser's wheel event's.
        var onScroll: ((CGPoint, CGFloat, CGFloat) -> Void)?
        /// The desktop button held down, as the dashboard keeps one at a time.
        private var pressedButton: Int?
        var onKey: ((NSEvent, Bool) -> Void)?
        var onModifiers: ((NSEvent) -> Void)?
        /// Menu shortcuts first; what no menu item takes goes to iOS.
        var onKeyEquivalent: ((NSEvent) -> Bool)?

        private let spinner = NSProgressIndicator()
        private let status = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            display.contentsGravity = .resizeAspect
            // Downscaling a full-resolution frame into a smaller window stays sharp with mipmaps.
            display.minificationFilter = .trilinear
            display.magnificationFilter = .linear
            layer?.addSublayer(display)
            spinner.style = .spinning
            spinner.controlSize = .regular
            spinner.appearance = NSAppearance(named: .darkAqua)
            status.textColor = .secondaryLabelColor
            status.font = .systemFont(ofSize: 13)
            status.alignment = .center
            status.appearance = NSAppearance(named: .darkAqua)
            for view in [spinner, status] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -12),
                status.centerXAnchor.constraint(equalTo: centerXAnchor),
                status.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 10),
            ])
        }

        /// Shows the spinner with `message` over the last frame until the next frame arrives.
        func showStatus(_ message: String) {
            status.stringValue = message
            status.isHidden = false
            spinner.isHidden = false
            spinner.startAnimation(nil)
        }

        /// A screenshot's white flash over the screen.
        func flash() {
            let flash = CALayer()
            flash.frame = bounds
            flash.backgroundColor = NSColor.white.cgColor
            flash.opacity = 0
            layer?.addSublayer(flash)
            CATransaction.begin()
            CATransaction.setCompletionBlock { flash.removeFromSuperlayer() }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9
            fade.toValue = 0
            fade.duration = 0.35
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            flash.add(fade, forKey: "flash")
            CATransaction.commit()
        }

        func show(_ image: CVImageBuffer) {
            guard let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
            if !spinner.isHidden {
                spinner.stopAnimation(nil)
                spinner.isHidden = true
                status.isHidden = true
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.contents = surface
            CATransaction.commit()
            currentFrame = image
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.frame = bounds
            CATransaction.commit()
        }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { leftMouse(event, phase: 0) }
        override func mouseDragged(with event: NSEvent) { leftMouse(event, phase: 1) }
        override func mouseUp(with event: NSEvent) { leftMouse(event, phase: 2) }
        override func rightMouseDown(with event: NSEvent) { mouse(event, phase: 0, button: 2) }
        override func rightMouseDragged(with event: NSEvent) { mouse(event, phase: 1, button: 2) }
        override func rightMouseUp(with event: NSEvent) { mouse(event, phase: 2, button: 2) }
        override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { mouse(event, phase: 0, button: 1) } }
        override func otherMouseDragged(with event: NSEvent) { if event.buttonNumber == 2 { mouse(event, phase: 1, button: 1) } }
        override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { mouse(event, phase: 2, button: 1) } }
        override func mouseMoved(with event: NSEvent) { if pressedButton == nil { mouse(event, phase: 1, button: nil) } }

        override func scrollWheel(with event: NSEvent) {
            guard let onScroll, let point = normalized(event) else { return }
            // AppKit's deltas point where the content moves, a browser's where the view does; a wheel without
            // precise deltas counts lines, which the dashboard takes as 16 pixels.
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
            onScroll(point, -event.scrollingDeltaX * scale, -event.scrollingDeltaY * scale)
        }

        /// Moves without a button pressed only reach the view through a tracking area.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            guard onMouse != nil else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func keyDown(with event: NSEvent) { onKey?(event, true) }
        override func keyUp(with event: NSEvent) { onKey?(event, false) }
        override func flagsChanged(with event: NSEvent) { onModifiers?(event) }

        /// Keeps Cmd shortcuts from beeping or reaching a menu the app doesn't have.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.modifierFlags.contains(.command) else {
                return super.performKeyEquivalent(with: event)
            }
            if onKeyEquivalent?(event) == true { return true }
            onKey?(event, true)
            return true
        }

        private func touch(_ event: NSEvent, phase: Int) {
            guard let point = normalized(event) else { return }
            onTouch?(point, phase, event.modifierFlags.contains(.option), event.timestamp)
        }

        /// The left button touches a simulator and clicks a desktop.
        private func leftMouse(_ event: NSEvent, phase: Int) {
            if onMouse == nil { touch(event, phase: phase) } else { mouse(event, phase: phase, button: 0) }
        }

        private func mouse(_ event: NSEvent, phase: Int, button: Int?) {
            guard let onMouse, let point = normalized(event) else { return }
            switch phase {
            case 0:
                guard pressedButton == nil else { return }
                pressedButton = button
            case 2:
                guard pressedButton != nil, pressedButton == button else { return }
                pressedButton = nil
            default:
                guard pressedButton == button else { return }
            }
            onMouse(point, phase, button)
        }

        /// The event's position on the screen, from 0 to 1, from the top left.
        private func normalized(_ event: NSEvent) -> CGPoint? {
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: min(max(point.x / bounds.width, 0), 1), y: min(max(point.y / bounds.height, 0), 1))
        }
    }

    /// Xcode's frame for a device type, as Simulator.app draws it: the device type's capabilities name its DeviceKit
    /// chrome, whose composite PDF is the whole device with the screen centered in it, and give the screen's size and
    /// corner radius. The chrome's side buttons stick out under the composite. Absent without Xcode, or for a device
    /// type this Mac's Xcode doesn't know.
    struct DeviceChrome {
        struct Button {
            let name: String
            let image: NSImage
            let rect: NSRect
        }

        let composite: NSImage
        /// Rectangles in points within `size`, origin at the top left; `size` leaves room for the buttons.
        let size: NSSize
        let compositeRect: NSRect
        let screen: NSRect
        let cornerRadius: CGFloat
        let buttons: [Button]
        /// Drawn over the screen, such as a camera cutout; nil for Xcode's chrome, whose screen shows its own.
        var overlay: NSImage?

        static func load(deviceType: String) -> DeviceChrome? {
            let resources = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/\(deviceType).simdevicetype/Contents/Resources"
            guard let capabilities = NSDictionary(contentsOfFile: "\(resources)/capabilities.plist")?["capabilities"]
                as? [String: Any],
                let display = (capabilities["displays"] as? [[String: Any]])?.first,
                let chromeID = display["chromeIdentifier"] as? String,
                let width = (display["width"] as? NSNumber)?.doubleValue,
                let height = (display["height"] as? NSNumber)?.doubleValue,
                let scale = (display["scale"] as? NSNumber)?.doubleValue, scale > 0
            else { return nil }
            let chrome = "/Library/Developer/DeviceKit/Chrome/\(chromeID.components(separatedBy: ".").last ?? chromeID)"
                + ".devicechrome/Contents/Resources"
            guard let data = FileManager.default.contents(atPath: "\(chrome)/chrome.json"),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let images = json["images"] as? [String: Any],
                  let compositeName = images["composite"] as? String,
                  let composite = NSImage(contentsOfFile: "\(chrome)/\(compositeName).pdf")
            else { return nil }
            let screenSize = NSSize(width: width / scale, height: height / scale)
            guard composite.size.width > screenSize.width, composite.size.height > screenSize.height else { return nil }
            let padding = ((images["padding"] as? [String: Any])?["width"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
            let compositeRect = NSRect(origin: NSPoint(x: padding, y: 0), size: composite.size)
            // A button's offset puts its inner edge that far inside the composite's left or right edge.
            let buttons = (json["inputs"] as? [[String: Any]] ?? []).compactMap { input -> Button? in
                guard input["type"] as? String == "button", let name = input["name"] as? String,
                      let imageName = input["image"] as? String,
                      let image = NSImage(contentsOfFile: "\(chrome)/\(imageName).pdf"),
                      let offset = (input["offsets"] as? [String: Any])?["normal"] as? [String: Any],
                      let x = (offset["x"] as? NSNumber)?.doubleValue, let y = (offset["y"] as? NSNumber)?.doubleValue
                else { return nil }
                let left = input["anchor"] as? String != "right"
                let originX = left ? compositeRect.minX + x - image.size.width : compositeRect.maxX + x
                return Button(name: name, image: image, rect: NSRect(origin: NSPoint(x: originX, y: y), size: image.size))
            }
            return DeviceChrome(
                composite: composite,
                size: NSSize(width: composite.size.width + 2 * padding, height: composite.size.height),
                compositeRect: compositeRect,
                screen: NSRect(
                    x: compositeRect.midX - screenSize.width / 2,
                    y: compositeRect.midY - screenSize.height / 2,
                    width: screenSize.width,
                    height: screenSize.height
                ),
                cornerRadius: (display["cornerRadiusUL"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0,
                buttons: buttons
            )
        }

        /// The frame the dashboard draws (`Tuist.Sandboxes.DeviceFrame`), for a device Xcode has no chrome for, such
        /// as an Android emulator, or a Mac without Xcode: the same bezels, corners, cutout and side buttons, in the
        /// same colors. The top button, or else the first on the right, is the side button (`power`).
        static func drawn(_ frame: SimulatorFrame) -> DeviceChrome {
            // Units of a screen 800 tall; DeviceView scales them to the window.
            let height: CGFloat = 800
            let screenSize = NSSize(
                width: height * CGFloat(frame.screenWidth) / CGFloat(max(1, frame.screenHeight)),
                height: height
            )
            let bezel = NSSize(width: frame.bezelX * height, height: frame.bezelY * height)
            let body = NSSize(width: screenSize.width + 2 * bezel.width, height: height + 2 * bezel.height)
            let thickness = (0.0045 * height).rounded(.up)
            let hasTop = frame.buttons.contains { $0.side == "top" }
            let compositeRect = NSRect(origin: NSPoint(x: thickness, y: hasTop ? thickness : 0), size: body)
            let buttons = sideButtons(frame.buttons, around: compositeRect, thickness: thickness)
            let homeButton = frame.homeButton
                ? (center: NSPoint(x: body.width / 2, y: body.height - bezel.height / 2), diameter: 0.1 * height)
                : nil
            return DeviceChrome(
                composite: Self.body(
                    size: body,
                    radius: frame.bodyRadius * height,
                    android: frame.kind == "pixel" || frame.kind == "android-tablet",
                    homeButton: homeButton
                ),
                size: NSSize(width: body.width + 2 * thickness, height: body.height + (hasTop ? thickness : 0)),
                compositeRect: compositeRect,
                screen: NSRect(
                    origin: NSPoint(x: compositeRect.minX + bezel.width, y: compositeRect.minY + bezel.height),
                    size: screenSize
                ),
                cornerRadius: frame.radius * height,
                buttons: buttons,
                overlay: frame.cutout.map { cutout($0, screen: screenSize) }
            )
        }

        /// The side buttons outside `body`'s edges, `thickness` deep.
        private static func sideButtons(
            _ buttons: [SimulatorFrame.SideButton],
            around body: NSRect,
            thickness: CGFloat
        ) -> [Button] {
            let power = buttons.firstIndex { $0.side == "top" } ?? buttons.firstIndex { $0.side == "right" }
            return buttons.enumerated().map { index, button in
                let start = CGFloat(button.start) / 100
                let length = CGFloat(button.length) / 100
                let rect = switch button.side {
                case "top":
                    NSRect(x: body.minX + start * body.size.width, y: 0, width: length * body.size.width, height: thickness)
                case "left":
                    NSRect(x: 0, y: body.minY + start * body.size.height, width: thickness, height: length * body.size.height)
                default:
                    NSRect(
                        x: body.maxX,
                        y: body.minY + start * body.size.height,
                        width: thickness,
                        height: length * body.size.height
                    )
                }
                return Button(
                    name: index == power ? "power" : "button",
                    image: sideButton(rect.size, side: button.side),
                    rect: rect
                )
            }
        }

        /// The camera cutout over the screen: a pill for the Dynamic Island and a punch hole, else a notch.
        private static func cutout(_ cutout: SimulatorFrame.Cutout, screen: NSSize) -> NSImage {
            NSImage(size: screen, flipped: true) { _ in
                let size = NSSize(width: cutout.width * screen.height, height: cutout.height * screen.height)
                let rect = NSRect(
                    origin: NSPoint(x: (screen.width - size.width) / 2, y: cutout.top * screen.height),
                    size: size
                )
                let path = if cutout.kind == "notch" {
                    notch(rect)
                } else {
                    NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2)
                }
                NSColor.black.setFill()
                path.fill()
                return true
            }
        }

        private static func color(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
                green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }

        /// The body under the screen, as `simulator.css` draws `[data-part="device"]`: a dark gradient with a light
        /// rim, an aluminium one on a Pixel.
        private static func body(
            size: NSSize,
            radius: CGFloat,
            android: Bool,
            homeButton: (center: NSPoint, diameter: CGFloat)?
        ) -> NSImage {
            NSImage(size: size, flipped: true) { _ in
                let bounds = NSRect(origin: .zero, size: size)
                let gradient = android
                    ? NSGradient(colorsAndLocations: (color(0x2F3134), 0), (color(0x1B1C1E), 0.45), (color(0x121314), 1))
                    : NSGradient(colorsAndLocations: (color(0x3A3A3C), 0), (color(0x1C1C1E), 0.4), (color(0x111113), 1))
                gradient?.draw(in: NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius), angle: android ? 70 : 55)
                // `simulator.css`'s inset shadows: a 4 point band, and the rim over its outer edge.
                let (rim, rimWidth, band) = android ? (color(0x5A5D63), 2.0, color(0x202124)) : (
                    color(0x48484A),
                    1.5,
                    color(0x1C1C1E)
                )
                for (stroke, width) in [(band, 4.0), (rim, rimWidth)] {
                    let inset = width / 2
                    let path = NSBezierPath(
                        roundedRect: bounds.insetBy(dx: inset, dy: inset),
                        xRadius: max(0, radius - inset),
                        yRadius: max(0, radius - inset)
                    )
                    path.lineWidth = width
                    stroke.setStroke()
                    path.stroke()
                }
                if let homeButton {
                    let ring = NSBezierPath(ovalIn: NSRect(
                        x: homeButton.center.x - homeButton.diameter / 2,
                        y: homeButton.center.y - homeButton.diameter / 2,
                        width: homeButton.diameter,
                        height: homeButton.diameter
                    ).insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    color(0x48484A).setStroke()
                    ring.stroke()
                }
                return true
            }
        }

        /// Lighter toward the outside, as `simulator.css` shades `[data-part="side-button"]`.
        private static func sideButton(_ size: NSSize, side: String) -> NSImage {
            let angle: CGFloat = switch side {
            case "left": 180
            case "top": -90
            default: 0
            }
            return NSImage(size: size, flipped: true) { rect in
                let radius = min(rect.width, rect.height) / 2
                NSGradient(starting: color(0x2C2C2E), ending: color(0x48484A))?
                    .draw(in: NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius), angle: angle)
                return true
            }
        }

        /// A notch: square top corners against the screen's edge, round bottom ones.
        private static func notch(_ rect: NSRect) -> NSBezierPath {
            let radius = 0.6 * rect.height
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - radius))
            path.appendArc(
                withCenter: NSPoint(x: rect.maxX - radius, y: rect.maxY - radius),
                radius: radius,
                startAngle: 0,
                endAngle: 90
            )
            path.line(to: NSPoint(x: rect.minX + radius, y: rect.maxY))
            path.appendArc(
                withCenter: NSPoint(x: rect.minX + radius, y: rect.maxY - radius),
                radius: radius,
                startAngle: 90,
                endAngle: 180
            )
            path.close()
            return path
        }
    }

    /// The device frame the server sends with the view (`Tuist.Sandboxes.DeviceFrame`): lengths are fractions of the
    /// screen's height in its native orientation, and a button's `start` and `length` percentages of the frame along
    /// its side.
    struct SimulatorFrame: Sendable {
        struct Cutout: Sendable {
            let kind: String
            let width: CGFloat
            let height: CGFloat
            let top: CGFloat
        }

        struct SideButton: Sendable {
            let side: String
            let start: Double
            let length: Double
        }

        let kind: String
        let screenWidth: Int
        let screenHeight: Int
        let bezelX: CGFloat
        let bezelY: CGFloat
        let radius: CGFloat
        let bodyRadius: CGFloat
        let homeButton: Bool
        let cutout: Cutout?
        let buttons: [SideButton]
    }

    /// The window's content: a material under the title bar, which the window's clear background leaves bare, and the
    /// device below it.
    final class TitlebarBackdropView: NSView {
        private let content: NSView
        private let bar = NSVisualEffectView()
        /// Space between the title bar and the device.
        private static let gap: CGFloat = 6

        init(content: NSView) {
            self.content = content
            super.init(frame: .zero)
            bar.material = .titlebar
            bar.blendingMode = .behindWindow
            bar.state = .active
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 14
            bar.layer?.cornerCurve = .continuous
            addSubview(bar)
            addSubview(content)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// The title bar and the gap under it.
        var titlebarHeight: CGFloat {
            guard let window else { return 32 + Self.gap }
            return window.frame.height - window.contentLayoutRect.height + Self.gap
        }

        override func layout() {
            super.layout()
            let bottom = bounds.height - titlebarHeight + Self.gap
            bar.frame = NSRect(x: 0, y: bottom, width: bounds.width, height: bounds.height - bottom)
            content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bottom - Self.gap))
        }
    }

    /// Turns its content about its center by `rotation` counterclockwise degrees, giving a sideways content the turned
    /// size. AppKit carries the turn into its views' coordinate conversions, so clicks land on the unturned screen.
    final class RotatingView: NSView {
        let content: NSView
        var rotation: CGFloat = 0 {
            didSet { needsLayout = true }
        }

        init(content: NSView) {
            self.content = content
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            addSubview(content)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            let size = abs(rotation) == 90 ? NSSize(width: bounds.height, height: bounds.width) : bounds.size
            content.frameCenterRotation = 0
            content.frame = NSRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            content.frameCenterRotation = rotation
        }
    }

    /// The device: its frame and side buttons, when there is a frame, with the screen inset and rounded, all scaling
    /// together with the window. Clicking a side button calls `onButton` with its chrome name, such as `power`. The
    /// chrome can arrive after the window opens (`apply(_:)`), with the server's frame.
    final class DeviceView: NSView {
        private(set) var chrome: DeviceChrome?
        let screen = SimulatorScreenView()
        var onButton: ((String) -> Void)?
        private let frameLayer = CALayer()
        private var buttonLayers: [CALayer] = []
        /// Above the screen, for a cutout; passes clicks through to it.
        private let overlay = PassthroughLayerView()
        private var factor: CGFloat = 1
        private var origin = CGPoint.zero

        init(chrome: DeviceChrome?) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            frameLayer.contentsGravity = .resize
            layer?.addSublayer(frameLayer)
            addSubview(screen)
            addSubview(overlay)
            apply(chrome)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        func apply(_ chrome: DeviceChrome?) {
            self.chrome = chrome
            buttonLayers.forEach { $0.removeFromSuperlayer() }
            buttonLayers = chrome?.buttons.map { button in
                let layer = CALayer()
                layer.contents = button.image
                layer.contentsGravity = .resize
                self.layer?.insertSublayer(layer, below: frameLayer)
                return layer
            } ?? []
            frameLayer.contents = chrome?.composite
            frameLayer.isHidden = chrome == nil
            overlay.layer?.contents = chrome?.overlay
            overlay.isHidden = chrome?.overlay == nil
            if chrome == nil { screen.layer?.cornerRadius = 0 }
            needsLayout = true
        }

        /// Presses a side button, or drags the window by its frame like Simulator.app.
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let button = chrome?.buttons.first(where: { scaled($0.rect).insetBy(dx: -4, dy: 0).contains(point) }) {
                onButton?(button.name)
            } else {
                window?.performDrag(with: event)
            }
        }

        private func scaled(_ rect: NSRect) -> NSRect {
            NSRect(
                x: origin.x + rect.minX * factor,
                y: origin.y + rect.minY * factor,
                width: rect.width * factor,
                height: rect.height * factor
            )
        }

        override func layout() {
            super.layout()
            guard let chrome else {
                screen.frame = bounds
                return
            }
            factor = min(bounds.width / chrome.size.width, bounds.height / chrome.size.height)
            origin = CGPoint(
                x: (bounds.width - chrome.size.width * factor) / 2,
                y: (bounds.height - chrome.size.height * factor) / 2
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            frameLayer.frame = scaled(chrome.compositeRect)
            for (layer, button) in zip(buttonLayers, chrome.buttons) {
                layer.frame = scaled(button.rect)
            }
            screen.frame = scaled(chrome.screen)
            screen.layer?.cornerRadius = chrome.cornerRadius * factor
            screen.layer?.masksToBounds = true
            overlay.frame = screen.frame
            CATransaction.commit()
        }
    }

    /// A layer-backed view that draws its layer's contents and lets clicks reach the view under it.
    final class PassthroughLayerView: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resize
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_: NSPoint) -> NSView? { nil }
    }
#endif
