import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import SimEngine
import SimstreamCore

// `simstream display`: a live view of the Mac's own main display. ScreenCaptureKit captures it
// at its native pixels, the same hardware H.264 encoder and WebSocket server as a simulator's
// view carry it, and mouse, scroll and keyboard input comes back as CGEvents. See README.md.

/// Captures the main display. ScreenCaptureKit sends a frame only when the screen changed, so
/// an idle desktop encodes nothing. The capture restarts when the display's size changes, as
/// it does when a sandbox switches to its HiDPI mode after boot.
final class DisplayCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "capture", qos: .userInteractive)
    private let fps: Int
    private var stream: SCStream?
    private(set) var size: (width: Int, height: Int)?
    private var lastFrame: CVPixelBuffer?
    private var lastEmit = 0.0
    /// (pixel buffer, whether the screen changed since the last call)
    var onFrame: ((CVPixelBuffer, Bool) -> Void)?
    var onStopped: ((Error) -> Void)?

    /// Sends the screen again 20 ms after a change (see `emit`). Strict, as the simulator
    /// capture's: an ordinary timer on the rack's VMs fired up to 130 ms late.
    private var flush: DispatchSourceTimer?
    private var flushAfter = 0.0

    init(fps: Int) {
        self.fps = fps
        super.init()
        let f = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        f.setEventHandler { [weak self] in
            guard let self, self.lastEmit == self.flushAfter, let pb = self.lastFrame else { return }
            self.emit(pb, changed: false)
        }
        f.resume()
        flush = f
    }

    /// The main display's size in pixels, as the capture would see it now.
    static func currentPixelSize() -> (Int, Int) {
        let id = CGMainDisplayID()
        guard let mode = CGDisplayCopyDisplayMode(id) else { return (CGDisplayPixelsWide(id), CGDisplayPixelsHigh(id)) }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else {
            throw err("no display to capture")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        config.width = Int((Double(display.width) * scale).rounded()) & ~1
        config.height = Int((Double(display.height) * scale).rounded()) & ~1
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 5
        // The viewer's own pointer stands in for the Mac's, so it moves without the stream's delay.
        config.showsCursor = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        queue.sync { size = (config.width, config.height) }
        log("[display] capturing \(display.width)x\(display.height) points at \(config.width)x\(config.height)")
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("[display] capture stopped: \(error.localizedDescription)")
        onStopped?(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pb = CMSampleBufferGetImageBuffer(sample) else { return }
        // Idle, blank and suspended reports carry no new picture.
        if let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) != .complete {
            return
        }
        emit(pb, changed: true)
    }

    /// Encodes the last picture again, for a viewer that just joined of an idle screen.
    func repeatLast() {
        queue.async { if let pb = self.lastFrame { self.emit(pb, changed: false) } }
    }

    private func emit(_ pb: CVPixelBuffer, changed: Bool) {
        lastFrame = pb
        let emitted = nowMs()
        lastEmit = emitted
        onFrame?(pb, changed)
        // VideoToolbox holds a frame until the next one arrives, so the last frame of a scroll
        // would wait for the next change. Sending it again 20 ms later, unless another frame
        // came first, pushes it out, as the simulator view does.
        if changed {
            flushAfter = emitted
            flush?.schedule(deadline: .now() + .milliseconds(20), repeating: .never, leeway: .nanoseconds(0))
        }
    }
}

/// Posts a viewer's input as the Mac's own mouse and keyboard. It needs the Accessibility
/// approval (`CGPreflightPostEventAccess`), which the runner image grants to the commands'
/// shell; without it macOS drops the events silently.
final class DesktopInputSender {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var modifiers: DesktopKeys.Modifiers = []
    private var pressed: MouseButton?
    private var clicks = ClickCounter(interval: NSEvent.doubleClickInterval * 1000)
    private var clickState: Int64 = 1

    private var flags: CGEventFlags {
        var f: CGEventFlags = []
        if modifiers.contains(.control) { f.insert(.maskControl) }
        if modifiers.contains(.shift) { f.insert(.maskShift) }
        if modifiers.contains(.option) { f.insert(.maskAlternate) }
        if modifiers.contains(.command) { f.insert(.maskCommand) }
        return f
    }

    /// The main display's point at (`x`, `y`) from 0 to 1.
    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let b = CGDisplayBounds(CGMainDisplayID())
        // The last pixel row and column, not one past them.
        return CGPoint(x: b.minX + min(x * b.width, b.width - 1), y: b.minY + min(y * b.height, b.height - 1))
    }

    /// Every event carries exactly the viewer's modifiers, plus what a Mac keyboard adds to
    /// navigation and function keys. Flags taken from the source's state instead left the
    /// Mac typing nothing after End until the next click (2026-12-21).
    private func post(_ event: CGEvent?, keyCode: UInt16? = nil) throws {
        guard let event else { throw err("could not create the event") }
        event.flags = flags.union(keyCode.map(DesktopInputSender.keyFlags) ?? [])
        event.post(tap: .cghidEventTap)
    }

    private static func keyFlags(_ code: UInt16) -> CGEventFlags {
        switch code {
        case 0x7B ... 0x7E: [.maskSecondaryFn, .maskNumericPad] // Arrows.
        case 0x60 ... 0x6F, 0x73 ... 0x7A: .maskSecondaryFn // F1-F12, Home, End, Page Up/Down, Forward Delete.
        default: []
        }
    }

    func send(_ input: DesktopInput) throws {
        switch input {
        case let .mouse(x, y, button, phase):
            try mouse(point(x, y), button: button, phase: phase)
        case let .scroll(x, y, dx, dy):
            let at = point(x, y)
            if pressed == nil { try post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)) }
            // The protocol's deltas are the browser's (positive dy scrolls down); a wheel's are
            // the other way round.
            let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                            wheel1: Int32(-dy.rounded()), wheel2: Int32(-dx.rounded()), wheel3: 0)
            e?.location = at
            try post(e)
        case let .key(usage, down):
            guard let code = DesktopKeys.keyCode(usage: usage) else { throw err("unknown key \(usage)") }
            if let m = DesktopKeys.modifier(usage: usage) {
                if down { modifiers.insert(m) } else { modifiers.remove(m) }
            }
            try post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down), keyCode: code)
        case let .text(text):
            try type(text)
        case let .paste(text):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else { throw err("could not set the pasteboard") }
            let held = modifiers
            modifiers = [.command]
            defer { modifiers = held }
            // Command down, V (kVK_ANSI_V), command up, as a keyboard sends them.
            try post(CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true))
            try post(CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true))
            try post(CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false))
            modifiers = []
            try post(CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false))
        }
    }

    private func mouse(_ at: CGPoint, button: MouseButton, phase: TouchPhase) throws {
        let cg: CGMouseButton = button == .left ? .left : button == .right ? .right : .center
        let (downType, upType): (CGEventType, CGEventType) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle: (.otherMouseDown, .otherMouseUp)
        }
        switch phase {
        case .start:
            clickState = Int64(clicks.press(x: at.x, y: at.y, time: nowMs(), button: button))
            pressed = button
            let e = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: at, mouseButton: cg)
            e?.setIntegerValueField(.mouseEventClickState, value: clickState)
            try post(e)
        case .move:
            if let held = pressed {
                let heldCG: CGMouseButton = held == .left ? .left : held == .right ? .right : .center
                let type: CGEventType = held == .left ? .leftMouseDragged : held == .right ? .rightMouseDragged : .otherMouseDragged
                try post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: heldCG))
            } else {
                try post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left))
            }
        case .end:
            pressed = nil
            let e = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: at, mouseButton: cg)
            e?.setIntegerValueField(.mouseEventClickState, value: clickState)
            try post(e)
        }
    }

    /// Types `text` as Unicode keyboard events, which reach the focused field whatever the
    /// keyboard layout, 20 UTF-16 units at a time (the most one event carries).
    private func type(_ text: String) throws {
        let units = Array(text.utf16)
        let held = modifiers
        modifiers = []
        defer { modifiers = held }
        var i = 0
        while i < units.count {
            var end = min(i + 20, units.count)
            // Never split a surrogate pair.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            var chunk = Array(units[i ..< end])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                try post(e)
            }
            i = end
            // Apps that read events off their queue one at a time drop characters sent faster.
            usleep(2000)
        }
    }
}

/// Runs `simstream display`; never returns.
func runDisplay(opts: [String: String]) -> Never {
    let port = UInt16(opts["port"] ?? "3290") ?? 3290
    let token = ProcessInfo.processInfo.environment["SIMSTREAM_TOKEN"] ?? opts["token"] ?? UUID().uuidString
    let idleExit = Double(opts["idle-exit"] ?? "0") ?? 0
    let fps = Int(opts["fps"] ?? "60") ?? 60
    let bitrate = Double(opts["bitrate"] ?? "16") ?? 16

    // A window server connection for the pasteboard and the capture; the process shows no Dock icon.
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)

    let canPost = CGPreflightPostEventAccess()
    if !canPost { log("[display] no Accessibility approval: input will be dropped") }

    let sender = DesktopInputSender()
    let inputQueue = DispatchQueue(label: "input", qos: .userInteractive)
    let server: Server
    do {
        server = try Server(port: port, token: token) { data, _, reply in
            inputQueue.async {
                let message: DesktopInputMessage
                do { message = try DesktopInputMessage.parse(data) } catch {
                    log("[input] rejected: \(error)")
                    return
                }
                do {
                    try sender.send(message.input)
                    if let id = message.id { reply(ackJSON(id: id, ok: true)) }
                } catch {
                    log("[input] \(error.localizedDescription)")
                    if let id = message.id { reply(ackJSON(id: id, ok: false, error: error.localizedDescription)) }
                }
            }
        }
    } catch {
        log("[net] \(error.localizedDescription)")
        exit(1)
    }

    let capture = DisplayCapture(fps: fps)
    var encoder: Encoder?
    var encodedSize = (0, 0)
    capture.onFrame = { pb, _ in
        let size = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
        if size != encodedSize {
            encoder?.invalidate()
            encodedSize = size
            do {
                let e = try Encoder(width: size.0, height: size.1, fps: fps, bitrateMbps: bitrate)
                e.onPacket = { config, frame, isKey, time in
                    if server.broadcast(config: config, currentConfig: e.currentConfig, frame: frame, isKey: isKey, time: time) {
                        e.forceKeyFrame = true
                        capture.repeatLast()
                    }
                }
                encoder = e
                log("[display] \(size.0)x\(size.1) → H.264 @\(fps) fps, \(bitrate) Mbit/s")
            } catch {
                log("[enc] \(error.localizedDescription)")
                encoder = nil
            }
        }
        if server.viewerCount > 0 { encoder?.encode(pb) }
    }
    capture.onStopped = { _ in exit(1) }
    server.onViewerJoined = { _ in
        capture.queue.async { encoder?.forceKeyFrame = true }
        capture.repeatLast()
    }

    let started = DispatchSemaphore(value: 0)
    var startError: Error?
    Task {
        do { try await capture.start() } catch { startError = error }
        started.signal()
    }
    started.wait()
    if let startError {
        log("[display] \(startError.localizedDescription)")
        exit(1)
    }

    let watch = DispatchSource.makeTimerSource(queue: .main)
    watch.schedule(deadline: .now() + 1, repeating: 1)
    var lastViewer = nowMs()
    var restarting = false
    watch.setEventHandler {
        if server.viewerCount > 0 { lastViewer = nowMs() }
        if idleExit > 0, nowMs() - lastViewer > idleExit * 1000 {
            log("[display] no viewer for \(Int(idleExit)) s; exiting")
            exit(0)
        }
        // The display changed mode (a sandbox switches to HiDPI after boot): capture it anew.
        guard !restarting, let size = capture.queue.sync(execute: { capture.size }) else { return }
        let now = DisplayCapture.currentPixelSize()
        guard now.0 & ~1 != size.width || now.1 & ~1 != size.height else { return }
        restarting = true
        log("[display] display is now \(now.0)x\(now.1); restarting the capture")
        Task {
            await capture.stop()
            do { try await capture.start() } catch {
                log("[display] \(error.localizedDescription)")
                exit(1)
            }
            DispatchQueue.main.async { restarting = false }
        }
    }
    watch.resume()

    let (w, h) = capture.queue.sync { capture.size ?? (0, 0) }
    print("{\"port\":\(port),\"token\":\"\(token)\",\"width\":\(w),\"height\":\(h),\"input\":\(canPost)}")
    fflush(stdout)
    dispatchMain()
}
