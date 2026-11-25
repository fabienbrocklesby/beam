import Foundation

/// Whom a host lets onto a channel: the devices it has paired with, and
/// whoever says the code it is showing.
///
/// A hello is judged twice, because a hello proves which key sealed it and
/// not that the key's holder is there now: it can be a copy of an old one
/// (see `NoiseHandshake`). `admit` judges it as it arrives and decides only
/// whether the host answers. `confirm` judges it again once the first
/// message on its channel has opened, which a copy's sender can never bring
/// about, and only then does anything the hello asked for happen: the code
/// is spent, the device is added, renamed, or marked as seen.
///
/// So a copy of a pairing hello is answered and pairs nobody, the code stays
/// good for the device it was shown to, and between the two judgements
/// everything can still change: the code can run out or go to another
/// device, and a device can be revoked.
public struct DeviceAccess: Sendable {
    public enum Refusal: Error, Equatable {
        /// Not a device this host has paired with, and it said no code.
        case unpaired
        /// Not a device this host has paired with, and the code it said is
        /// not the one on show, or is good no longer.
        case code
    }

    /// A hello the host has decided to answer, kept for `confirm`. Only
    /// `admit` makes one.
    public struct Admission: Sendable {
        /// The key the hello proved.
        public let key: NoiseHandshake.PublicKey
        let hello: ClientHello
    }

    /// The paired devices, for whoever keeps the list to show, revoke from
    /// and write down. A device revoked here is refused from then on, at
    /// either judgement.
    public var devices: PairedDevices
    /// The code on show, if one is.
    public private(set) var invitation: PairingInvitation?

    public init(devices: PairedDevices = PairedDevices()) {
        self.devices = devices
    }

    /// Starts showing a new code. The one before it, if any, is good no
    /// longer: a host shows one QR at a time.
    @discardableResult
    public mutating func invite(now: Date) -> PairingInvitation {
        let invitation = PairingInvitation(now: now)
        self.invitation = invitation
        return invitation
    }

    /// Takes the code off show, as when the QR is closed.
    public mutating func withdraw() {
        invitation = nil
    }

    /// Whether to answer `hello`, which proved `key`. A device the host has
    /// paired with is answered whatever else it says. Any other must say the
    /// code on show, and a wrong one is a guess counted against it.
    public mutating func admit(
        _ hello: ClientHello, from key: NoiseHandshake.PublicKey, now: Date
    ) throws(Refusal) -> Admission {
        if devices[key] == nil {
            guard let code = hello.code else { throw .unpaired }
            guard invitation?.take(code, now: now) == true else { throw .code }
        }
        return Admission(key: key, hello: hello)
    }

    /// The first message on `admission`'s channel has opened, so its device
    /// is there now. Judged afresh, as things stand at `now`, and what its
    /// hello asked for is done: the device is paired or marked as seen, and
    /// is given the name it said. Returns the device as it is now kept.
    public mutating func confirm(_ admission: Admission, now: Date) throws(Refusal) -> PairedDevice {
        let hello = admission.hello
        let saidTheCode = hello.code.map { invitation?.isMet(by: $0, now: now) == true } ?? false
        var device: PairedDevice
        if let known = devices[admission.key] {
            device = known
            device.lastSeen = now
        } else {
            guard hello.code != nil else { throw .unpaired }
            guard saidTheCode else { throw .code }
            device = PairedDevice(key: admission.key, name: DeviceName(""), added: now, lastSeen: now)
        }
        if let name = hello.name {
            device.name = name
        }
        // Spent by whoever said it, a device the host knew included: the
        // QR it scanned again has done its work.
        if saidTheCode {
            invitation = nil
        }
        devices.add(device)
        return device
    }
}
