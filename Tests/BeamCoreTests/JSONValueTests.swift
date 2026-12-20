import BeamCore
import Foundation
import Testing

struct JSONValueTests {
    private func decode(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func encode(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test func everyKindOfValueIsRead() throws {
        let json = #"{"id":7,"ratio":0.5,"name":"ask","on":true,"off":false,"none":null,"list":[1,"two",[]],"meta":{}}"#
        let value: JSONValue = [
            "id": 7, "ratio": .double(0.5), "name": "ask", "on": true, "off": false, "none": .null,
            "list": [1, "two", []], "meta": [:],
        ]
        #expect(try decode(json) == value)
    }

    // A request's ID goes back as the client wrote it: 7 is not 7.0, and
    // true is not 1.
    @Test func numbersAndBooleansKeepTheirKind() throws {
        #expect(try decode("7") == .int(7))
        #expect(try decode("7.25") == .double(7.25))
        #expect(try decode("true") == .bool(true))
        #expect(try decode("1") != .bool(true))
        #expect(try encode(.int(7)) == "7")
        #expect(try encode(.bool(true)) == "true")
    }

    @Test func whatIsWrittenIsReadBack() throws {
        let value: JSONValue = ["text": "Line one\nline \"two\" / three", "count": 3, "items": [.null, false]]
        #expect(try decode(try encode(value)) == value)
        #expect(try encode(value) == #"{"count":3,"items":[null,false],"text":"Line one\nline \"two\" / three"}"#)
    }

    @Test func membersAreReadByKeyAndKind() throws {
        let value = try decode(#"{"name":"ask","arguments":{"timeout":30,"wait":false,"rows":2.0}}"#)
        #expect(value["name"]?.string == "ask")
        #expect(value["arguments"]?["timeout"]?.int == 30)
        #expect(value["arguments"]?["rows"]?.int == 2)
        #expect(value["arguments"]?["wait"]?.bool == false)
        #expect(value["arguments"]?["wait"]?.int == nil)
        #expect(value["missing"] == nil)
        #expect(value["name"]?["anything"] == nil)
    }
}
