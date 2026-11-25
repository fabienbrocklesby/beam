import BeamProtocol

/// Who decides a session's size, and which of its clients may be shown it.
///
/// A pty has one size and a session may have several clients of different
/// sizes: a pane on the Mac, a phone. One of them owns the size, and it
/// changes hands only when a client claims it. It is never taken from what a
/// client sends: a pane's focus report looks like typing.
///
/// A viewer draws the pty's size whatever its own is, so it is always live. A
/// surface is a real terminal with a size of its own: fed output laid out for
/// another size it loses wrapped lines and answers queries with the wrong
/// geometry. So a surface is live only while its grid is the pty's, and held
/// otherwise: sent nothing, its input dropped, and owed the screen again once
/// the sizes meet.
public struct SizeOwnership<Client: Hashable & Sendable>: Sendable {
    public enum Kind: Sendable {
        /// A terminal of its own on the other end, as beam-attach has.
        case surface
        /// A client that is told the pty's size and draws that.
        case viewer
        /// A viewer that only watches: shown the session as a viewer is,
        /// and never the owner of its size.
        case observer
    }

    /// What the session does after a client came, went, resized or claimed.
    public struct Effect: Equatable, Sendable {
        /// The pty and the session's terminal take this size, and every
        /// viewer is told, in order with the output.
        public var resize: WindowSize?
        /// Clients owed the screen: a viewer that has just attached, and
        /// each surface that has just become live.
        public var replay: [Client]
        /// The owner or the size changed, which every control connection hears.
        public var announce: Bool

        public init(resize: WindowSize? = nil, replay: [Client] = [], announce: Bool = false) {
            self.resize = resize
            self.replay = replay
            self.announce = announce
        }
    }

    private struct Member: Sendable {
        var client: Client
        var kind: Kind
        /// The client's own size, which the pty takes when it claims.
        var size: WindowSize
        var isLive: Bool
    }

    /// The pty's size.
    public private(set) var size: WindowSize
    /// Nobody, until a client attaches and after the owner leaves. The size
    /// then stays as it is: a phone drops its connection each time it
    /// locks, and falling back to another client would resize the session,
    /// and redraw whatever runs in it, on every lock.
    public private(set) var owner: Client?
    /// In the order they attached.
    private var members: [Member] = []

    /// A session started at `size`, with nobody attached.
    public init(size: WindowSize) {
        self.size = size
    }

    /// Whether `client` is sent output and has its input taken.
    public func isLive(_ client: Client) -> Bool {
        members.first { $0.client == client }?.isLive ?? false
    }

    /// Whether a terminal that can answer the session's queries is attached.
    /// When none is, the session's own terminal answers.
    public var hasLiveSurface: Bool {
        members.contains { $0.kind == .surface && $0.isLive }
    }

    /// The first client of a session nobody owns takes its size, as a
    /// session's only pane always has, unless it only observes.
    public mutating func attach(_ client: Client, as kind: Kind, size: WindowSize) -> Effect {
        members.removeAll { $0.client == client }
        members.append(Member(client: client, kind: kind, size: size, isLive: false))
        guard owner == nil, kind != .observer else { return settle() }
        owner = client
        return settle(resizingTo: size, announce: true)
    }

    /// `client`'s own size changed.
    public mutating func resize(_ client: Client, to size: WindowSize) -> Effect {
        guard let index = members.firstIndex(where: { $0.client == client }) else { return Effect() }
        members[index].size = size
        return client == owner ? settle(resizingTo: size, announce: false) : settle()
    }

    /// `client` takes the size: the pty becomes its size.
    public mutating func claim(_ client: Client) -> Effect {
        guard client != owner, let member = members.first(where: { $0.client == client }), member.kind != .observer
        else { return Effect() }
        owner = client
        return settle(resizingTo: member.size, announce: true)
    }

    public mutating func detach(_ client: Client) -> Effect {
        guard members.contains(where: { $0.client == client }) else { return Effect() }
        members.removeAll { $0.client == client }
        guard client == owner else { return Effect() }
        owner = nil
        return Effect(announce: true)
    }

    /// Moves the pty to `target`, if given and different, then works out
    /// who is live now and who has just become so.
    private mutating func settle(resizingTo target: WindowSize? = nil, announce: Bool = false) -> Effect {
        var effect = Effect(announce: announce)
        if let target, target != size {
            size = target
            effect.resize = target
            effect.announce = true
        }
        for index in members.indices {
            let member = members[index]
            let fits = member.kind != .surface || (member.size.columns == size.columns && member.size.rows == size.rows)
            if fits, !member.isLive { effect.replay.append(member.client) }
            members[index].isLive = fits
        }
        return effect
    }
}
