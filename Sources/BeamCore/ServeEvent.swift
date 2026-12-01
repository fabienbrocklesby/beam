import BeamProtocol

/// What beam-serve tells Beam on its socket, one per `control` frame.
public enum ServeEvent: Codable, Equatable, Sendable {
    case build(ServeBuild)
    /// `PairingOffer.text`, for the QR. Nil when beam-serve can pair
    /// nobody: its list of devices did not read, or it is not listening yet.
    case offer(String?)
    case devices(PairedDevices)
}
