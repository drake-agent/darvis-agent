import Foundation

public enum IPv4 {
    public static func octets(_ host: String, leadingZeros: Bool = true) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        for part in parts {
            guard (1...3).contains(part.utf8.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
                  leadingZeros || part.utf8.count == 1 || part.first != "0", let octet = UInt8(part) else { return nil }
            octets.append(octet)
        }
        return octets
    }

    public static func isCGNAT(_ host: String) -> Bool { octets(host).map(isCGNAT) ?? false }
    public static func isCGNAT(_ octets: [UInt8]) -> Bool { octets[0] == 100 && (64...127).contains(octets[1]) }
    public static func isLoopback(_ octets: [UInt8]) -> Bool { octets[0] == 127 }
    public static func isPrivate(_ octets: [UInt8]) -> Bool {
        isLoopback(octets) || octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168) || isCGNAT(octets)
    }
}
