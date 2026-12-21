import Darwin
import Foundation
import XPC

public func err(_ s: String) -> NSError { NSError(domain: "simstream", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }
public func log(_ s: String) { fputs(s + "\n", stderr) }
public func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

/// Blocks until `deadline` on `nowMs()`'s clock. On the rack's macOS VMs, sleeps and ordinary timers fire late:
/// `usleep` overslept 21 ms at the median and 81 ms at p90 (2026-12-20), a strict timer without leeway under 8 ms.
public func wait(untilMs deadline: Double) {
    let wait = deadline - nowMs()
    guard wait > 0 else { return }
    let done = DispatchSemaphore(value: 0)
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInteractive))
    timer.schedule(deadline: .now() + .microseconds(Int(wait * 1000)), leeway: .nanoseconds(0))
    timer.setEventHandler { done.signal() }
    timer.resume()
    done.wait()
    timer.cancel()
}

/// CoreSimulator and SimulatorKit, reached through the Objective-C runtime and never linked,
/// because their location changes between Xcode versions.
public enum Sim {
    public static func developerDir() -> String {
        if let d = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] { return d }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The booted device with `udid`, in `deviceSet` (a path) or the default set.
    public static func device(udid: String, deviceSet: String?) -> NSObject? {
        let dev = developerDir()
        for path in [
            "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
            "\(dev)/../SharedFrameworks/SimulatorKit.framework/SimulatorKit",
        ] { _ = dlopen(path, RTLD_NOW) }
        guard let ctxClass = NSClassFromString("SimServiceContext") as? NSObject.Type,
              let ctx = ctxClass.perform(NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"),
                                         with: dev, with: nil)?.takeUnretainedValue() as? NSObject
        else { return nil }
        let set: NSObject?
        if let deviceSet {
            set = ctx.perform(NSSelectorFromString("deviceSetWithPath:error:"), with: deviceSet, with: nil)?
                .takeUnretainedValue() as? NSObject
        } else {
            set = ctx.perform(NSSelectorFromString("defaultDeviceSetWithError:"), with: nil)?
                .takeUnretainedValue() as? NSObject
        }
        let devices = set?.value(forKey: "devices") as? [NSObject] ?? []
        return devices.first { ($0.value(forKey: "UDID") as? NSUUID)?.uuidString == udid }
    }

    public static func lookupPort(_ device: NSObject, _ name: String) -> mach_port_t {
        typealias Fn = @convention(c) (AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> UInt32
        let sel = NSSelectorFromString("lookup:error:")
        return unsafeBitCast(device.method(for: sel), to: Fn.self)(device, sel, name as NSString, nil)
    }

    /// A connection to one of the CoreDevice services inside the simulator, such as
    /// `com.apple.coredevice.feature.remote.hid.digitizer`, resumed with `onError` called
    /// when XPC reports it gone.
    public static func connect(_ device: NSObject, service: String, onError: @escaping () -> Void) throws -> xpc_connection_t {
        typealias EndpointFn = @convention(c) (mach_port_t, UInt64, UInt64) -> xpc_object_t?
        typealias ConnFn = @convention(c) (xpc_object_t) -> xpc_connection_t?
        typealias EnableFn = @convention(c) (xpc_connection_t) -> Void
        let h = dlopen(nil, RTLD_NOW)
        guard let e = dlsym(h, "xpc_endpoint_create_mach_port_4sim"),
              let c = dlsym(h, "xpc_connection_create_from_endpoint"),
              let s = dlsym(h, "xpc_connection_enable_sim2host_4sim")
        else { throw err("private XPC symbols missing") }
        let port = lookupPort(device, service)
        guard port != 0 else { throw err("\(service) not found") }
        guard let endpoint = unsafeBitCast(e, to: EndpointFn.self)(port, 0, 0),
              let conn = unsafeBitCast(c, to: ConnFn.self)(endpoint)
        else { throw err("XPC connection failed") }
        unsafeBitCast(s, to: EnableFn.self)(conn)
        xpc_connection_set_event_handler(conn) { ev in
            if xpc_get_type(ev) == XPC_TYPE_ERROR { onError() }
        }
        xpc_connection_resume(conn)
        return conn
    }

    /// The main screen's size in pixels.
    public static func screenPixels(_ device: NSObject) -> CGSize? {
        guard let type = device.value(forKey: "deviceType") as? NSObject,
              let size = (type.value(forKey: "mainScreenSize") as? NSValue)?.sizeValue
        else { return nil }
        return size
    }
}
