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
