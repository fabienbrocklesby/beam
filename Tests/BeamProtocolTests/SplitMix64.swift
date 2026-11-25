/// SplitMix64: random numbers that are the same for the same seed, which the
/// system's generator never is. A test that feeds a parser noise takes its
/// seed as an argument, so a failure names it and the same noise can be fed
/// again.
struct SplitMix64: RandomNumberGenerator {
    /// The seeds every hostile input test runs under.
    static let seeds: [UInt64] = [1, 2, 3, 4]

    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

extension SplitMix64 {
    mutating func bytes(_ count: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count + 8)
        while bytes.count < count {
            withUnsafeBytes(of: next()) { bytes.append(contentsOf: $0) }
        }
        bytes.removeLast(bytes.count - count)
        return bytes
    }

    mutating func upTo(_ most: Int) -> Int {
        Int.random(in: 0...most, using: &self)
    }

    /// True once in `count` times.
    mutating func oneIn(_ count: Int) -> Bool {
        upTo(count - 1) == 0
    }

    mutating func pick<Choice>(_ choices: [Choice]) -> Choice {
        choices[upTo(choices.count - 1)]
    }

    /// `good` with one to three small things wrong with it, and never as it
    /// was: a bit turned, a byte changed, dropped or put in, or the end cut
    /// off. That reaches further into a parser than noise does, which fails
    /// at its first byte. `alphabet` is what the new bytes are drawn from,
    /// for text whose own characters reach further still.
    mutating func damaged(_ good: [UInt8], drawing alphabet: [UInt8]? = nil) -> [UInt8] {
        var bytes = good
        repeat {
            for _ in 0...upTo(2) {
                let index = upTo(max(bytes.count - 1, 0))
                let new = alphabet.map { pick($0) } ?? UInt8(truncatingIfNeeded: next())
                switch upTo(4) {
                case 0 where !bytes.isEmpty: bytes[index] ^= 1 << UInt8(upTo(7))
                case 1 where !bytes.isEmpty: bytes[index] = new
                case 2 where !bytes.isEmpty: bytes.remove(at: index)
                case 3: bytes.insert(new, at: index)
                default: bytes.removeLast(bytes.count - index)
                }
            }
        } while bytes == good
        return bytes
    }

    /// `bytes` as the reads of a connection might hand them over: in pieces
    /// of `most` bytes or fewer, some of them empty.
    mutating func reads(of bytes: [UInt8], upTo most: Int) -> [ArraySlice<UInt8>] {
        var reads: [ArraySlice<UInt8>] = []
        var start = 0
        while start < bytes.count {
            let end = min(start + upTo(most), bytes.count)
            reads.append(bytes[start..<end])
            start = end
        }
        return reads
    }
}
