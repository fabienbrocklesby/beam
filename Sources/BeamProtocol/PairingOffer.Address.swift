extension PairingOffer {
    /// Somewhere a host can be reached: a name or an address, and a port.
    /// Written `host:port`, an IPv6 address in brackets: `[fd7a::1]:7420`.
    ///
    /// A device dials whatever its QR said, so a host is held to the few
    /// characters names and addresses are written in, and to one way of
    /// writing each. An IPv6 address with a zone (`%en0`) is not one of them:
    /// the zone names an interface of the machine that wrote it.
    public struct Address: Hashable, Sendable, LosslessStringConvertible {
        /// The longest name the DNS has.
        public static let maximumHostLength = 253

        /// A name, or an IPv4 or IPv6 address without its brackets.
        public let host: String
        public let port: UInt16

        /// Nil unless `host` is letters, digits, `.`, `-` and `:` and no
        /// longer than a name can be, and `port` is one a host can listen on.
        public init?(host: String, port: UInt16) {
            guard port != 0, (1...Self.maximumHostLength).contains(host.utf8.count),
                host.utf8.allSatisfy(Self.isWrittenInAHost)
            else { return nil }
            self.host = host
            self.port = port
        }

        public init?(_ description: String) {
            // The brackets, the colon and a port's five digits.
            guard description.utf8.count <= Self.maximumHostLength + 8 else { return nil }
            let text = Array(description.utf8)
            guard let colon = text.lastIndex(of: UInt8(ascii: ":")) else { return nil }
            var host = text[..<colon]
            let isBracketed = host.count >= 2 && host.first == UInt8(ascii: "[") && host.last == UInt8(ascii: "]")
            if isBracketed {
                host = host.dropFirst().dropLast()
            }
            // Brackets go round a host with colons of its own and round no
            // other, or there would be two ways to write one address.
            guard isBracketed == host.contains(UInt8(ascii: ":")), let port = Self.port(text[(colon + 1)...]) else {
                return nil
            }
            self.init(host: String(decoding: host, as: UTF8.self), port: port)
        }

        public var description: String {
            host.utf8.contains(UInt8(ascii: ":")) ? "[\(host)]:\(port)" : "\(host):\(port)"
        }

        private static func isWrittenInAHost(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: ":"):
                true
            default: false
            }
        }

        /// Digits alone, with no zero in front: `UInt16` would take a sign
        /// and any number of zeros, and each port is written one way.
        private static func port(_ digits: ArraySlice<UInt8>) -> UInt16? {
            guard (1...5).contains(digits.count), digits.first != UInt8(ascii: "0"),
                digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
            else { return nil }
            return UInt16(String(decoding: digits, as: UTF8.self))
        }
    }
}
