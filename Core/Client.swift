import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Glibc)
import Glibc
#endif

struct FoundTV: Equatable { let id, name, host: String }
struct PairedTV { let wire: Wire; let secret: Data; let id: String }

enum Client {
    /// Connects. Give a code the first time, and the saved secret every time after that.
    static func connect(host: String, port: Int, myId: String, myName: String, code: String?, secret: Data?) throws -> PairedTV {
        let plug = try Plug(host: host, port: port, timeoutMs: 3000)
        plug.timeout(ms: 8000)
        let w = Wire(plug)
        let key = P256.KeyAgreement.PrivateKey()
        let mode = Data((code != nil ? "PAIR" : "BACK").utf8), id = Data(myId.utf8), name = Data(myName.utf8)
        let pub = key.publicKey.derRepresentation
        try w.raw(Wire.join(mode, id, pub, name))
        let r = try Wire.split(w.raw(), 3)
        let status = String(decoding: r[0], as: UTF8.self)
        guard status == "OK" else { throw LinkError.refused(status) }
        let talk = Wire.join(mode, id, pub, name, r[1], r[2])
        let theirs = try P256.KeyAgreement.PublicKey(derRepresentation: r[2])
        let z = try key.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes { Data($0) }
        let k = Wire.mac(z, talk, code != nil ? Data() : secret ?? Data())
        let c = Data((code ?? "").utf8)
        try w.raw(Wire.mac(k, Data("remote".utf8), c))
        let proof = try w.raw()
        guard !proof.isEmpty else { throw LinkError.refused("CODE") }
        guard Wire.same(proof, Wire.mac(k, Data("tv".utf8), c)) else { throw LinkError.broken("not your TV") }
        w.keys(send: Wire.mac(k, Data("to tv".utf8)), read: Wire.mac(k, Data("to remote".utf8)))
        let keep = code != nil ? Wire.mac(k, Data("keep".utf8)) : secret ?? Data()
        return PairedTV(wire: w, secret: keep, id: String(decoding: r[1], as: UTF8.self))
    }

    /// Asks each address on the Wi-Fi network if it's a TV. iPhones need Apple's approval to ask
    /// everyone at once, so this asks one at a time. A home network takes about a second.
    static func search(port: Int, rounds: Int = 2) -> [FoundTV] {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        #endif
        guard fd >= 0 else { return [] }
        defer { _ = close(fd) }
        var out: [FoundTV] = []
        let question = [UInt8](Wire.ask.utf8)

        func listen(_ ms: Int32) {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            var wait = ms
            while poll(&p, 1, wait) == 1 {
                wait = min(wait, 30)
                var buf = [UInt8](repeating: 0, count: 512)
                var from = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, 512, 0, $0, &len) }
                }
                if n <= 0 { return }
                let f = String(decoding: buf[0..<n], as: UTF8.self).components(separatedBy: "\t")
                guard f.count >= 3, f[0] == Wire.answer, !out.contains(where: { $0.id == f[1] }) else { continue }
                out.append(FoundTV(id: f[1], name: f[2], host: text(UInt32(bigEndian: from.sin_addr.s_addr))))
            }
        }

        for _ in 0..<rounds {
            for (i, ip) in neighbors().enumerated() {
                var to = sockaddr_in()
                to.sin_family = sa_family_t(AF_INET)
                #if !canImport(Glibc)
                to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                #endif
                to.sin_port = in_port_t(port).bigEndian
                to.sin_addr.s_addr = ip.bigEndian
                _ = withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, question, question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if i % 16 == 15 { listen(4) }
            }
            listen(700)
            if !out.isEmpty { break }
        }
        return out
    }

    static func text(_ ip: UInt32) -> String { "\(ip >> 24).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)" }

    /// Every address on the same Wi-Fi network, up to about a thousand.
    static func neighbors() -> [UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var out: [UInt32] = []
        var at = list
        while let i = at {
            at = i.pointee.ifa_next
            guard let a = i.pointee.ifa_addr, let m = i.pointee.ifa_netmask, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: i.pointee.ifa_name)
            func ip(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            if name == "lo" { out.append(0x7F000001); continue } // Only matters in PC tests
            guard name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("eth") else { continue }
            let me = ip(a), mask = max(ip(m), 0xFFFFFC00) // /22 at most
            let first = me & mask, last = first | ~mask
            guard last > first + 1 else { continue }
            for x in (first + 1)..<last where x != me && !out.contains(x) { out.append(x) }
        }
        return out
    }
}
