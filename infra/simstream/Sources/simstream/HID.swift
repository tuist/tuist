import Darwin
import Foundation
import XPC

/// Input through dtuhidd, Xcode 27's simulator HID service. AXe uses the same service, so the
/// two share one input path instead of shadowing each other as legacy Indigo HID does.
final class DTUHID {
    private let conn: xpc_connection_t
    /// Set when XPC reports the connection gone, for example after the simulator rebooted
    /// dtuhidd; the next input opens a new connection.
    private(set) var dead = false

    /// Opens a connection and waits until dtuhidd answers. The first connection to a headless
    /// simulator starts dtuhidd, which can take longer than one barrier, so it retries.
    static func connect(device: NSObject, attempts: Int = 5) throws -> DTUHID {
        var last: Error = err("dtuhidd did not answer")
        for _ in 0..<attempts {
            do {
                let hid = try DTUHID(device: device)
                if hid.barrier(timeout: 2) { return hid }
                hid.cancel()
            } catch { last = error }
            usleep(300_000)
        }
        throw last
    }

    private init(device: NSObject) throws {
        typealias EndpointFn = @convention(c) (mach_port_t, UInt64, UInt64) -> xpc_object_t?
        typealias ConnFn = @convention(c) (xpc_object_t) -> xpc_connection_t?
        typealias EnableFn = @convention(c) (xpc_connection_t) -> Void
        let h = dlopen(nil, RTLD_NOW)
        guard let e = dlsym(h, "xpc_endpoint_create_mach_port_4sim"),
              let c = dlsym(h, "xpc_connection_create_from_endpoint"),
              let s = dlsym(h, "xpc_connection_enable_sim2host_4sim")
        else { throw err("private XPC symbols missing") }
        let port = Sim.lookupPort(device, "com.apple.coredevice.feature.remote.hid.digitizer")
        guard port != 0 else { throw err("digitizer service not found") }
        guard let endpoint = unsafeBitCast(e, to: EndpointFn.self)(port, 0, 0),
              let conn = unsafeBitCast(c, to: ConnFn.self)(endpoint)
        else { throw err("XPC connection failed") }
        unsafeBitCast(s, to: EnableFn.self)(conn)
        self.conn = conn
        xpc_connection_set_event_handler(conn) { [weak self] ev in
            if xpc_get_type(ev) == XPC_TYPE_ERROR { log("[hid] connection error"); self?.dead = true }
        }
        xpc_connection_resume(conn)
    }

    func cancel() { dead = true; xpc_connection_cancel(conn) }

    /// Calls back once dtuhidd has processed everything sent before.
    func barrier(_ done: @escaping (Bool) -> Void) {
        let req = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_bool(req, "isBarrier", true)
        xpc_connection_send_message_with_reply(conn, req, .global()) { reply in
            done(xpc_get_type(reply) == XPC_TYPE_DICTIONARY)
        }
    }

    func barrier(timeout: TimeInterval) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        barrier { ok = $0; sem.signal() }
        return sem.wait(timeout: .now() + timeout) == .success && ok
    }

    private func send(_ type: String, feature: String, _ payload: xpc_object_t) {
        let m = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(m, "messageType", type)
        xpc_dictionary_set_string(m, "featureIdentifier", "com.apple.coredevice.feature.remote.hid.\(feature)")
        xpc_dictionary_set_value(m, "payload", payload)
        xpc_connection_send_message(conn, m)
    }

    /// phase: 0 start, 1 move, 2 end. Points are 0...1 from the panel's top left.
    /// A second point makes a two-finger touch (pinch, rotate).
    func touch(_ x: Double, _ y: Double, x2: Double? = nil, y2: Double? = nil, phase: UInt64) {
        func point(_ x: Double, _ y: Double) -> xpc_object_t {
            let pt = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_double(pt, "x", x)
            xpc_dictionary_set_double(pt, "y", y)
            return pt
        }
        let p = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(p, "pointOne", point(x, y))
        if let x2, let y2 { xpc_dictionary_set_value(p, "pointTwo", point(x2, y2)) }
        xpc_dictionary_set_uint64(p, "eventType", phase)
        xpc_dictionary_set_uint64(p, "edge", 0)
        xpc_dictionary_set_uint64(p, "target", 0)
        send("IndigoDigitizerEvent", feature: "digitizer", p)
    }

    /// usage is a HID keyboard usage (page 0x07).
    func key(_ usage: UInt64, down: Bool) {
        let p = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(p, "usageCode", usage)
        xpc_dictionary_set_uint64(p, "state", down ? 1 : 2)
        send("IndigoKeyboardButtonEvent", feature: "keyboard", p)
    }

    /// Home is consumer page 0x0C usage 0x40, the side button 0x0C/0x30.
    func button(page: UInt64, usage: UInt64, down: Bool) {
        let p = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(p, "usagePage", page)
        xpc_dictionary_set_uint64(p, "usageCode", usage)
        xpc_dictionary_set_uint64(p, "state", down ? 1 : 2)
        send("IndigoButtonEvent", feature: "button", p)
    }
}
