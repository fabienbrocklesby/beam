import AppKit

// Beam > Remote Access, on or off, until it has a window of its own.
extension AppDelegate: NSMenuItemValidation {
    @objc func toggleRemoteAccess(_ sender: Any?) {
        remoteAccess.set(on: !remoteAccess.isOn)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleRemoteAccess(_:)) {
            menuItem.state = remoteAccess.isOn ? .on : .off
        }
        return true
    }
}
