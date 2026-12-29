import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Glibc)
import Glibc
#endif

/// Something went wrong on the line. `refused` means the TV said no.
enum LinkError: Error {
    case refused(String)
    case broken(String)
}

/// A plain blocking socket. Used only from background threads.
final class Plug {
    private let fd: Int32
    private let lock = NSLock()
    private var open = true

    init(host: String, port: Int, timeoutMs: Int32) throws {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let a = list else { throw LinkError.broken("bad address") }
        defer { freeaddrinfo(list) }
        fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
        guard fd >= 0 else { throw LinkError.broken("no socket") }
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, size)
        #if !canImport(Glibc)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size)
        #endif
        // Connect without blocking, so a TV that's off doesn't hang for a minute.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var ok = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0
        if !ok && errno == EINPROGRESS {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&p, 1, timeoutMs) == 1 {
                var err: Int32 = 0
                var len = size
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                ok = err == 0
            }
        }
        _ = fcntl(fd, F_SETFL, flags)
        if !ok { shut(); throw LinkError.broken("can't connect") }
    }

    deinit { shut() }

    func timeout(ms: Int) {
        var t = timeval()
        t.tv_sec = .init(ms / 1000)
        t.tv_usec = .init((ms % 1000) * 1000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    func write(_ d: Data) throws {
        #if canImport(Glibc)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        let bytes = [UInt8](d)
        var at = 0
        while at < bytes.count {
            let n = bytes[at...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, flags) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw LinkError.broken("send") }
            at += n
        }
    }

    func read(_ count: Int) throws -> Data {
        var out = [UInt8](repeating: 0, count: count)
        var at = 0
        while at < count {
            let n = out[at...].withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw LinkError.broken("closed") }
            at += n
        }
        return Data(out)
    }

    /// Wakes any thread that is waiting on this socket. The number itself is freed only when nobody uses it.
    func hangUp() { shutdown(fd, 2) }

    private func shut() {
        lock.lock(); defer { lock.unlock() }
        if open { open = false; _ = close(fd) }
    }
}

/// The private, encrypted line to the TV. Matches Wire.java in Perch Receiver.
final class Wire {
    static let port = 47653
    static let ask = "PERCH?1", answer = "PERCH!1"

    let plug: Plug
    private let lock = NSLock()
    private var sendKey = SymmetricKey(size: .bits256), readKey = SymmetricKey(size: .bits256)
    private var sent: UInt64 = 0, got: UInt64 = 0

    init(_ p: Plug) { plug = p }

    func raw(_ d: Data) throws { try plug.write(Wire.big(UInt32(d.count)) + d) }

    func raw() throws -> Data {
        let n = try plug.read(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= 60000 else { throw LinkError.broken("bad size") }
        return n == 0 ? Data() : try plug.read(n)
    }

    func keys(send: Data, read: Data) {
        sendKey = SymmetricKey(data: send)
        readKey = SymmetricKey(data: read)
    }

    private static func nonce(_ n: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    func send(_ s: String) throws {
        lock.lock(); defer { lock.unlock() }
        let box = try AES.GCM.seal(Data(s.utf8), using: sendKey, nonce: Wire.nonce(sent))
        sent += 1
        try raw(box.ciphertext + box.tag)
    }

    func read() throws -> String {
        let d = try raw()
        guard d.count >= 16 else { throw LinkError.broken("too short") }
        let box = try AES.GCM.SealedBox(nonce: Wire.nonce(got), ciphertext: d.prefix(d.count - 16), tag: d.suffix(16))
        got += 1
        return String(decoding: try AES.GCM.open(box, using: readKey), as: UTF8.self)
    }

    // MARK: helpers

    static func big(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }

    static func mac(_ key: Data, _ parts: Data...) -> Data {
        var h = HMAC<SHA256>(key: SymmetricKey(data: key))
        for p in parts { h.update(data: big(UInt32(p.count))); h.update(data: p) }
        return Data(h.finalize())
    }

    static func join(_ parts: Data...) -> Data {
        var out = Data()
        for p in parts { out.append(UInt8(p.count >> 8 & 255)); out.append(UInt8(p.count & 255)); out.append(p) }
        return out
    }

    static func split(_ all: Data, _ count: Int) throws -> [Data] {
        let b = [UInt8](all)
        var at = 0
        var out: [Data] = []
        for _ in 0..<count {
            guard at + 2 <= b.count else { throw LinkError.broken("bad message") }
            let n = Int(b[at]) << 8 | Int(b[at + 1])
            at += 2
            guard at + n <= b.count else { throw LinkError.broken("bad message") }
            out.append(Data(b[at..<at + n]))
            at += n
        }
        return out
    }

    static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func randomId() -> String { (0..<8).map { _ in String(format: "%02x", Int(UInt8.random(in: 0...255))) }.joined() }
}
