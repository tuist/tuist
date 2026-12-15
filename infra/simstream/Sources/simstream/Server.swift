import Foundation
import Network

/// One WebSocket per viewer on 127.0.0.1. Server → client binary messages are
/// `[type][payload]`: 1 avcC config, 2 key frame, 3 delta frame (AVCC). Client → server text
/// messages are JSON input: {"t":"touch","x":0.5,"y":0.6,"p":0|1|2,"x2":..,"y2":..,"id":7},
/// {"t":"key","u":4,"d":true}, {"t":"button","b":"home","d":true}. Messages with an "id" get
/// {"ack":7,"ok":true} once dtuhidd has taken the event.
final class Server {
    private let queue = DispatchQueue(label: "net", qos: .userInteractive)
    private let listener: NWListener
    private var clients: [ObjectIdentifier: Viewer] = [:]
    private let input: (Data, @escaping (Data) -> Void) -> Void
    var onViewerJoined: (() -> Void)?

    private final class Viewer {
        let conn: NWConnection
        var pending = 0
        var needsKey = true
        init(_ conn: NWConnection) { self.conn = conn }
    }

    init(port: UInt16, token: String, input: @escaping (Data, @escaping (Data) -> Void) -> Void) throws {
        self.input = input
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 1 << 20
        // Programs send "Authorization: Bearer <token>"; browsers can't set headers on a
        // WebSocket, so they offer the subprotocol "token.<token>" instead.
        ws.setClientRequestHandler(queue) { subprotocols, headers in
            let bearer = headers.contains { $0.name.lowercased() == "authorization" && $0.value == "Bearer \(token)" }
            let proto = subprotocols.first { $0 == "token.\(token)" }
            return NWProtocolWebSocket.Response(status: bearer || proto != nil ? .accept : .reject, subprotocol: proto)
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.stateUpdateHandler = { state in
            if case .failed(let e) = state { log("[net] listener failed: \(e)"); exit(1) }
            if case .ready = state { log("[net] listening on 127.0.0.1:\(port)") }
        }
        listener.start(queue: queue)
    }

    private func accept(_ conn: NWConnection) {
        let v = Viewer(conn)
        let id = ObjectIdentifier(v)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.clients[id] = v
                log("[net] viewer joined (\(self?.clients.count ?? 0))")
                self?.onViewerJoined?()
                self?.receive(v)
            case .failed, .cancelled:
                self?.clients[id] = nil
            default: break
            }
        }
        conn.start(queue: queue)
    }

    private func receive(_ v: Viewer) {
        v.conn.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { v.conn.cancel(); return }
            if let data, !data.isEmpty {
                self.input(data) { reply in self.queue.async { self.send(v, reply, binary: false) } }
            }
            self.receive(v)
        }
    }

    private func send(_ v: Viewer, _ data: Data, binary: Bool, done: (() -> Void)? = nil) {
        let meta = NWProtocolWebSocket.Metadata(opcode: binary ? .binary : .text)
        let ctx = NWConnection.ContentContext(identifier: "m", metadata: [meta])
        v.conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in done?() })
    }

    /// Sends a frame to every viewer. A viewer with more than three frames unsent skips
    /// delta frames until the next key frame, so a slow link drops frames instead of lagging.
    /// Returns true when some viewer needs a key frame.
    func broadcast(config: Data?, currentConfig: Data, frame: Data, isKey: Bool) -> Bool {
        var wantKey = false
        queue.sync {
            for v in clients.values {
                if v.needsKey && !isKey { wantKey = true; continue }
                if !isKey && v.pending > 3 { v.needsKey = true; wantKey = true; continue }
                if v.needsKey || config != nil {
                    send(v, Data([1]) + (config ?? currentConfig), binary: true)
                }
                v.needsKey = false
                v.pending += 1
                send(v, Data([isKey ? 2 : 3]) + frame, binary: true) { v.pending -= 1 }
            }
        }
        return wantKey
    }

    var viewerCount: Int { queue.sync { clients.count } }
}
