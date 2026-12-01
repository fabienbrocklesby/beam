import BeamProtocol
import Testing

@testable import BeamServe

struct HostAddressesTests {
    @Test func theLANComesFirstThenTailscaleAndNothingADeviceCouldNotDial() {
        let hosts = [
            "fe80::1", "fd7a:115c:a1e0::5", "127.0.0.1", "100.101.102.103", "169.254.10.20", "192.168.1.20",
            "fd00::7", "2404:4400:1::9", "10.0.0.4", "8.8.4.4", "100.200.1.1",
        ]
        let offered = HostAddresses.offered(hosts, port: 52_011).map(\.description)
        #expect(
            offered == [
                "192.168.1.20:52011", "10.0.0.4:52011", "100.101.102.103:52011", "8.8.4.4:52011",
                "100.200.1.1:52011", "[fd7a:115c:a1e0::5]:52011",
            ])
    }

    @Test func eachIsOfferedOnceAndNoMoreThanADeviceTakes() {
        let hosts = (1...12).map { "192.168.1.\($0)" } + ["192.168.1.1"]
        let offered = HostAddresses.offered(hosts, port: 52_011)
        #expect(offered.count == PairingOffer.maximumAddresses)
        #expect(Set(offered).count == offered.count)
    }

    /// Only that the Mac's own interfaces read: what they are depends on the
    /// machine.
    @Test func thisMacsAddressesAreNeverLoopback() {
        #expect(!HostAddresses.current(port: 52_011).contains { $0.host == "127.0.0.1" || $0.host == "::1" })
    }
}
