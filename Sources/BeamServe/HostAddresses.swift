import BeamProtocol
import Darwin
import Network

/// Where a device can dial this Mac, for the offer it is shown: the
/// addresses of its interfaces that are up, the LAN's first, then
/// Tailscale's, then any other IPv4 one.
///
/// Left out: loopback and link-local, which are no use from another
/// machine, and IPv6 but Tailscale's, since a LAN's global ones are
/// temporary and change daily, and a paired device keeps what it was shown.
nonisolated enum HostAddresses {
    static func current(port: UInt16) -> [PairingOffer.Address] {
        offered(interfaceAddresses(), port: port)
    }

    static func offered(_ hosts: [String], port: UInt16) -> [PairingOffer.Address] {
        var seen: Set<String> = []
        let ranked = hosts.compactMap { host in rank(host).map { (host: host, rank: $0) } }
        return Array(
            ranked.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .compactMap { seen.insert($0.element.host).inserted ? $0.element.host : nil }
                .compactMap { PairingOffer.Address(host: $0, port: port) }
                .prefix(PairingOffer.maximumAddresses))
    }

    /// Lower first, nil for one never offered.
    private static func rank(_ host: String) -> Int? {
        if let address = IPv4Address(host) {
            guard !address.isLoopback, !address.isLinkLocal, !address.isMulticast else { return nil }
            let bytes = Array(address.rawValue)
            let isPrivate =
                bytes[0] == 10 || (bytes[0] == 172 && bytes[1] & 0xf0 == 16) || (bytes[0] == 192 && bytes[1] == 168)
            // 100.64.0.0/10, where Tailscale puts its machines.
            let isTailscale = bytes[0] == 100 && bytes[1] & 0xc0 == 64
            return isPrivate ? 0 : isTailscale ? 1 : 2
        }
        // fd7a:115c:a1e0::/48, Tailscale's IPv6 range.
        if let address = IPv6Address(host), Array(address.rawValue.prefix(6)) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] {
            return 3
        }
        return nil
    }

    /// The IPv4 and IPv6 addresses of interfaces that are up and running and
    /// not loopback.
    private static func interfaceAddresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var hosts: [String] = []
        for interface in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = interface?.pointee, let address = entry.ifa_addr else { continue }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                var ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard inet_ntop(AF_INET, &ipv4, &text, socklen_t(text.count)) != nil else { continue }
            case AF_INET6:
                var ipv6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                guard inet_ntop(AF_INET6, &ipv6, &text, socklen_t(text.count)) != nil else { continue }
            default:
                continue
            }
            hosts.append(String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return hosts
    }
}
