import Foundation
import Darwin

enum PublicDNS {
    /// Reject DNS results that include non-public IPv4 or IPv6 addresses.
    /// URLSession may resolve again later; this is not a hard network sandbox.
    static func check(_ hostname: String) async -> Bool {
        await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(hostname, nil, &hints, &result) == 0, let result else { return false }
            defer { freeaddrinfo(result) }
            var next: UnsafeMutablePointer<addrinfo>? = result
            var found = false
            while let current = next {
                let info = current.pointee
                guard let addr = info.ai_addr else { return false }
                if info.ai_family == AF_INET {
                    let v = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                    let n = UInt32(bigEndian: v)
                    let a = n >> 24, b = (n >> 16) & 255, c = (n >> 8) & 255
                    guard a > 0, a < 224, a != 10, a != 127, !(a == 169 && b == 254),
                          !(a == 172 && (16...31).contains(b)), !(a == 192 && b == 168),
                          !(a == 100 && (64...127).contains(b)), !(a == 192 && b == 0),
                          !(a == 198 && (b == 18 || b == 19)), !(a == 198 && b == 51 && c == 100),
                          !(a == 203 && b == 0 && c == 113) else { return false }
                    found = true
                } else if info.ai_family == AF_INET6 {
                    let v = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    let bytes = withUnsafeBytes(of: v) { Array($0) }
                    // Global unicast 2000::/3 only. Deny documentation and transition addresses.
                    guard bytes.count == 16, bytes[0] & 0xe0 == 0x20,
                          !(bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8),
                          !(bytes[0] == 0x20 && bytes[1] == 0x02),
                          !(bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0) else { return false }
                    found = true
                }
                next = info.ai_next
            }
            return found
        }.value
    }
}
