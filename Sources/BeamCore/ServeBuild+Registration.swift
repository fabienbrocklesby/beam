extension ServeBuild {
    /// Whether launchd's registration is for this build, from the build of
    /// the beam-serve that answered, if one did, and the build Beam last
    /// registered. No answer is either a registration pinned to a build
    /// launchd can no longer start, or a beam-serve not up yet, as at login
    /// or while launchd waits to start it again. Only the first needs
    /// registering again, which shows the user launchd's notification.
    public func isRegistered(answering running: ServeBuild?, lastRegistered: ServeBuild?) -> Bool {
        guard let running else { return lastRegistered == self }
        return running == self
    }
}
