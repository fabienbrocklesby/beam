import BeamProtocol
import Foundation
import Testing

/// What a viewer says as it opens its connection. A viewer may be older or
/// newer than the beamd it reaches, so its request is JSON and everything
/// past the pane and the size may be missing.
struct ViewRequestTests {
    private let id = "6F1C2E0A-9B7D-4C3E-8A51-0D2B4E6F8A10"
    private let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
    private let colors = TerminalColors(
        foreground: TerminalColors.Color(red: 220, green: 221, blue: 222),
        background: TerminalColors.Color(red: 10, green: 11, blue: 12))

    private func pane() throws -> PaneID {
        PaneID(uuid: try #require(UUID(uuidString: id)))
    }

    private func decode(_ json: String) throws -> ViewRequest {
        try JSONDecoder().decode(ViewRequest.self, from: Data(json.utf8))
    }

    @Test func aRequestTravelsAsJSONInAViewFrame() throws {
        let requests = [
            ViewRequest(pane: try pane(), size: size),
            ViewRequest(pane: try pane(), size: size, colors: colors, scrollback: 500, observes: true),
            ViewRequest(pane: try pane(), size: size, scrollback: 0),
            ViewRequest(pane: try pane(), size: size, scrollback: 200, offset: 1_048_576),
        ]
        for request in requests {
            let frame = try DaemonFrame(.view, encoding: request)
            #expect(frame.kind == .view)
            #expect(try frame.decode(ViewRequest.self) == request)
        }
    }

    // Held to the JSON, so a viewer written against it keeps working.
    @Test func aRequestIsReadFromItsJSON() throws {
        let plain = #"{"pane":"\#(id)","size":{"columns":51,"rows":30,"width":408,"height":510}}"#
        #expect(try decode(plain) == ViewRequest(pane: try pane(), size: size))

        let full = """
            {"pane":"\(id)","size":{"columns":51,"rows":30,"width":408,"height":510},\
            "colors":{"foreground":{"red":220,"green":221,"blue":222},"background":{"red":10,"green":11,"blue":12}},\
            "scrollback":500,"observes":true}
            """
        #expect(
            try decode(full)
                == ViewRequest(pane: try pane(), size: size, colors: colors, scrollback: 500, observes: true))
    }

    // A viewer that was cut off says how much of the view it holds. The
    // count outlives any one view, so it is read to the last digit.
    @Test func aViewerComingBackSaysWhatItHolds() throws {
        let json = #"{"pane":"\#(id)","size":{"columns":51,"rows":30,"width":408,"height":510},"offset":"#
        #expect(try decode(json + "4096}") == ViewRequest(pane: try pane(), size: size, offset: 4096))
        #expect(try decode(json + "0}").offset == 0)
        #expect(try decode(json + "18446744073709551615}").offset == .max)
        #expect(try decode(json + "9007199254740993}").offset == 9_007_199_254_740_993)
        #expect(throws: (any Error).self) { try decode(json + "-1}") }
        #expect(throws: (any Error).self) { try decode(json + "1.5}") }
        #expect(throws: (any Error).self) { try decode(json + #""4096"}"#) }

        let frame = try DaemonFrame(.view, encoding: ViewRequest(pane: try pane(), size: size, offset: .max))
        #expect(try frame.decode(ViewRequest.self).offset == .max)
    }

    // beamd keeps no view for a viewer that left, and one from before this
    // was added reads the request as it always did.
    @Test func aBeamdFromBeforeOffsetsReadsTheRestOfTheRequest() throws {
        struct FirstRequest: Codable, Equatable {
            var pane: PaneID
            var size: WindowSize
            var colors: TerminalColors?
            var scrollback: Int?
            var observes: Bool?
        }
        let request = ViewRequest(pane: try pane(), size: size, scrollback: 200, observes: true, offset: 4096)
        let read = try JSONDecoder().decode(FirstRequest.self, from: try JSONEncoder().encode(request))
        #expect(read == FirstRequest(pane: try pane(), size: size, colors: nil, scrollback: 200, observes: true))
    }

    @Test func aRequestWithNothingOptionalHasNoOtherKeys() throws {
        let data = try JSONEncoder().encode(ViewRequest(pane: try pane(), size: size))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["pane", "size"])
    }

    // A viewer newer than this beamd may say more than it knows to read.
    @Test func whatALaterViewerAddsIsSkipped() throws {
        let json = #"{"pane":"\#(id)","size":{"columns":51,"rows":30,"width":408,"height":510},"follows":true}"#
        #expect(try decode(json) == ViewRequest(pane: try pane(), size: size))
    }

    @Test func aRequestWithoutAPaneOrASizeIsRefused() {
        #expect(throws: (any Error).self) { try decode(#"{"pane":"\#(id)"}"#) }
        #expect(throws: (any Error).self) {
            try decode(#"{"size":{"columns":51,"rows":30,"width":408,"height":510}}"#)
        }
    }

    // beam-attach and a viewer write these from their own code, so the
    // numbers never change.
    @Test func theKindsOfAViewHaveFixedNumbers() {
        #expect(DaemonFrame.Kind.view.rawValue == 6)
        #expect(DaemonFrame.Kind.claim.rawValue == 7)
        #expect(DaemonFrame.Kind.output.rawValue == 8)
        #expect(DaemonFrame.Kind.resized.rawValue == 9)
        #expect(DaemonFrame.Kind.ended.rawValue == 10)
    }

    // An older beamd closes a connection that opens with a kind it does not
    // know, so a view is opened only on a beamd that named it.
    @Test func aBeamdNamesViewsAsItNamesItsRequests() throws {
        let json = #"{"sessions":{"_0":[],"supports":["view"]}}"#
        let event = try JSONDecoder().decode(ControlEvent.self, from: Data(json.utf8))
        #expect(event == .sessions([], supports: [.view]))
    }
}
