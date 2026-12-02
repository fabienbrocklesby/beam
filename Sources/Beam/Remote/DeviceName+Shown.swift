import BeamProtocol

// A device's name as the Remote Access window shows it.
extension DeviceName {
    /// The name, or words that stand for one when the device gave none.
    var shown: String { rawValue.isEmpty ? "Unnamed Device" : rawValue }
}
