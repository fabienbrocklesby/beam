import AppKit

// Beam > Remote Access…: one window, kept once opened.
extension AppDelegate {
    @objc func showRemoteAccess(_ sender: Any?) {
        remoteAccessWindow.showWindow(sender)
    }
}
