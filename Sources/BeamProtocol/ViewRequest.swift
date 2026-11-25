/// What a viewer sends as it connects, as JSON in a `view` frame: the session
/// it wants to see, and how.
///
/// A viewer is a client with no terminal of the session's size, a phone for
/// one: it is told the size and draws that. It attaches to a session that
/// runs and never starts one. Everything past the size may be missing, and a
/// key beamd does not know is skipped, so a viewer and a beamd of different
/// ages still understand each other.
public struct ViewRequest: Codable, Equatable, Sendable {
    public var pane: PaneID
    /// The viewer's own size, which the session takes when the viewer
    /// claims it, or is the first to attach to a session nobody owns.
    public var size: WindowSize
    /// The viewer's colours, which a program that asks is told while the
    /// viewer owns the size.
    public var colors: TerminalColors?
    /// The most rows of scrollback to send with the screen. Nil for all of
    /// it, which can be megabytes: a phone asks for what it will show.
    public var scrollback: Int?
    /// True for a viewer that only watches: nothing it sends is taken, and
    /// it never owns the size.
    public var observes: Bool?
    /// For a viewer coming back to a view it was cut off from: how many
    /// bytes of it the viewer holds, counting every frame it was sent
    /// whole, header and all. Whatever kept the view for it sends on from
    /// there, or starts the view again and counts on from the same number
    /// (`ResumeBuffer`). Nil for a viewer that holds nothing, which is
    /// replayed to. beamd keeps no view for anyone and does not read this:
    /// what stands between a viewer and beamd does.
    public var offset: UInt64?

    public init(
        pane: PaneID, size: WindowSize, colors: TerminalColors? = nil, scrollback: Int? = nil, observes: Bool? = nil,
        offset: UInt64? = nil
    ) {
        self.pane = pane
        self.size = size
        self.colors = colors
        self.scrollback = scrollback
        self.observes = observes
        self.offset = offset
    }
}
