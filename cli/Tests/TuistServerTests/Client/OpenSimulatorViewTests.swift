import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

import TestCoverageAttribution
@testable import TuistServer

/// The view response's own operation type, not only `SimulatorView`, must accept the device frame the server sends.
@Suite(.coverageAttribution)
struct OpenSimulatorViewTests {
    @Test
    func decodes_a_view_with_a_device_frame() async throws {
        let client = Client(
            serverURL: URL(string: "https://test.tuist.dev")!,
            transport: StubTransport(body: """
            {"url":"https://view.ports.tuist.run/","access_token":"access","stream_token":"stream",
             "websocket_url":"wss://view.ports.tuist.run/","dashboard_url":"https://tuist.dev/tuist/simulators/1",
             "simulator_id":"c8094b8c-02bd-490e-806d-2db6f6e02da4",
             "frame":{"kind":"pixel","radius":0.05,"screen_width":1080,"screen_height":2400,"bezel_x":0.026,
                      "bezel_y":0.034,"body_radius":0.076,"home_button":false,
                      "cutout":{"kind":"hole","width":0.021,"height":0.021,"top":0.018},
                      "buttons":[{"side":"right","start":25,"length":7},{"side":"right","start":35,"length":14}]}}
            """)
        )

        let view = try await client.openSimulatorView(.init(
            path: .init(account_handle: "tuist", simulator_id: "c8094b8c-02bd-490e-806d-2db6f6e02da4"),
            query: .init(frame: true)
        )).ok.body.json

        let frame = try #require(view.frame)
        #expect(frame.kind == "pixel")
        #expect(frame.cutout?.kind == "hole")
        #expect(frame.buttons.map(\.start) == [25, 35])
    }
}

private struct StubTransport: ClientTransport {
    let body: String

    func send(
        _: HTTPRequest,
        body _: HTTPBody?,
        baseURL _: URL,
        operationID _: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(body))
    }
}
