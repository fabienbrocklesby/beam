import CryptoKit
import Testing

@testable import BeamProtocol

/// Every reader of bytes another end can send, fed what nobody meant: noise,
/// good input with something wrong in it, and bytes that are nearly right.
/// None may trap, read past what it was given, give back what it was not
/// sent, or keep more than its bound. The text a device or a host reads has
/// a suite of its own (`HostileTextTests`).
struct HostileBytesTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let prologue = Array("beam".utf8)

    // A hello is read before a host knows anything of who sent it, and a
    // reply before a device knows its host is the one answering.
    @Test(arguments: SplitMix64.seeds)
    func aHandshakeReadsNothingItsPeerDidNotSeal(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let hostKey = Key()
        let phoneKey = Key()
        // One handshake key for every client below, so each is the client
        // the good reply was written to and a damaged reply is read as far
        // as its damage.
        let ephemeral = Key()
        let said = random.bytes(20)
        var phone = NoiseHandshake(
            initiatorWith: phoneKey, peer: hostKey.publicKey, prologue: prologue, ephemeral: ephemeral)
        var host = NoiseHandshake.responder(key: hostKey, prologue: prologue)
        let hello = try phone.write(said)
        _ = try host.read(hello)
        let reply = try host.write(said)

        // The lengths either message's parts end at, then any.
        let lengths = [0, 1, 31, 32, 33, 47, 48, 49, 79, 80, 95, 96, 97, 300, NoiseCipher.maximumMessage]
        for round in 0..<100 {
            let noise = random.bytes(round < lengths.count ? lengths[round] : random.upTo(200))
            for message in [noise, random.damaged(hello), random.damaged(reply)] {
                var server = NoiseHandshake.responder(key: hostKey, prologue: prologue)
                #expect(throws: NoiseHandshake.Failure.self) { try server.read(message) }
                let peer = server.peer
                #expect(peer == nil)

                var client = NoiseHandshake(
                    initiatorWith: phoneKey, peer: hostKey.publicKey, prologue: prologue, ephemeral: ephemeral)
                _ = try client.write(said)
                #expect(throws: NoiseHandshake.Failure.self) { try client.read(message) }
            }
        }
        let tooLong = random.bytes(NoiseCipher.maximumMessage + 1)
        var server = NoiseHandshake.responder(key: hostKey, prologue: prologue)
        #expect(throws: NoiseHandshake.Failure.malformed) { try server.read(tooLong) }
    }

    // Whatever arrives where a channel's message should, a key that did not
    // seal it opens nothing, and nothing after it.
    @Test(arguments: SplitMix64.seeds)
    func aCipherOpensNothingItsKeyDidNotSeal(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let key = random.bytes(32)
        var sealing = NoiseCipher(key: key)
        let good = try sealing.seal(random.bytes(40))
        var messages = (0..<good.count).map { Array(good.prefix($0)) }
        messages += [random.bytes(NoiseCipher.maximumMessage), random.bytes(NoiseCipher.maximumMessage + 1)]
        for _ in 0..<200 {
            messages.append(random.damaged(good))
            let length = random.upTo(120)
            messages.append(random.bytes(length))
        }
        for message in messages {
            var cipher = NoiseCipher(key: key)
            #expect(throws: NoiseCipher.Failure.refused) { try cipher.open(message) }
            #expect(throws: NoiseCipher.Failure.refused) { try cipher.open(good) }
        }
    }

    // No length a stranger writes can be refused, so what bounds the reader
    // is the width of the length: it cuts where the lengths say, and waits
    // on one message at most however long the noise goes on.
    @Test(arguments: SplitMix64.seeds)
    func theMessageReaderCutsNoiseWhereItsLengthsSay(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let wire = random.bytes(200_000)
        var reader = NoiseMessageReader()
        var cut: [UInt8] = []
        var fed = 0
        for read in random.reads(of: wire, upTo: 9000) {
            reader.append(read)
            fed += read.count
            while let message = reader.next() {
                cut += try NoiseMessageReader.framed(message)
            }
            try #require(fed - cut.count < NoiseMessageReader.lengthSize + NoiseCipher.maximumMessage)
        }
        // What it cut is the wire, in order, and what is left is not yet a
        // message.
        try #require(wire.starts(with: cut))
        let rest = Array(wire[cut.count...])
        #expect(rest.count < 2 || rest.count - 2 < Int(rest[0]) | Int(rest[1]) << 8)
    }

    @Test(arguments: SplitMix64.seeds)
    func messagesOfAnySizeComeBackAsTheyWereSentHoweverTheReadsFall(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        var sent: [[UInt8]] = []
        for _ in 0..<200 {
            let length = random.oneIn(60) ? NoiseCipher.maximumMessage : random.upTo(40)
            sent.append(random.bytes(length))
        }
        var reader = NoiseMessageReader()
        var read: [[UInt8]] = []
        for piece in random.reads(of: try sent.flatMap { try NoiseMessageReader.framed($0) }, upTo: 700) {
            reader.append(piece)
            while let message = reader.next() { read.append(message) }
        }
        #expect(read == sent)
    }

    /// How many bytes a reader holds, read past `private`: nothing a reader
    /// says of itself tells what it has kept.
    private func held(by reader: Any) throws -> Int {
        try #require(Mirror(reflecting: reader).descendant("buffer") as? [UInt8]).count
    }

    // A connection goes on for as long as its device likes. What a reader
    // has handed over it must let go of, or the other end decides how much
    // this one holds.
    @Test func aReaderKeepsNothingOfWhatItHasCut() throws {
        let payload = [UInt8](repeating: 7, count: 100)
        let message = try NoiseMessageReader.framed(payload)
        let frame = DaemonFrame(.output, payload: payload).bytes
        let read = 4096
        let count = 5000

        var messages = NoiseMessageReader()
        var frames = DaemonFrameReader()
        var cut = (messages: 0, frames: 0)
        let sealed = Array(repeatElement(message, count: count).joined())
        for start in stride(from: 0, to: sealed.count, by: read) {
            messages.append(sealed[start..<min(start + read, sealed.count)])
            while messages.next() != nil { cut.messages += 1 }
            try #require(try held(by: messages) <= 2 * message.count + read)
        }
        let local = Array(repeatElement(frame, count: count).joined())
        for start in stride(from: 0, to: local.count, by: read) {
            frames.append(local[start..<min(start + read, local.count)])
            while try frames.next() != nil { cut.frames += 1 }
            try #require(try held(by: frames) <= 2 * frame.count + read)
        }
        #expect(cut.messages == count)
        #expect(cut.frames == count)
    }

    @Test(arguments: SplitMix64.seeds)
    func aStreamFrameIsReadFromAnyBytesLongEnough(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        for _ in 0..<300 {
            let bytes = random.bytes(random.upTo(40))
            if bytes.count < StreamFrame.headerSize {
                #expect(throws: StreamFrame.Failure.malformed) { try StreamFrame(bytes) }
            } else {
                // Every byte it was given, and none it was not.
                #expect(try StreamFrame(bytes).bytes == bytes)
            }
        }
        let most = random.bytes(NoiseCipher.maximumPlaintext)
        #expect(try StreamFrame(most).payload.count == StreamFrame.maximumPayload)
    }

    /// A message as the other end of a channel might send it: about one of
    /// `live`, the streams the table holds, or about a number either side
    /// of `top`, the highest so far, and now and then about any number at
    /// all. Near enough to right, most of the time, to get somewhere.
    private func message(
        near top: UInt32, live: [UInt32], wild: Bool, using random: inout SplitMix64
    ) -> StreamFrame {
        let kinds: [StreamFrame.Kind] = [.open, .open, .open, .data, .data, .data, .data, .close]
        var kind = random.pick(kinds)
        if random.oneIn(20) {
            kind = StreamFrame.Kind(rawValue: UInt8(truncatingIfNeeded: random.next()))
        }
        var stream = UInt32(clamping: Int(top) + random.upTo(2))
        if wild {
            stream = UInt32(truncatingIfNeeded: random.next())
        } else if kind != .open, !live.isEmpty, random.oneIn(kind == .data ? 1 : 4) {
            stream = random.pick(live)
        }
        let noise = random.bytes(random.upTo(24))
        let control = DaemonFrame(.control, payload: noise).bytes
        let view = DaemonFrame(.view, payload: noise).bytes
        let unfinished = Array(DaemonFrame(.output, payload: noise).bytes.dropLast(random.upTo(4)))
        // Mostly frames a stream takes, so a stream lasts long enough for
        // the table to fill.
        let taken = [control, control, control, control, control, control, view, view, view]
        let payloads = taken + [DaemonFrame(.input, payload: noise).bytes, [], noise, unfinished]
        return StreamFrame(kind, stream: stream, payload: random.pick(payloads))
    }

    // Each rule of `StreamTable`, held through thousands of messages no
    // honest end would send, at a host and at a client that also opens and
    // closes streams of its own.
    @Test(arguments: SplitMix64.seeds)
    func aTableKeepsItsRulesWhateverMessagesArrive(seed: UInt64) throws {
        for isHost in [true, false] {
            var random = SplitMix64(seed: seed)
            var table = isHost ? StreamTable.host() : StreamTable.client()
            let first = DaemonFrame(.control, payload: [1])
            // What the table's owner has been told is open, and every
            // number it was ever told of.
            var known: Set<UInt32> = []
            var told: Set<UInt32> = []
            // Every stream the table holds, and the highest number so far.
            var live: Set<UInt32> = []
            var top: UInt32 = 0
            var most = 0
            for step in 0..<1500 {
                if !isHost, random.oneIn(4), let opened = table.open(with: first) {
                    try #require(opened.stream > top)
                    top = opened.stream
                    known.insert(top)
                    told.insert(top)
                    live.insert(top)
                }
                if random.oneIn(25), !live.isEmpty {
                    let stream = random.pick(live.sorted())
                    let closing = table.close(stream)
                    try #require(closing == StreamFrame(.close, stream: stream))
                    known.remove(stream)
                }

                let message = message(near: top, live: live.sorted(), wild: step >= 1400, using: &random)
                let wasOpen = table.isOpen(message.stream)
                let received = table.receive(message)
                if isHost, message.kind == .open { top = max(top, message.stream) }
                most = max(most, table.count)

                try #require(table.count <= StreamTable.maximumStreams)
                // All it ever sends back is a close of the stream it was
                // sent about.
                let close = StreamFrame(.close, stream: message.stream)
                try #require(received.replies.allSatisfy { $0 == close })
                if message.kind == .open {
                    // Taken, or refused out loud.
                    try #require(table.isOpen(message.stream) != (received.replies == [close]))
                } else if !wasOpen {
                    try #require(received == StreamTable.Received())
                }
                for event in received.events {
                    switch event {
                    case .opened(let stream, let frame):
                        let isNew = told.insert(stream).inserted
                        try #require(isHost && isNew && (frame.kind == .control || frame.kind == .view))
                        known.insert(stream)
                    case .frame(let stream, _):
                        try #require(known.contains(stream))
                    case .closed(let stream):
                        let wasKnown = known.remove(stream) != nil
                        try #require(wasKnown)
                    }
                }
                // It holds the streams it took and no other, and its owner
                // knows of none it does not hold.
                live.insert(message.stream)
                live = live.filter { table.isOpen($0) }
                try #require(live.count == table.count && known.isSubset(of: live))
            }
            // The messages got far enough to try the rules.
            #expect(told.count > 100)
            #expect(most == StreamTable.maximumStreams)
        }
    }

    /// Bytes that are nearly frames: some whole, some of no kind there is,
    /// some claiming more than they bring or than a frame may hold.
    private func nearlyFrames(using random: inout SplitMix64) -> [UInt8] {
        var wire: [UInt8] = []
        for _ in 0..<random.upTo(6) {
            let kind = random.oneIn(8) ? UInt8(truncatingIfNeeded: random.next()) : UInt8(1 + random.upTo(9))
            let payload = random.bytes(random.upTo(40))
            var claimed = UInt32(payload.count)
            if random.oneIn(8) {
                claimed =
                    random.oneIn(2) ? UInt32(truncatingIfNeeded: random.next()) : claimed + UInt32(random.upTo(90))
            }
            wire += [kind] + withUnsafeBytes(of: claimed.littleEndian, Array.init) + payload
        }
        return wire + random.bytes(random.upTo(6))
    }

    @Test(arguments: SplitMix64.seeds)
    func theFrameReaderCutsNearlyFramesWhereTheirHeadersSay(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        for _ in 0..<300 {
            let wire = nearlyFrames(using: &random)
            var reader = DaemonFrameReader()
            var cut = 0
            var failure: DaemonFrameReader.Failure?
            do {
                for read in random.reads(of: wire, upTo: 16) {
                    reader.append(read)
                    while let frame = try reader.next() {
                        // Only what was sent, and in its place.
                        try #require(wire[cut...].starts(with: frame.bytes))
                        cut += frame.byteCount
                    }
                }
            } catch let error as DaemonFrameReader.Failure {
                failure = error
            }

            // Where it stopped, the bytes there say why.
            let rest = Array(wire[cut...])
            guard rest.count >= DaemonFrame.headerSize else {
                #expect(failure == nil)
                continue
            }
            let isAKind = DaemonFrame.Kind(rawValue: rest[0]) != nil
            let claimed = (1...4).reduce(0) { $0 | Int(rest[$1]) << (8 * ($1 - 1)) }
            switch failure {
            case nil:
                #expect(
                    isAKind && claimed <= DaemonFrame.maximumPayload && rest.count - DaemonFrame.headerSize < claimed)
            case .unknownKind(let kind):
                #expect(!isAKind && kind == rest[0])
            case .tooLong(let length):
                #expect(isAKind && length == claimed && claimed > DaemonFrame.maximumPayload)
            }
        }
    }

    @Test(arguments: SplitMix64.seeds)
    func aViewEventIsReadFromAFrameOfAnyKindAndLength(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        for _ in 0..<500 {
            let kind = try #require(DaemonFrame.Kind(rawValue: UInt8(1 + random.upTo(9))))
            let frame = DaemonFrame(kind, payload: random.bytes(random.upTo(20)))
            let payload = frame.payload
            switch try? ViewEvent(frame) {
            case .output(let bytes):
                #expect(kind == .output && bytes == payload)
            case .resized(let size, let isOwner):
                try #require(kind == .resized && payload.count > WindowSize.byteCount)
                #expect(size.bytes == Array(payload.prefix(WindowSize.byteCount)))
                #expect(isOwner == (payload[WindowSize.byteCount] != 0))
            case .ended:
                #expect(kind == .ended)
            case nil:
                #expect(kind != .output && kind != .ended)
                #expect(kind != .resized || payload.count <= WindowSize.byteCount)
            }

            let bytes = random.bytes(random.upTo(12))
            if bytes.count == WindowSize.byteCount {
                #expect(try WindowSize(bytes: bytes).bytes == bytes)
            } else {
                #expect(throws: WindowSize.Failure.malformed) { try WindowSize(bytes: bytes) }
            }
        }
    }

    // The offset is a number a device names, so any number: a buffer answers
    // each as its frames say, wherever its own count started.
    @Test(arguments: SplitMix64.seeds)
    func aBufferAnswersAnyOffsetAsItsFramesSay(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        for _ in 0..<20 {
            let capacity = random.upTo(600)
            let anywhere = random.next()
            let named: UInt64 = random.pick([0, 1, .max, .max - 100, anywhere])
            var buffer = ResumeBuffer(capacity: capacity, startingAt: named)
            var sent: [(offset: UInt64, frame: DaemonFrame)] = []
            var end = named
            for _ in 0..<40 {
                let frame = DaemonFrame(.output, payload: random.bytes(random.upTo(250)))
                buffer.append(frame)
                sent.append((end, frame))
                end &+= UInt64(frame.byteCount)
                #expect(buffer.end == end)
                #expect(buffer.end &- buffer.start <= UInt64(capacity))

                let offsets: [UInt64] = [
                    buffer.start, end, named, random.next(), end &- UInt64(random.upTo(700)),
                    random.pick(sent).offset, random.pick(sent).offset &+ 1,
                ]
                for offset in offsets {
                    // Owed from where a frame still kept begins, nothing at
                    // the end, and anywhere else is not an offset of this
                    // view.
                    let from = sent.firstIndex { $0.offset == offset && end &- offset <= UInt64(capacity) }
                    let owed = offset == end ? [] : from.map { sent[$0...].map(\.frame) }
                    #expect(buffer.frames(after: offset) == owed)
                }
            }
        }
    }
}
