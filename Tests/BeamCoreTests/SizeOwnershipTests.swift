import BeamCore
import BeamProtocol
import Testing

struct SizeOwnershipTests {
    private typealias Ownership = SizeOwnership<String>

    private let started = WindowSize(columns: 80, rows: 24, width: 640, height: 384)
    private let mac = WindowSize(columns: 115, rows: 38, width: 1610, height: 1292)
    private let phone = WindowSize(columns: 51, rows: 30, width: 1173, height: 1380)

    /// A session whose pane attached first, as every session starts today.
    private func withPane() -> Ownership {
        var ownership = Ownership(size: started)
        _ = ownership.attach("pane", as: .surface, size: mac)
        return ownership
    }

    /// The pane's session with the phone looking at it and sizing it.
    private func withPhoneOwning() -> Ownership {
        var ownership = withPane()
        _ = ownership.attach("phone", as: .viewer, size: phone)
        _ = ownership.claim("phone")
        return ownership
    }

    @Test func theFirstClientOwnsTheSize() {
        var ownership = Ownership(size: started)
        let effect = ownership.attach("pane", as: .surface, size: mac)
        #expect(ownership.owner == "pane")
        #expect(ownership.size == mac)
        #expect(effect == Ownership.Effect(resize: mac, replay: ["pane"], announce: true))
        #expect(ownership.isLive("pane"))
    }

    @Test func aFirstClientAtTheSessionsSizeResizesNothing() {
        var ownership = Ownership(size: mac)
        let effect = ownership.attach("pane", as: .surface, size: mac)
        #expect(effect == Ownership.Effect(resize: nil, replay: ["pane"], announce: true))
    }

    // A viewer draws whatever size the pty has, so looking costs the owner nothing.
    @Test func aViewerSeesTheSessionWithoutTakingItsSize() {
        var ownership = withPane()
        let effect = ownership.attach("phone", as: .viewer, size: phone)
        #expect(ownership.owner == "pane")
        #expect(ownership.size == mac)
        #expect(effect == Ownership.Effect(resize: nil, replay: ["phone"], announce: false))
        #expect(ownership.isLive("phone"))
        #expect(ownership.isLive("pane"))
    }

    // Fed everything at the wrong size, a pane loses wrapped lines and
    // answers queries with its own geometry: it is held instead.
    @Test func aClaimMovesTheSizeAndHoldsTheSurfaceItNoLongerFits() {
        var ownership = withPane()
        _ = ownership.attach("phone", as: .viewer, size: phone)
        let effect = ownership.claim("phone")
        #expect(ownership.owner == "phone")
        #expect(ownership.size == phone)
        #expect(effect == Ownership.Effect(resize: phone, replay: [], announce: true))
        #expect(!ownership.isLive("pane"))
        #expect(ownership.isLive("phone"))
    }

    @Test func aHeldSurfaceThatClaimsIsLiveAgainAndOwedTheScreen() {
        var ownership = withPhoneOwning()
        let effect = ownership.claim("pane")
        #expect(ownership.owner == "pane")
        #expect(effect == Ownership.Effect(resize: mac, replay: ["pane"], announce: true))
        #expect(ownership.isLive("pane"))
        #expect(ownership.isLive("phone"))
    }

    @Test func aClaimByTheOwnerChangesNothing() {
        var ownership = withPhoneOwning()
        #expect(ownership.claim("phone") == Ownership.Effect())
        #expect(ownership.owner == "phone")
    }

    // What a client's own size is matters only once it claims.
    @Test func aClientThatDoesNotOwnTheSizeCannotMoveIt() {
        var ownership = withPane()
        _ = ownership.attach("phone", as: .viewer, size: phone)
        let taller = WindowSize(columns: 51, rows: 48, width: 1173, height: 2208)
        #expect(ownership.resize("phone", to: taller) == Ownership.Effect())
        #expect(ownership.size == mac)
        #expect(ownership.claim("phone").resize == taller)
    }

    @Test func theOwnerResizingMovesThePty() {
        var ownership = withPane()
        let wider = WindowSize(columns: 140, rows: 38, width: 1960, height: 1292)
        let effect = ownership.resize("pane", to: wider)
        #expect(ownership.size == wider)
        #expect(effect == Ownership.Effect(resize: wider, replay: [], announce: true))
    }

    // Beam may resize a held pane's grid to the pty's rather than wait for a
    // key: the sizes meet, so the pane is live again without owning anything.
    @Test func aHeldSurfaceResizedToThePtysSizeIsLiveAndOwedTheScreen() {
        var ownership = withPhoneOwning()
        let fitted = WindowSize(columns: 51, rows: 30, width: 714, height: 1020)
        let effect = ownership.resize("pane", to: fitted)
        #expect(ownership.owner == "phone")
        #expect(ownership.size == phone)
        #expect(effect == Ownership.Effect(resize: nil, replay: ["pane"], announce: false))
        #expect(ownership.isLive("pane"))
    }

    @Test func aLiveSurfaceResizedAwayFromThePtysSizeIsHeld() {
        var ownership = withPhoneOwning()
        _ = ownership.resize("pane", to: WindowSize(columns: 51, rows: 30, width: 714, height: 1020))
        #expect(ownership.resize("pane", to: mac) == Ownership.Effect())
        #expect(!ownership.isLive("pane"))
    }

    @Test func theOwnerResizingToAHeldSurfacesSizeMakesItLive() {
        var ownership = withPhoneOwning()
        let effect = ownership.resize("phone", to: mac)
        #expect(effect == Ownership.Effect(resize: mac, replay: ["pane"], announce: true))
        #expect(ownership.isLive("pane"))
    }

    // A locked phone drops its connection within a second. Were the size to
    // fall back to the pane each time, an agent would redraw on every lock.
    @Test func theSizeStaysWhereItsOwnerLeftIt() {
        var ownership = withPhoneOwning()
        let effect = ownership.detach("phone")
        #expect(ownership.owner == nil)
        #expect(ownership.size == phone)
        #expect(effect == Ownership.Effect(resize: nil, replay: [], announce: true))
        #expect(!ownership.isLive("pane"))
    }

    @Test func aSessionNobodyOwnsGoesToTheNextClientToAttach() {
        var ownership = withPane()
        _ = ownership.detach("pane")
        let effect = ownership.attach("phone", as: .viewer, size: phone)
        #expect(ownership.owner == "phone")
        #expect(effect == Ownership.Effect(resize: phone, replay: ["phone"], announce: true))
    }

    @Test func aSessionNobodyOwnsGoesToASurfaceThatClaims() {
        var ownership = withPhoneOwning()
        _ = ownership.detach("phone")
        let effect = ownership.claim("pane")
        #expect(ownership.owner == "pane")
        #expect(effect == Ownership.Effect(resize: mac, replay: ["pane"], announce: true))
    }

    @Test func aClientThatLeavesWithoutOwningChangesNothing() {
        var ownership = withPane()
        _ = ownership.attach("phone", as: .viewer, size: phone)
        #expect(ownership.detach("phone") == Ownership.Effect())
        #expect(ownership.owner == "pane")
    }

    // Two terminals answering one query give the program both answers, and
    // one at the wrong size gives the wrong geometry: beamd's own terminal
    // answers unless a live surface is there to.
    @Test func onlyALiveSurfaceAnswersForTheSession() {
        var ownership = Ownership(size: started)
        #expect(!ownership.hasLiveSurface)
        _ = ownership.attach("phone", as: .viewer, size: phone)
        #expect(!ownership.hasLiveSurface)
        _ = ownership.attach("pane", as: .surface, size: mac)
        #expect(!ownership.hasLiveSurface)
        _ = ownership.claim("pane")
        #expect(ownership.hasLiveSurface)
        _ = ownership.claim("phone")
        #expect(!ownership.hasLiveSurface)
    }

    // The grid decides whether a surface fits: two terminals with the same
    // rows and columns lay text out the same whatever their cells measure.
    @Test func cellsOfAnotherSizeDoNotHoldASurface() {
        var ownership = Ownership(size: started)
        _ = ownership.attach("phone", as: .viewer, size: phone)
        let fitted = WindowSize(columns: 51, rows: 30, width: 714, height: 1020)
        let effect = ownership.attach("pane", as: .surface, size: fitted)
        #expect(effect == Ownership.Effect(resize: nil, replay: ["pane"], announce: false))
        #expect(ownership.isLive("pane"))
        #expect(ownership.size == phone)
    }

    // Looking must cost nothing: a client that only watches is shown the
    // session as a viewer is, and can never size it.
    @Test func anObserverIsShownTheSessionAndNeverOwnsItsSize() {
        var ownership = Ownership(size: started)
        let effect = ownership.attach("watcher", as: .observer, size: phone)
        #expect(effect == Ownership.Effect(resize: nil, replay: ["watcher"], announce: false))
        #expect(ownership.isLive("watcher"))
        #expect(ownership.owner == nil)
        #expect(ownership.size == started)

        #expect(ownership.claim("watcher") == Ownership.Effect())
        #expect(ownership.resize("watcher", to: mac) == Ownership.Effect())
        #expect(ownership.owner == nil)
        #expect(ownership.size == started)
        #expect(!ownership.hasLiveSurface)
    }

    // An observer got there first, and the session is still nobody's.
    @Test func aSessionOnlyObservedGoesToTheNextClientToAttach() {
        var ownership = Ownership(size: started)
        _ = ownership.attach("watcher", as: .observer, size: phone)
        let effect = ownership.attach("pane", as: .surface, size: mac)
        #expect(ownership.owner == "pane")
        #expect(effect == Ownership.Effect(resize: mac, replay: ["pane"], announce: true))
        #expect(ownership.detach("watcher") == Ownership.Effect())
        #expect(ownership.owner == "pane")
    }

    @Test func aClientNobodyKnowsChangesNothing() {
        var ownership = withPane()
        #expect(ownership.claim("stranger") == Ownership.Effect())
        #expect(ownership.resize("stranger", to: phone) == Ownership.Effect())
        #expect(ownership.detach("stranger") == Ownership.Effect())
        #expect(!ownership.isLive("stranger"))
        #expect(ownership.owner == "pane")
        #expect(ownership.size == mac)
    }
}
