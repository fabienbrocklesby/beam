import BeamProtocol
import Foundation

/// A pairing code Beam is showing as a QR: when it runs out, and which
/// device paired with it. beam-serve tells Beam neither. It tells Beam the
/// devices each time they change, and stops hearing a code without a word.
public struct ShownOffer: Sendable {
    /// `PairingOffer.text`, for the QR.
    public let text: String
    /// When Beam asked for the code: no later than beam-serve made it, so
    /// the code runs out here no later than it does there.
    public let invited: Date
    /// The keys of the devices paired before the code went up.
    private let known: Set<Data>

    /// The code in `text`, asked for at `invited`. `devices` is the list as
    /// beam-serve gave it when the code went up: on Beam's one connection
    /// it tells a watcher the devices before it answers an invite.
    public init(text: String, invited: Date, devices: PairedDevices) {
        self.text = text
        self.invited = invited
        known = Set(devices.all.map(\.key.rawRepresentation))
    }

    public var expires: Date { invited.addingTimeInterval(PairingInvitation.lifetime) }

    /// The device in `devices` that was not paired when the code went up,
    /// which can only have paired with it. A device that was, seen again or
    /// renamed, did not.
    public func pairedDevice(in devices: PairedDevices) -> PairedDevice? {
        devices.all.first { !known.contains($0.key.rawRepresentation) }
    }
}
