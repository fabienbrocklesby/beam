import BeamCore
import BeamProtocol
import Foundation
import Testing

/// The QR in Beam's Remote Access window, which beam-serve tells nothing of
/// but the devices.
struct ShownOfferTests {
    let invited = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func device(_ name: String, added: Date) -> PairedDevice {
        PairedDevice(key: NoiseHandshake.PrivateKey().publicKey, name: DeviceName(name), added: added, lastSeen: added)
    }

    @Test func runsOutALifetimeAfterBeamAskedForIt() {
        let offer = ShownOffer(text: "beam://pair?", invited: invited, devices: PairedDevices())
        #expect(offer.expires == invited.addingTimeInterval(PairingInvitation.lifetime))
    }

    @Test func theDeviceThatPairedIsTheOneNotThereWhenItWentUp() {
        var devices = PairedDevices()
        devices.add(device("Old Phone", added: invited.addingTimeInterval(-100)))
        let offer = ShownOffer(text: "beam://pair?", invited: invited, devices: devices)
        #expect(offer.pairedDevice(in: devices) == nil)

        let new = device("New Phone", added: invited.addingTimeInterval(20))
        devices.add(new)
        #expect(offer.pairedDevice(in: devices) == new)
    }

    /// A paired device that connects is seen, and may have a new name: it
    /// did not pair with the code on show.
    @Test func aDeviceSeenAgainOrRenamedDidNotPair() {
        var old = device("Old Phone", added: invited.addingTimeInterval(-100))
        var devices = PairedDevices()
        devices.add(old)
        let offer = ShownOffer(text: "beam://pair?", invited: invited, devices: devices)

        old.lastSeen = invited.addingTimeInterval(30)
        old.name = DeviceName("Renamed Phone")
        devices.add(old)
        #expect(offer.pairedDevice(in: devices) == nil)
    }
}
