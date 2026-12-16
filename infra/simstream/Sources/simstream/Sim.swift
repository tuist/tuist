import Darwin
import Foundation

func err(_ s: String) -> NSError { NSError(domain: "simstream", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }
func log(_ s: String) { fputs(s + "\n", stderr) }
func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

/// CoreSimulator and SimulatorKit, reached through the Objective-C runtime and never linked,
/// because their location changes between Xcode versions.
enum Sim {
    static func developerDir() -> String {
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
    static func device(udid: String, deviceSet: String?) -> NSObject? {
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

    static func lookupPort(_ device: NSObject, _ name: String) -> mach_port_t {
        typealias Fn = @convention(c) (AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> UInt32
        let sel = NSSelectorFromString("lookup:error:")
        return unsafeBitCast(device.method(for: sel), to: Fn.self)(device, sel, name as NSString, nil)
    }

    /// The main screen's size in pixels.
    static func screenPixels(_ device: NSObject) -> CGSize? {
        guard let type = device.value(forKey: "deviceType") as? NSObject,
              let size = (type.value(forKey: "mainScreenSize") as? NSValue)?.sizeValue
        else { return nil }
        return size
    }
}
