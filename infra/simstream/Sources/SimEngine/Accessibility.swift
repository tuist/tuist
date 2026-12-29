import CoreGraphics
import Foundation
import ObjectiveC

/// The simulator's accessibility tree, read from the host through `AXPTranslator` (private
/// AccessibilityPlatformTranslation). Outside Simulator.app the translator has no route to a
/// device, so we install a bridge-token delegate that sends each of its requests to the
/// device's `sendAccessibilityRequestAsync:` XPC channel. The recipe follows baguette
/// (Apache-2.0, `AXPTranslatorBridge.swift`) and idb (MIT, `FBSimulatorAccessibilityCommands`);
/// neither is linked. Frames come back in UIKit points of the portrait screen, like AXe's.
final class Accessibility {
    private let device: NSObject
    /// The translator client type sent with every request. 0 and 1 get VoiceOver's flattened
    /// tree (16 nodes for Settings); 2 and up get the automation tree AXe reads (133 nodes).
    /// 3 is Xcode's helper, which is what we are.
    static let clientType: UInt64 = 3
    /// Requests in flight at once. The device answers them one at a time, but keeping a level's
    /// requests queued there saves the host's turnaround between them.
    static let window = 64
    init(device: NSObject) { self.device = device }

    static let translator: NSObject? = {
        let path = "/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation"
        guard dlopen(path, RTLD_NOW | RTLD_GLOBAL) != nil,
              let cls = NSClassFromString("AXPTranslator") as? NSObject.Type,
              let t = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
        else { return nil }
        t.setValue(dispatcher, forKey: "bridgeTokenDelegate")
        return t
    }()

    static let dispatcher = TokenDispatcher()

    /// Attribute numbers (idb's `BridgeAXTranslatorAttribute`).
    enum Attr {
        static let frame = 21, children = 8, enabled = 27, id = 25, label = 33, role = 45,
                   roleDescription = 46, subrole = 51, value = 53, remote = 66
    }

    /// Everything `describe-ui` shows.
    static let full = [Attr.frame, Attr.children, Attr.enabled, Attr.id, Attr.label, Attr.role,
                       Attr.roleDescription, Attr.subrole, Attr.value, Attr.remote]
    /// What `find` matches and answers with.
    static let lean = [Attr.frame, Attr.children, Attr.enabled, Attr.id, Attr.label, Attr.role, Attr.remote]

    /// One element of a snapshot: its fields in AXe's shape, its translation object (to read it
    /// again without walking the tree) and its place in the tree.
    struct Node {
        var element: [String: Any]
        let object: NSObject
        let parent: Int?
        let depth: Int
        var children: [Int] = []
    }

    /// The frontmost app's elements in tree order (each parent before its children), read
    /// breadth first with each level's requests sent together. Empty when no app answers.
    func snapshot(_ dl: Deadline, attributes: [Int] = full, limit: Int = 3000) throws -> [Node] {
        guard Self.translator != nil, let objectClass = NSClassFromString("AXPTranslationObject") as? NSObject.Type else {
            throw EngineError("accessibility_unavailable", "AXPTranslator did not load")
        }
        let front = try fetch([objectClass.init()], type: 4, parameters: ["displayId": NSNumber(value: 0)], dl)[0]
        guard let root = front?.value(forKey: "resultData") as? NSObject, root.responds(to: NSSelectorFromString("pid")) else { return [] }
        let attrs = attributes.map { NSNumber(value: $0) }
        var nodes: [Node] = []
        var level: [(object: NSObject, parent: Int?)] = [(root, nil)]
        var depth = 0
        while !level.isEmpty, depth <= 60 {
            let answers = try fetch(level.map(\.object), type: 5, parameters: ["attributes": attrs], dl)
            var next: [(object: NSObject, parent: Int?)] = []
            for (i, item) in level.enumerated() {
                let values = Self.values(answers[i])
                let index = nodes.count
                nodes.append(Node(element: Self.element(values), object: item.object, parent: item.parent, depth: depth))
                if let p = item.parent { nodes[p].children.append(index) }
                for c in values[Attr.children] as? [NSObject] ?? [] where nodes.count + next.count < limit {
                    next.append((c, index))
                }
            }
            level = next
            depth += 1
        }
        return nodes
    }

    /// A snapshot in AXe's `describe-ui --minimal-keys` shape: an array holding the
    /// application node.
    static func tree(_ nodes: [Node]) -> [[String: Any]] {
        guard !nodes.isEmpty else { return [] }
        func build(_ i: Int) -> [String: Any] {
            var e = nodes[i].element
            e["children"] = nodes[i].children.map(build)
            return e
        }
        return [build(0)]
    }

    /// The current frame of one element read earlier, or nil when it is gone.
    func frame(of object: NSObject, _ dl: Deadline) throws -> CGRect? {
        let answer = try fetch([object], type: 5, parameters: ["attributes": [NSNumber(value: Attr.frame)]], dl)[0]
        return (Self.values(answer)[Attr.frame] as? NSValue)?.rectValue
    }

    private static let roles = ["", "Application", "Button", "CheckBox", "GenericElement", "Group", "Heading", "Image", "Link",
                                "RadioButton", "ScrollArea", "ScrollBar", "TabGroup", "Slider", "StaticText", "TextField", "WebArea",
                                "TextArea", "Splitter", "PopUpButton", "Sheet", "Grid"]
    private static let subroles = ["", "SearchField", "TabButton", "Switch", "MapArea", "SecureTextField", "MapItem"]

    private static func values(_ answer: NSObject?) -> [Int: Any] {
        var values: [Int: Any] = [:]
        if let d = answer?.value(forKey: "resultData") as? NSDictionary {
            for case let (k as NSNumber, v) in d { values[k.intValue] = v }
        }
        return values
    }

    private static func element(_ values: [Int: Any]) -> [String: Any] {
        func str(_ k: Int) -> Any { (values[k] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSNull() }
        let remote = (values[Attr.remote] as? NSNumber)?.boolValue ?? false
        let roleNumber = (values[Attr.role] as? NSNumber)?.intValue ?? 0
        let name = remote ? "Group" : (roles.indices.contains(roleNumber) && roleNumber > 0 ? roles[roleNumber] : "Unknown")
        let sub = (values[Attr.subrole] as? NSNumber)?.intValue
        let subName = sub.flatMap { subroles.indices.contains($0) && $0 > 0 ? subroles[$0] : nil }
        let f = (values[Attr.frame] as? NSValue)?.rectValue ?? .zero
        let value: Any = (values[Attr.value] as? String) ?? (values[Attr.value] as? NSNumber)?.stringValue ?? NSNull()
        return [
            "role": "AX\(name)",
            "type": name,
            "subrole": subName.map { "AX\($0)" } ?? NSNull(),
            "AXLabel": values[Attr.label] as? String ?? NSNull(), "AXUniqueId": str(Attr.id), "AXValue": value,
            "role_description": str(Attr.roleDescription),
            "enabled": (values[Attr.enabled] as? NSNumber)?.boolValue ?? true,
            "traits": [String](),
            "frame": ["x": f.origin.x, "y": f.origin.y, "width": f.size.width, "height": f.size.height],
        ]
    }

    /// Sends one translator request per object, at most `window` in flight, and returns the
    /// answers in order (nil where the device answered nothing).
    private func fetch(_ objects: [NSObject], type: UInt64, parameters: [String: Any], _ dl: Deadline) throws -> [NSObject?] {
        guard let cls = NSClassFromString("AXPTranslatorRequest") as? NSObject.Type,
              let meta = object_getClass(cls) else {
            throw EngineError("accessibility_unavailable", "no AXPTranslatorRequest")
        }
        let sel = NSSelectorFromString("requestWithTranslation:")
        typealias Make = @convention(c) (AnyClass, Selector, AnyObject) -> AnyObject?
        guard let imp = class_getMethodImplementation(meta, sel) else {
            throw EngineError("accessibility_unavailable", "could not build a request")
        }
        let make = unsafeBitCast(imp, to: Make.self)
        let lock = NSLock()
        var answers = [NSObject?](repeating: nil, count: objects.count)
        let slots = DispatchSemaphore(value: Self.window)
        let done = DispatchSemaphore(value: 0)
        var sent = 0
        for (i, object) in objects.enumerated() {
            guard try dl.wait(slots) else { break }
            guard let req = make(cls, sel, object) as? NSObject else {
                slots.signal(); throw EngineError("accessibility_unavailable", "could not build a request")
            }
            req.setValue(NSNumber(value: type), forKey: "requestType")
            req.setValue(NSNumber(value: Self.clientType), forKey: "clientType")
            req.setValue(parameters, forKey: "parameters")
            sent += 1
            TokenDispatcher.sendAsync(req, to: device) { reply in
                lock.lock(); answers[i] = reply as? NSObject; lock.unlock()
                slots.signal(); done.signal()
            }
        }
        for _ in 0..<sent {
            guard try dl.wait(done) else {
                throw EngineError("timeout", "the device did not answer an accessibility request")
            }
        }
        lock.lock(); defer { lock.unlock() }
        guard sent == objects.count else { throw EngineError("timeout", "accessibility read timed out") }
        return answers
    }
}

/// The translator's bridge-token delegate: hands it a block that sends a request to the device
/// registered for the token. AXPTranslator calls these through Objective-C dispatch.
final class TokenDispatcher: NSObject {
    private let lock = NSLock()
    private var routes: [String: (device: NSObject, deadline: Date)] = [:]

    func register(token: String, device: NSObject, deadline: Date) {
        lock.lock(); routes[token] = (device, deadline); lock.unlock()
    }

    func unregister(token: String) {
        lock.lock(); routes[token] = nil; lock.unlock()
    }

    @objc dynamic func accessibilityTranslationDelegateBridgeCallbackWithToken(_ token: NSString) -> Any {
        lock.lock(); let route = routes[token as String]; lock.unlock()
        let block: @convention(block) (AnyObject) -> AnyObject = { request in
            guard let route, route.deadline.timeIntervalSinceNow > 0 else { return Self.empty() }
            return Self.send(request, to: route.device, timeout: route.deadline.timeIntervalSinceNow) ?? Self.empty()
        }
        return block
    }

    @objc dynamic func accessibilityTranslationConvertPlatformFrameToSystem(_ rect: CGRect, withToken token: NSString) -> CGRect { rect }

    @objc dynamic func accessibilityTranslationRootParentWithToken(_ token: NSString) -> AnyObject? { nil }

    private static let replies = DispatchQueue(label: "ax.replies", attributes: .concurrent)

    /// Sends a request and calls `done` with the device's answer (nil when it has no channel).
    static func sendAsync(_ request: AnyObject, to device: NSObject, _ done: @escaping (AnyObject?) -> Void) {
        let sel = NSSelectorFromString("sendAccessibilityRequestAsync:completionQueue:completionHandler:")
        guard device.responds(to: sel) else { return done(nil) }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, DispatchQueue, Any) -> Void
        let block: @convention(block) (AnyObject?) -> Void = { done($0) }
        unsafeBitCast(device.method(for: sel), to: Fn.self)(device, sel, request, replies, block)
    }

    static func send(_ request: AnyObject, to device: NSObject, timeout: TimeInterval) -> AnyObject? {
        let sem = DispatchSemaphore(value: 0)
        final class Box { var value: AnyObject? }
        let box = Box()
        sendAsync(request, to: device) { box.value = $0; sem.signal() }
        return sem.wait(timeout: .now() + timeout) == .success ? box.value : nil
    }

    static func empty() -> AnyObject {
        if let cls = NSClassFromString("AXPTranslatorResponse") as? NSObject.Type,
           let r = cls.perform(NSSelectorFromString("emptyResponse"))?.takeUnretainedValue() {
            return r
        }
        return NSNull()
    }
}
