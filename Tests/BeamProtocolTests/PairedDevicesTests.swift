import BeamProtocol
import CryptoKit
import Foundation
import Testing

private let keyDigits = String(repeating: "07", count: 32)

private let recordsThatAreNone: [String] = [
    #"{"name":"Phone","added":0,"lastSeen":60}"#, #"{"key":"0707","name":"Phone","added":0,"lastSeen":60}"#,
    #"{"key":"\#(keyDigits)07","name":"Phone","added":0,"lastSeen":60}"#,
    #"{"key":"\#(String(repeating: "0g", count: 32))","name":"Phone","added":0,"lastSeen":60}"#,
    #"{"key":7,"name":"Phone","added":0,"lastSeen":60}"#, #"{"key":"\#(keyDigits)","added":0,"lastSeen":60}"#,
    #"{"key":"\#(keyDigits)","name":"Sam's\nPhone","added":0,"lastSeen":60}"#,
    #"{"key":"\#(keyDigits)","name":"Phone","lastSeen":60}"#, #"{"key":"\#(keyDigits)","name":"Phone","added":0}"#,
]

/// The devices a host has paired with: what it keeps of each, and the list
/// it writes down.
struct PairedDevicesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let phone = NoiseHandshake.PrivateKey().publicKey
    private let tablet = NoiseHandshake.PrivateKey().publicKey

    private func device(
        _ key: NoiseHandshake.PublicKey, _ name: String, after seconds: TimeInterval = 0
    ) -> PairedDevice {
        let date = start.addingTimeInterval(seconds)
        return PairedDevice(key: key, name: DeviceName(name), added: date, lastSeen: date)
    }

    private func devices(_ json: String) throws -> PairedDevices {
        try JSONDecoder().decode(PairedDevices.self, from: Data(json.utf8))
    }

    @Test func aDeviceIsFoundByItsKey() {
        var devices = PairedDevices()
        #expect(devices.all.isEmpty)
        #expect(devices[phone] == nil)
        devices.add(device(phone, "Phone"))
        #expect(devices[phone] == device(phone, "Phone"))
        #expect(devices[tablet] == nil)
        // The same key made again from its bytes, as a handshake hands it
        // over.
        let again = try? NoiseHandshake.PublicKey(rawRepresentation: phone.rawRepresentation)
        #expect(again.flatMap { devices[$0] } == device(phone, "Phone"))
    }

    @Test func devicesAreKeptInTheOrderTheyPaired() {
        var devices = PairedDevices()
        devices.add(device(phone, "Phone"))
        devices.add(device(tablet, "Tablet", after: 60))
        #expect(devices.all == [device(phone, "Phone"), device(tablet, "Tablet", after: 60)])
    }

    // One key is one device: what is added for a key the list holds takes
    // that device's place.
    @Test func addingADeviceAgainPutsItInItsOwnPlace() {
        var devices = PairedDevices()
        devices.add(device(phone, "Phone"))
        devices.add(device(tablet, "Tablet"))
        var renamed = device(phone, "Sam's Phone")
        renamed.lastSeen = start.addingTimeInterval(3600)
        devices.add(renamed)
        #expect(devices.all == [renamed, device(tablet, "Tablet")])
        #expect(devices[phone]?.name == DeviceName("Sam's Phone"))
    }

    @Test func aRevokedDeviceIsForgotten() {
        var devices = PairedDevices()
        devices.add(device(phone, "Phone"))
        devices.add(device(tablet, "Tablet"))
        #expect(devices.revoke(phone) == device(phone, "Phone"))
        #expect(devices[phone] == nil)
        #expect(devices.all == [device(tablet, "Tablet")])
        #expect(devices.revoke(phone) == nil)
        #expect(devices.all == [device(tablet, "Tablet")])
    }

    @Test func twoRecordsAreTheSameOnlyIfAllOfEachIs() {
        let record = device(phone, "Phone")
        #expect(record == device(phone, "Phone"))
        #expect(record != device(tablet, "Phone"))
        #expect(record != device(phone, "Tablet"))
        #expect(record != device(phone, "Phone", after: 1))
        var seen = record
        seen.lastSeen = start.addingTimeInterval(1)
        #expect(record != seen)
    }

    @Test func theListIsReadBackAsItWasWritten() throws {
        var devices = PairedDevices()
        devices.add(device(phone, "Sam's Phone"))
        devices.add(device(tablet, "Büro 🖥", after: 0.125))
        let data = try JSONEncoder().encode(devices)
        #expect(try JSONDecoder().decode(PairedDevices.self, from: data) == devices)
        let none = try JSONEncoder().encode(PairedDevices())
        #expect(try JSONDecoder().decode(PairedDevices.self, from: none).all.isEmpty)
    }

    // The file a host wrote before an update is the one it reads after it,
    // so the list is held to its JSON.
    @Test func theListIsReadFromItsJSON() throws {
        let read = try devices(#"{"devices":[{"key":"\#(keyDigits)","name":"Phone","added":0,"lastSeen":60}]}"#)
        let key = try NoiseHandshake.PublicKey(rawRepresentation: [UInt8](repeating: 7, count: 32))
        let record = PairedDevice(
            key: key, name: DeviceName("Phone"), added: Date(timeIntervalSinceReferenceDate: 0),
            lastSeen: Date(timeIntervalSinceReferenceDate: 60))
        #expect(read.all == [record])

        let written = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(read))
        let fields = try #require((written as? [String: [[String: Any]]])?["devices"]?.first)
        #expect(Set(fields.keys) == ["key", "name", "added", "lastSeen"])
        #expect(fields["key"] as? String == keyDigits)
        #expect(fields["name"] as? String == "Phone")
    }

    @Test func whatANewerHostWroteDownIsSkipped() throws {
        let json = """
            {"devices":[{"key":"\(keyDigits)","name":"Phone","added":0,"lastSeen":60,"push":"token"}],"version":2}
            """
        #expect(try devices(json).all.count == 1)
    }

    @Test(arguments: recordsThatAreNone)
    func aRecordThatCannotBeReadIsNotGuessedAt(_ record: String) {
        #expect(throws: (any Error).self) { try devices(#"{"devices":[\#(record)]}"#) }
    }

    // A file is only as careful as whoever last wrote it. Revoking must
    // leave no record that still lets the key in.
    @Test func revokingAKeyRemovesEveryRecordOfIt() throws {
        let record = #"{"key":"\#(keyDigits)","name":"Phone","added":0,"lastSeen":60}"#
        var read = try devices(#"{"devices":[\#(record),\#(record)]}"#)
        let key = try NoiseHandshake.PublicKey(rawRepresentation: [UInt8](repeating: 7, count: 32))
        #expect(read.all.count == 2)
        #expect(read.revoke(key) != nil)
        #expect(read.all.isEmpty)
        #expect(read[key] == nil)
    }
}
