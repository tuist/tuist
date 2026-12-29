import Foundation
@testable import SimstreamCore
import XCTest

final class InputMessageTests: XCTestCase {
    private func parse(_ json: String) throws -> InputMessage { try InputMessage.parse(Data(json.utf8)) }

    func test_touch_clampsPointsToTheScreenAndKeepsTheId() throws {
        let m = try parse(#"{"t":"touch","x":-0.2,"y":1.5,"p":1,"id":7}"#)
        XCTAssertEqual(m, InputMessage(input: .touch(x: 0, y: 1, second: nil, phase: .move), id: 7))
    }

    func test_touch_withBothSecondCoordinates_isTwoFinger() throws {
        let m = try parse(#"{"t":"touch","x":0.25,"y":0.5,"x2":0.75,"y2":0.5,"p":0}"#)
        XCTAssertEqual(m.input, .touch(x: 0.25, y: 0.5, second: (x: 0.75, y: 0.5), phase: .start))
    }

    func test_touch_rejectsHalfASecondFingerAnUnknownPhaseAndBooleans() {
        XCTAssertThrowsError(try parse(#"{"t":"touch","x":0.5,"y":0.5,"x2":0.7}"#)) {
            XCTAssertEqual($0 as? InputError, .missing("y2"))
        }
        XCTAssertThrowsError(try parse(#"{"t":"touch","x":0.5,"y":0.5,"p":3}"#)) {
            XCTAssertEqual($0 as? InputError, .invalid("p"))
        }
        XCTAssertThrowsError(try parse(#"{"t":"touch","x":true,"y":0.5}"#)) {
            XCTAssertEqual($0 as? InputError, .missing("x"))
        }
    }

    func test_keyButtonTextAndPaste() throws {
        XCTAssertEqual(try parse(#"{"t":"key","u":40,"d":false}"#).input, .key(usage: 40, down: false))
        XCTAssertEqual(try parse(#"{"t":"button","b":"lock"}"#).input, .button(.lock, down: true))
        XCTAssertEqual(try parse(#"{"t":"text","s":"Hi!"}"#).input, .text("Hi!"))
        XCTAssertEqual(try parse(#"{"t":"paste","s":"é"}"#).input, .paste("é"))
        XCTAssertThrowsError(try parse(#"{"t":"key","u":300}"#))
        XCTAssertThrowsError(try parse(#"{"t":"button","b":"volumeUp"}"#))
        XCTAssertThrowsError(try parse(#"{"t":"scroll"}"#)) { XCTAssertEqual($0 as? InputError, .unknownType("scroll")) }
        XCTAssertThrowsError(try parse("[1]")) { XCTAssertEqual($0 as? InputError, .notJSON) }
    }

    func test_deviceActionsAndLogs() throws {
        XCTAssertEqual(try parse(#"{"t":"shake"}"#).input, .shake)
        XCTAssertEqual(try parse(#"{"t":"appswitcher","id":3}"#), InputMessage(input: .appSwitcher, id: 3))
        XCTAssertEqual(try parse(#"{"t":"rotate","dir":"left"}"#).input, .rotate(.left))
        XCTAssertThrowsError(try parse(#"{"t":"rotate","dir":"up"}"#)) { XCTAssertEqual($0 as? InputError, .invalid("dir")) }
        XCTAssertEqual(try parse(#"{"t":"logs","app":"dev.tuist.App-1"}"#).input, .logs(app: "dev.tuist.App-1"))
        XCTAssertEqual(try parse(#"{"t":"logs","app":null}"#).input, .logs(app: nil))
        XCTAssertEqual(try parse(#"{"t":"logs"}"#).input, .logs(app: nil))
        for bad in [#""""#, #""a\" OR 1""#, #""a b""#, #""ç.app""#, "7"] {
            XCTAssertThrowsError(try parse(#"{"t":"logs","app":"# + bad + "}"), bad)
        }
    }

    func test_rotation_turnsLikeSimulatorAndTreatsUnknownAsPortrait() {
        XCTAssertEqual(Rotation.left.orientation(after: "portrait"), "landscapeLeft")
        XCTAssertEqual(Rotation.right.orientation(after: "portrait"), "landscapeRight")
        XCTAssertEqual(Rotation.right.orientation(after: "landscapeLeft"), "portrait")
        XCTAssertEqual(Rotation.left.orientation(after: "landscapeRight"), "portrait")
        XCTAssertEqual(Rotation.left.orientation(after: "landscapeLeft"), "portraitUpsideDown")
        XCTAssertEqual(Rotation.right.orientation(after: "unknown"), "landscapeRight")
    }

    func test_ack() {
        XCTAssertEqual(String(decoding: ackJSON(id: 3, ok: false, error: "x"), as: UTF8.self), #"{"ack":3,"error":"x","ok":false}"#)
    }
}

final class KeyMapTests: XCTestCase {
    func test_shiftedCharactersUseTheirBaseKey() {
        XCTAssertEqual(KeyMap.stroke(for: "a"), .init(usage: 0x04, shift: false))
        XCTAssertEqual(KeyMap.stroke(for: "Z"), .init(usage: 0x1D, shift: true))
        XCTAssertEqual(KeyMap.stroke(for: "1"), .init(usage: 0x1E, shift: false))
        XCTAssertEqual(KeyMap.stroke(for: "@"), .init(usage: 0x1F, shift: true))
        XCTAssertEqual(KeyMap.stroke(for: "0"), .init(usage: 0x27, shift: false))
        XCTAssertEqual(KeyMap.stroke(for: ")"), .init(usage: 0x27, shift: true))
        XCTAssertEqual(KeyMap.stroke(for: "?"), .init(usage: 0x38, shift: true))
        XCTAssertEqual(KeyMap.stroke(for: "\""), .init(usage: 0x34, shift: true))
    }

    func test_strokes_mapNewlinesAndStopAtTheFirstUnmappableCharacter() {
        XCTAssertEqual(try KeyMap.strokes(for: "a\r\nb").get().map(\.usage), [0x04, 0x28, 0x05])
        XCTAssertEqual(KeyMap.strokes(for: "café 🎉"), .failure(.init(character: "é")))
    }
}

final class AVCCTests: XCTestCase {
    func test_decoderConfiguration() {
        let sps = Data([0x67, 0x42, 0xC0, 0x1F, 0xAA])
        let pps = Data([0x68, 0xCE])
        XCTAssertEqual(
            AVCC.decoderConfiguration(sps: sps, pps: pps).map([UInt8].init),
            [0x01, 0x42, 0xC0, 0x1F, 0xFF, 0xE1, 0x00, 0x05, 0x67, 0x42, 0xC0, 0x1F, 0xAA, 0x01, 0x00, 0x02, 0x68, 0xCE]
        )
        XCTAssertEqual(AVCC.codecString(sps: sps), "avc1.42c01f")
        XCTAssertNil(AVCC.decoderConfiguration(sps: Data([0x67]), pps: pps))
    }
}

final class BatchTests: XCTestCase {
    private func parse(_ json: String) throws -> Batch {
        try Batch.parse(JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any])
    }

    func test_parsesOpsInOrderWithDefaults() throws {
        let b = try parse(#"{"id":3,"ops":[{"op":"tap","label":"Sign in"},{"op":"tap","x":10.5,"y":20},{"op":"swipe","x":1,"y":2,"end_x":3,"end_y":4},{"op":"settle"},{"op":"describe_ui"}]}"#)
        XCTAssertEqual(b, Batch(id: 3, ops: [
            .tapElement(label: "Sign in", id: nil, waitMs: 5000),
            .tapPoint(x: 10.5, y: 20),
            .swipe(x: 1, y: 2, endX: 3, endY: 4, durationMs: 300),
            .settle(quietMs: 300, timeoutMs: 3000),
            .describeUI,
        ]))
    }

    func test_waitsAreCapped() throws {
        let b = try parse(#"{"id":1,"ops":[{"op":"tap","id":"ok","wait_ms":999999},{"op":"settle","quiet_ms":-5,"timeout_ms":60000}]}"#)
        XCTAssertEqual(b.ops, [.tapElement(label: nil, id: "ok", waitMs: 30000), .settle(quietMs: 0, timeoutMs: 30000)])
    }

    func test_anInvalidOpNamesItsIndex() {
        XCTAssertThrowsError(try parse(#"{"id":1,"ops":[{"op":"type","text":"a"},{"op":"tap","x":-1,"y":2}]}"#)) {
            XCTAssertEqual(($0 as? BatchError)?.index, 1)
            XCTAssertEqual(($0 as? BatchError)?.code, "invalid_op")
        }
        XCTAssertThrowsError(try parse(#"{"id":1,"ops":[{"op":"button","button":"volume"}]}"#))
        XCTAssertThrowsError(try parse(#"{"id":1,"ops":[{"op":"key","key":256}]}"#))
        XCTAssertThrowsError(try parse(#"{"ops":[{"op":"describe_ui"}]}"#)) { XCTAssertEqual(($0 as? BatchError)?.index, nil) }
        XCTAssertThrowsError(try parse(#"{"id":1,"ops":[]}"#))
    }

    func test_replyCarriesTheFailedIndex() throws {
        let data = batchReplyJSON(id: 4, results: [["op": "tap"]], error: BatchError(code: "element_not_found", message: "x", index: 1), device: "U", ms: 12.34)
        let o = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(o["ok"] as? Bool, false)
        XCTAssertEqual((o["error"] as? [String: Any])?["index"] as? Int, 1)
        XCTAssertEqual(o["ms"] as? Double, 12.3)
    }
}

final class InputPacerTests: XCTestCase {
    func test_touch_keepsTheTimeTheViewerSentIt() throws {
        let m = try InputMessage.parse(Data(#"{"t":"touch","x":0.5,"y":0.5,"p":1,"ts":1234.5}"#.utf8))
        XCTAssertEqual(m.sentAt, 1234.5)
        XCTAssertNil(try InputMessage.parse(Data(#"{"t":"touch","x":0.5,"y":0.5,"p":1}"#.utf8)).sentAt)
    }

    /// A drag sends a move every 16 ms. The network holds one back 40 ms and hands it over together with the next,
    /// as TCP does after a stall; applied on arrival, the list would stand still for a frame and then jump two.
    func test_bunchedMoves_areAppliedAsEvenlyAsTheyWereSent() {
        var pacer = InputPacer()
        let sent = (0 ..< 40).map { Double($0) * 16 }
        // The viewer's clock is 5 s behind this Mac's and the path takes 20 ms; every 10th move is held up.
        var arrived: [Double] = []
        for (i, t) in sent.enumerated() {
            let onTime = t + 5000 + 20
            arrived.append(i % 10 == 5 ? onTime + 40 : max(onTime, arrived.last ?? 0))
        }
        // TCP keeps order: a move sent after a held one arrives no earlier than it.
        for i in 1 ..< arrived.count { arrived[i] = max(arrived[i], arrived[i - 1]) }
        let due = zip(sent, arrived).map { pacer.due(sentAt: $0, receivedAt: $1) }
        // Once the pacer has seen a stall, moves are spaced as sent, never applied before they arrive.
        for i in 16 ..< due.count {
            XCTAssertEqual(due[i] - due[i - 1], 16, accuracy: 3, "move \(i)")
            XCTAssertGreaterThanOrEqual(due[i], arrived[i])
        }
    }

    func test_aStallLongerThanTheCap_isAppliedLateInsteadOfDelayingEveryMove() {
        var pacer = InputPacer()
        for i in 0 ..< 20 { _ = pacer.due(sentAt: Double(i) * 16, receivedAt: Double(i) * 16 + 20) }
        let late = pacer.due(sentAt: 320, receivedAt: 320 + 20 + 500)
        XCTAssertEqual(late, 840, accuracy: 0.001)
        // Later moves are not held back by the stall's full 500 ms.
        XCTAssertLessThanOrEqual(pacer.due(sentAt: 1000, receivedAt: 1020), 1020 + InputPacer.maxDelay)
    }
}

final class DesktopInputTests: XCTestCase {
    private func parse(_ json: String) throws -> DesktopInputMessage { try DesktopInputMessage.parse(Data(json.utf8)) }

    func test_mouse_clampsPointsAndDefaultsToAMoveOfTheLeftButton() throws {
        XCTAssertEqual(try parse(#"{"t":"mouse","x":1.4,"y":-1,"id":3}"#),
                       DesktopInputMessage(input: .mouse(x: 1, y: 0, button: .left, phase: .move), id: 3))
        XCTAssertEqual(try parse(#"{"t":"mouse","x":0.25,"y":0.5,"p":0,"b":2}"#).input,
                       .mouse(x: 0.25, y: 0.5, button: .right, phase: .start))
        XCTAssertThrowsError(try parse(#"{"t":"mouse","x":0.5,"y":0.5,"b":3}"#)) { XCTAssertEqual($0 as? InputError, .invalid("b")) }
        XCTAssertThrowsError(try parse(#"{"t":"mouse","x":0.5,"y":0.5,"p":1.5}"#)) { XCTAssertEqual($0 as? InputError, .invalid("p")) }
    }

    func test_scroll_capsDeltasAndKeepsTheirSign() throws {
        XCTAssertEqual(try parse(#"{"t":"scroll","x":0.5,"y":0.5,"dy":-120,"dx":1e9}"#).input,
                       .scroll(x: 0.5, y: 0.5, dx: 10000, dy: -120))
        XCTAssertThrowsError(try parse(#"{"t":"scroll","dy":3}"#)) { XCTAssertEqual($0 as? InputError, .missing("x")) }
    }

    func test_keyAcceptsOnlyUsagesWithAMacKey_andTextAndPastePassThrough() throws {
        XCTAssertEqual(try parse(#"{"t":"key","u":227,"d":false}"#).input, .key(usage: 0xE3, down: false))
        XCTAssertThrowsError(try parse(#"{"t":"key","u":50}"#)) { XCTAssertEqual($0 as? InputError, .invalid("u")) }
        XCTAssertEqual(try parse(#"{"t":"text","s":"héllo 👋"}"#).input, .text("héllo 👋"))
        XCTAssertEqual(try parse(#"{"t":"paste","s":"x"}"#).input, .paste("x"))
        XCTAssertThrowsError(try parse(#"{"t":"touch","x":0,"y":0}"#)) { XCTAssertEqual($0 as? InputError, .unknownType("touch")) }
    }

    func test_keyCodesFollowTheANSILayout() {
        // Mac key codes are not in alphabetical order: A is 0, S is 1, Z is 6, Q is 12.
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x04), 0x00)
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x16), 0x01)
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x1D), 0x06)
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x14), 0x0C)
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x27), 0x1D) // 0
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x28), 0x24) // Return
        XCTAssertEqual(DesktopKeys.keyCode(usage: 0x50), 0x7B) // Left arrow
        XCTAssertEqual(DesktopKeys.modifier(usage: 0xE7), .command)
        XCTAssertNil(DesktopKeys.modifier(usage: 0x04))
    }

    func test_clickCounter_countsOnlyNearbyPressesOfOneButtonInTime() {
        var c = ClickCounter(interval: 500, radius: 4)
        XCTAssertEqual(c.press(x: 10, y: 10, time: 0, button: .left), 1)
        XCTAssertEqual(c.press(x: 12, y: 11, time: 300, button: .left), 2)
        XCTAssertEqual(c.press(x: 12, y: 11, time: 700, button: .left), 3)
        XCTAssertEqual(c.press(x: 12, y: 11, time: 1300, button: .left), 1) // too late
        XCTAssertEqual(c.press(x: 30, y: 11, time: 1400, button: .left), 1) // too far
        XCTAssertEqual(c.press(x: 30, y: 11, time: 1500, button: .right), 1) // another button
    }
}
