#if os(macOS)
    import AppKit
    import CoreMedia
    import Foundation
    import VideoToolbox

    /// A window that shows a cloud simulator's live view and sends it the mouse and keyboard, like Simulator.app.
    ///
    /// The view is simstream's WebSocket (`infra/simstream/README.md`): binary `[1 avcC | 2 key | 3 delta]` H.264
    /// frames in AVCC, which VideoToolbox decodes in hardware, and JSON input. A click is a touch,
    /// Option adds a second finger mirrored through the center, keys go as HID usages by their physical position,
    /// Cmd+V pastes this Mac's clipboard, Cmd+Shift+H presses Home, Cmd+L locks, and Cmd+W closes the window.
    @MainActor
    final class SimulatorWindow: NSObject, NSWindowDelegate { // swiftlint:disable:this type_body_length
        struct Endpoint: Sendable {
            let url: URL
            let accessToken: String
            let streamToken: String
        }

        /// Opens the view, shows it until the window closes, and throws what ended it otherwise.
        static func show(title: String, open: @escaping @Sendable () async throws -> Endpoint) async throws {
            let endpoint = try await open()
            try await MainActor.run {
                let app = NSApplication.shared
                app.setActivationPolicy(.regular)
                let viewer = SimulatorWindow(title: title, open: open)
                viewer.connect(endpoint)
                app.activate(ignoringOtherApps: true)
                app.run()
                if let failure = viewer.failure { throw failure }
            }
        }

        private let title: String
        private let open: @Sendable () async throws -> Endpoint
        private let window: NSWindow
        private let screen = SimulatorScreenView()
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

        private init(title: String, open: @escaping @Sendable () async throws -> Endpoint) {
            self.title = title
            self.open = open
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 390, height: 844),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            super.init()
            window.title = "\(title) (connecting)"
            window.contentView = screen
            window.delegate = self
            window.backgroundColor = .black
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(screen)
            screen.onTouch = { [weak self] point, phase, twoFingers in self?.touch(point, phase: phase, twoFingers: twoFingers) }
            screen.onKey = { [weak self] event, down in self?.key(event, down: down) }
            screen.onModifiers = { [weak self] event in self?.modifiers(event) }
            // The ports gateway closes idle WebSockets; frames only flow while the screen changes.
            pinger = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.socket?.sendPing { _ in } }
            }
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
            socket.resume()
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
            window.title = "\(title) (reconnecting)"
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
            let payload = data.dropFirst()
            switch type {
            case 1:
                guard let format = Self.formatDescription(avcC: payload) else { return }
                self.format = format
                startDecoder(format)
                resize(to: CMVideoFormatDescriptionGetDimensions(format))
            case 2, 3:
                if type == 2 { waitingForKeyFrame = false }
                guard !waitingForKeyFrame, let decoder, let format,
                      let sample = Self.sampleBuffer(payload, format: format)
                else { return }
                let screen = screen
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
                    Self.onMain { screen.show(image) }
                }
                if status != noErr { waitingForKeyFrame = true }
                if failedAttempts > 0 || window.title != title {
                    failedAttempts = 0
                    window.title = title
                }
            default:
                break
            }
        }

        /// Fits the window to the device's aspect ratio, 85% of the screen's height the first time.
        private func resize(to size: CMVideoDimensions) {
            guard size.width > 0, size.height > 0, size.width != dimensions?.width || size.height != dimensions?.height
            else { return }
            let first = dimensions == nil
            dimensions = size
            let aspect = CGFloat(size.width) / CGFloat(size.height)
            let height = first ? (window.screen ?? NSScreen.main).map { $0.visibleFrame.height * 0.85 } ?? 844
                : window.contentLayoutRect.height
            window.contentAspectRatio = NSSize(width: Int(size.width), height: Int(size.height))
            window.setContentSize(NSSize(width: (height * aspect).rounded(), height: height.rounded()))
            if first { window.center() }
        }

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

        private func touch(_ point: CGPoint, phase: Int, twoFingers: Bool) {
            var message: [String: Any] = ["t": "touch", "x": point.x, "y": point.y, "p": phase]
            if twoFingers {
                message["x2"] = 1 - point.x
                message["y2"] = 1 - point.y
            }
            send(message)
        }

        private func key(_ event: NSEvent, down: Bool) {
            if event.modifierFlags.contains(.command) {
                if down { shortcut(event) }
                return
            }
            guard !(down && event.isARepeat), let usage = Self.usages[event.keyCode] else { return }
            send(["t": "key", "u": usage, "d": down])
        }

        private func shortcut(_ event: NSEvent) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w", "q":
                window.close()
            case "v":
                if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { send(["t": "paste", "s": text]) }
            case "h" where event.modifierFlags.contains(.shift):
                button("home")
            case "l":
                button("lock")
            default:
                // Other shortcuts, such as Cmd+A or Cmd+Z, go to iOS as they are.
                guard let usage = Self.usages[event.keyCode] else { return }
                for (key, down) in [(Self.leftCommand, true), (usage, true), (usage, false), (Self.leftCommand, false)] {
                    send(["t": "key", "u": key, "d": down])
                }
            }
        }

        private func button(_ name: String) {
            send(["t": "button", "b": name, "d": true])
            send(["t": "button", "b": name, "d": false])
        }

        /// Shift, Option, Control and Caps Lock, by side. Command stays on this Mac for the shortcuts above.
        private func modifiers(_ event: NSEvent) {
            let flags: [UInt16: NSEvent.ModifierFlags] = [
                0x38: .shift, 0x3C: .shift, 0x3A: .option, 0x3D: .option, 0x3B: .control, 0x3E: .control,
            ]
            guard let usage = Self.usages[event.keyCode] else { return }
            if event.keyCode == 0x39 {
                send(["t": "key", "u": usage, "d": true])
                send(["t": "key", "u": usage, "d": false])
            } else if let flag = flags[event.keyCode] {
                send(["t": "key", "u": usage, "d": event.modifierFlags.contains(flag)])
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

        // MARK: NSWindowDelegate

        func windowWillClose(_: Notification) {
            closed = true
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
        private var current: CVImageBuffer?
        var onTouch: ((CGPoint, Int, Bool) -> Void)?
        var onKey: ((NSEvent, Bool) -> Void)?
        var onModifiers: ((NSEvent) -> Void)?

        init() {
            super.init(frame: .zero)
            display.contentsGravity = .resizeAspect
            display.backgroundColor = NSColor.black.cgColor
            layer = display
            wantsLayer = true
        }

        func show(_ image: CVImageBuffer) {
            guard let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.contents = surface
            CATransaction.commit()
            current = image
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { touch(event, phase: 0) }
        override func mouseDragged(with event: NSEvent) { touch(event, phase: 1) }
        override func mouseUp(with event: NSEvent) { touch(event, phase: 2) }
        override func keyDown(with event: NSEvent) { onKey?(event, true) }
        override func keyUp(with event: NSEvent) { onKey?(event, false) }
        override func flagsChanged(with event: NSEvent) { onModifiers?(event) }

        /// Keeps Cmd shortcuts from beeping or reaching a menu the app doesn't have.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.modifierFlags.contains(.command) else {
                return super.performKeyEquivalent(with: event)
            }
            onKey?(event, true)
            return true
        }

        private func touch(_ event: NSEvent, phase: Int) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let point = convert(event.locationInWindow, from: nil)
            let normalized = CGPoint(
                x: min(max(point.x / bounds.width, 0), 1),
                y: min(max(point.y / bounds.height, 0), 1)
            )
            onTouch?(normalized, phase, event.modifierFlags.contains(.option))
        }
    }
#endif
