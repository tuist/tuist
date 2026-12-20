import CoreVideo
import Foundation
import IOSurface

@objc protocol FramebufferDescriptor {
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func registerScreenCallbacks(
        uuid: UUID,
        callbackQueue: DispatchQueue,
        frameCallback: @convention(block) @escaping () -> Void,
        surfacesChangedCallback: @convention(block) @escaping () -> Void,
        propertiesChangedCallback: @convention(block) @escaping () -> Void
    )
}

/// Reads the simulator's framebuffer IOSurface whenever SimulatorKit reports a new frame,
/// with no copy: the surface is wrapped as a CVPixelBuffer and handed to the encoder.
public final class Capture {
    public let queue = DispatchQueue(label: "capture", qos: .userInteractive)
    private let device: NSObject
    private var descriptors: [NSObject] = []
    private var surface: IOSurface?
    private var lastSeed: UInt32 = 0
    private var lastEmit = 0.0
    private var timer: DispatchSourceTimer?
    /// Sends the screen again 20 ms after a change (see `grab`). Strict: an ordinary timer on the rack's VMs fired up
    /// to 130 ms late, which showed the end of a scroll that much late.
    private var flush: DispatchSourceTimer?
    private var flushAfter = 0.0
    public var onFrame: ((CVPixelBuffer, _ changed: Bool) -> Void)?

    public init(device: NSObject) { self.device = device }

    /// Finds the display's framebuffer port without asking for frame callbacks, which is all a
    /// screenshot or a settle check needs. `start()` calls it too.
    public func attach() throws {
        guard descriptors.isEmpty else { return }
        guard let io = device.perform(NSSelectorFromString("io"))?.takeUnretainedValue() as? NSObject else {
            throw err("device has no IO client")
        }
        io.perform(NSSelectorFromString("updateIOPorts"))
        let ports = io.value(forKey: "deviceIOPorts") as? [NSObject] ?? []
        let surfSel = NSSelectorFromString("framebufferSurface")
        for port in ports {
            guard let pid = port.perform(NSSelectorFromString("portIdentifier"))?.takeUnretainedValue(),
                  "\(pid)" == "com.apple.framebuffer.display",
                  let desc = port.perform(NSSelectorFromString("descriptor"))?.takeUnretainedValue() as? NSObject,
                  desc.responds(to: surfSel)
            else { continue }
            descriptors.append(desc)
        }
        guard !descriptors.isEmpty else { throw err("no framebuffer display") }
    }

    public func start() throws {
        try attach()
        for desc in descriptors {
            let frame: @convention(block) () -> Void = { [weak self] in self?.grab(force: false) }
            let changed: @convention(block) () -> Void = { [weak self] in self?.surface = nil; self?.grab(force: true) }
            let props: @convention(block) () -> Void = {}
            (desc as AnyObject).registerScreenCallbacks(uuid: UUID(), callbackQueue: queue, frameCallback: frame,
                                                        surfacesChangedCallback: changed, propertiesChangedCallback: props)
        }
        // VideoToolbox holds a frame until the next one arrives, so an idle screen still gets
        // a frame every 100 ms; that pushes the last change out at most 100 ms late.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self, nowMs() - self.lastEmit >= 95 else { return }
            self.grab(force: true)
        }
        t.resume()
        timer = t
        let f = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        f.setEventHandler { [weak self] in
            guard let self, self.lastEmit == self.flushAfter else { return }
            self.grab(force: true)
        }
        f.resume()
        flush = f
        queue.async { self.grab(force: true) }
    }

    /// The display's surface at the device's native size; Xcode 27 can also expose a large
    /// presentation surface while Device Hub resizes, which must not be encoded.
    public func currentSurface() -> IOSurface? {
        if let surface { return surface }
        let expected = Sim.screenPixels(device)
        var best: IOSurface?
        for desc in descriptors {
            guard let obj = desc.perform(NSSelectorFromString("framebufferSurface"))?.takeUnretainedValue() else { continue }
            let s = unsafeBitCast(obj, to: IOSurface.self)
            let w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s)
            if let expected, (w == Int(expected.width) && h == Int(expected.height)) || (w == Int(expected.height) && h == Int(expected.width)) {
                best = s
                break
            }
            if best == nil || w * h > IOSurfaceGetWidth(best!) * IOSurfaceGetHeight(best!), w < 5000 { best = s }
        }
        surface = best
        return best
    }

    private func grab(force: Bool) {
        guard let s = currentSurface() else { return }
        let seed = IOSurfaceGetSeed(s)
        let changed = seed != lastSeed
        guard changed || force else { return }
        lastSeed = seed
        var unmanaged: Unmanaged<CVPixelBuffer>?
        guard CVPixelBufferCreateWithIOSurface(nil, s, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &unmanaged) == kCVReturnSuccess,
              let pb = unmanaged?.takeRetainedValue()
        else { return }
        let emitted = nowMs()
        lastEmit = emitted
        onFrame?(pb, changed)
        // VideoToolbox holds a frame until the next one arrives, so the last frame of a scroll or an
        // animation would wait for the 100 ms refresh below. Sending the screen again 20 ms after a
        // change, unless another frame came first, pushes it out without encoding an idle screen.
        if changed {
            flushAfter = emitted
            flush?.schedule(deadline: .now() + .milliseconds(20), repeating: .never, leeway: .nanoseconds(0))
        }
    }

    public var size: (Int, Int)? {
        queue.sync { currentSurface().map { (IOSurfaceGetWidth($0), IOSurfaceGetHeight($0)) } }
    }
}
