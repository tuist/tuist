import Foundation
import SimEngine
import SimstreamCore
import XPC

/// The device's orientation through dtmotiond, the CoreDevice service behind Simulator's Rotate Left and Rotate
/// Right. It decodes a Swift enum, `OrientationRequest`, from the payload: `{"changeOrientation":{"_0":"portrait"}}`
/// sets one and `{"currentOrientation":{}}` only reads. Its reply holds `currentDeviceOrientation`: "portrait",
/// "landscapeLeft", "landscapeRight", "portraitUpsideDown", or "unknown" on a just-booted simulator.
///
/// A turn is set as the orientation it ends in: its relative `{"rotate":{"_0":"left"}}` answers with a new
/// orientation but leaves the interface as it was when the simulator started in "unknown" (Xcode 27.3).
///
/// The framebuffer keeps its portrait size and draws an app that turns with the device on its side, the way the
/// panel of a real iPhone does, so viewers turn the picture to match.
enum Orientation {
    static func rotate(_ device: NSObject, _ direction: Rotation) throws -> String {
        let target = direction.orientation(after: try current(device))
        let arg = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(arg, "_0", target)
        return try request(device, "changeOrientation", arg)
    }

    static func current(_ device: NSObject) throws -> String {
        try request(device, "currentOrientation", xpc_dictionary_create(nil, nil, 0))
    }

    private static func request(_ device: NSObject, _ kind: String, _ arg: xpc_object_t) throws -> String {
        let feature = "com.apple.coredevice.feature.remote.devicecontrol.orientation"
        let conn = try Sim.connect(device, service: feature) {}
        defer { xpc_connection_cancel(conn) }
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(payload, kind, arg)
        let m = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(m, "messageType", "OrientationRequest")
        xpc_dictionary_set_string(m, "featureIdentifier", feature)
        xpc_dictionary_set_value(m, "payload", payload)
        let reply = xpc_connection_send_message_with_reply_sync(conn, m)
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
              let found = xpc_dictionary_get_string(reply, "currentDeviceOrientation")
        else { throw err("dtmotiond did not answer") }
        return String(cString: found)
    }
}
