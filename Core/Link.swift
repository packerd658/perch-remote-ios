import Foundation

/// What the link tells the screen. Called from background threads.
protocol LinkEvents: AnyObject {
    func status(_ text: String, connected: Bool)
    /// Ask for the code on the TV. `problem` is nil the first time.
    func needCode(tv: String, problem: String?)
    func message(_ m: String)
    func apps(_ list: String)
    /// The TV has a text box selected.
    func keyboard()
    /// What that box says now.
    func text(_ now: String)
    /// Saves the pairing. Nil means forget it.
    func save(_ tv: Saved?)
}

struct Saved: Codable, Equatable { var id: String; var host: String; var secret: Data }

/// Finds the TV, stays connected and sends what your fingers do.
final class Link {
    private weak var events: LinkEvents?
    private let myId, myName: String
    private let port: Int
    private let lock = NSCondition()

    // Everything below is guarded by the lock.
    private var saved: Saved?
    private var typedHost: String?
    private var turn = 0            // Goes up on every start and stop, so old threads know to quit
    private var running = false
    private var answer: String?
    private var out: [String] = []
    private var mx = 0.0, my = 0.0, sx = 0.0, sy = 0.0
    private var live: Wire?

    init(events: LinkEvents, myId: String, myName: String, port: Int = Wire.port, saved: Saved?) {
        self.events = events
        self.myId = myId
        self.myName = myName
        self.port = port
        self.saved = saved
    }

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    func start() {
        let mine: Int? = locked {
            if running { return nil }
            running = true
            turn += 1
            return turn
        }
        guard let t = mine else { return }
        let th = Thread { [weak self] in self?.work(t) }
        th.name = "perch-link"
        th.start()
    }

    func stop() {
        locked {
            running = false
            turn += 1
            live?.plug.hangUp()
            live = nil
            clear()
            lock.broadcast()
        }
    }

    /// An empty answer means "search again".
    func code(_ c: String) { locked { answer = c; lock.broadcast() } }

    func useAddress(_ h: String) {
        let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
        locked { typedHost = t.isEmpty ? nil : t; again() }
    }

    func forget() {
        locked { saved = nil; typedHost = nil; again() }
        events?.save(nil)
    }

    private func again() { answer = ""; live?.plug.hangUp(); lock.broadcast() }

    private func isMine(_ t: Int) -> Bool { locked { running && turn == t } }

    private func nap(_ t: Int, _ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        lock.lock()
        while running && turn == t && lock.wait(until: end) { }
        lock.unlock()
    }

    // MARK: connecting

    private func work(_ t: Int) {
        var problem: String?
        while isMine(t) {
            let (tv, typed) = locked { (saved, typedHost) }
            var wasLive = false
            do {
                if let tv = tv { try back(t, tv, typed, &wasLive) } else { problem = try pair(t, typed, problem, &wasLive) }
            } catch LinkError.refused {
                guard isMine(t) else { return }
                locked { saved = nil }
                events?.save(nil)
                problem = "The TV doesn't remember this phone. Pair it again."
            } catch {
                guard isMine(t) else { return }
                // After a hiccup, try again right away before saying anything.
                if wasLive { continue }
                events?.status("Looking for your TV", connected: false)
                nap(t, 1.2)
            }
        }
    }

    private func pair(_ t: Int, _ typed: String?, _ problem: String?, _ wasLive: inout Bool) throws -> String? {
        events?.status("Looking for your TV", connected: false)
        var host = typed, name = "your TV"
        if host == nil {
            guard let f = Client.search(port: port).first else {
                if isMine(t) { events?.status("No TV found. Is it on the same Wi-Fi?", connected: false) }
                nap(t, 1.5)
                return problem
            }
            host = f.host
            name = f.name
        }
        guard isMine(t), let h = host else { return problem }
        locked { answer = nil }
        events?.status("Found \(name)", connected: false)
        events?.needCode(tv: name, problem: problem)
        lock.lock()
        while answer == nil && running && turn == t { lock.wait() }
        let c = answer ?? ""
        answer = nil
        lock.unlock()
        guard isMine(t) else { return problem }
        if c.isEmpty { return nil }
        events?.status("Pairing", connected: false)
        do {
            let p = try Client.connect(host: h, port: port, myId: myId, myName: myName, code: c, secret: nil)
            let tv = Saved(id: p.id, host: h, secret: p.secret)
            locked { saved = tv }
            events?.save(tv)
            try talk(t, p.wire, &wasLive)
            return nil
        } catch LinkError.refused(let why) {
            return why == "CLOSED" ? "Open Perch Receiver on the TV first." : "That code didn't match. Check the TV for the current one."
        }
    }

    private func back(_ t: Int, _ tv: Saved, _ typed: String?, _ wasLive: inout Bool) throws {
        let h = typed ?? tv.host
        var p: PairedTV?
        do {
            p = try Client.connect(host: h, port: port, myId: myId, myName: myName, code: nil, secret: tv.secret)
        } catch LinkError.refused(let why) {
            // A different device may be using the old address now. Don't forget the TV because of it.
            if Client.search(port: port).contains(where: { $0.host == h && $0.id == tv.id }) { throw LinkError.refused(why) }
        } catch { }
        if p == nil {
            // The router may have given the TV a new address.
            guard isMine(t) else { return }
            events?.status("Looking for your TV", connected: false)
            if let f = Client.search(port: port).first(where: { $0.id == tv.id }) {
                p = try Client.connect(host: f.host, port: port, myId: myId, myName: myName, code: nil, secret: tv.secret)
                let moved = Saved(id: tv.id, host: f.host, secret: tv.secret)
                locked { saved = moved }
                events?.save(moved)
            }
        }
        guard let ok = p else { throw LinkError.broken("not found") }
        try talk(t, ok.wire, &wasLive)
    }

    private func talk(_ t: Int, _ w: Wire, _ wasLive: inout Bool) throws {
        let go: Bool = locked {
            guard running && turn == t else { return false }
            live = w
            clear()
            return true
        }
        guard go else { return }
        wasLive = true
        w.plug.timeout(ms: 15000)
        events?.status("Connected to your TV", connected: true)
        let sender = Thread { [weak self] in self?.sendLoop(w) }
        sender.name = "perch-send"
        sender.start()
        defer {
            w.plug.hangUp()
            locked { if live === w { live = nil }; lock.broadcast() }
        }
        var current = false
        while isMine(t) {
            let s = try w.read()
            guard let kind = s.first else { continue }
            let rest = String(s.dropFirst())
            switch kind {
            case "v": current = true
            case "k": events?.keyboard()
            case "t": events?.text(rest)
            case "m": events?.message(rest)
            case "a":
                events?.apps(rest)
                if !current { events?.message("Update Perch Receiver on the TV to use the D-pad and keyboard") }
            default: break
            }
        }
    }

    // MARK: sending

    private func clear() { out.removeAll(); mx = 0; my = 0; sx = 0; sy = 0 }

    private func flushMotion() {
        func n(_ v: Double) -> Int { Int((max(-4000, min(4000, v)) * 100).rounded()) }
        if n(mx) != 0 || n(my) != 0 { out.append("M\(n(mx)),\(n(my))") }
        if n(sx) != 0 || n(sy) != 0 { out.append("S\(n(sx)),\(n(sy))") }
        mx = 0; my = 0; sx = 0; sy = 0
    }

    private func sendLoop(_ w: Wire) {
        var pinged = Date()
        while true {
            // Check in every 3 seconds, busy or not. The TV only answers these check-ins.
            lock.lock()
            var next: String?
            while next == nil {
                if live !== w { lock.unlock(); return }
                if out.isEmpty { flushMotion() }
                if Date().timeIntervalSince(pinged) >= 3 { next = "P"; pinged = Date() }
                else if !out.isEmpty { next = out.removeFirst() }
                else { _ = lock.wait(until: pinged.addingTimeInterval(3)) }
            }
            lock.unlock()
            do { try w.send(next!) } catch { w.plug.hangUp(); return }
        }
    }

    /// Returns false when nothing is connected.
    @discardableResult func send(_ s: String) -> Bool {
        locked {
            guard live != nil else { return false }
            flushMotion() // A tap must land after the movement that came before it.
            out.append(s)
            lock.broadcast()
            return true
        }
    }

    /// Typing sends the whole line each time, so only the newest version matters.
    @discardableResult func type(_ line: String) -> Bool {
        locked {
            guard live != nil else { return false }
            if let l = out.last, l.hasPrefix("T") { out.removeLast() }
            out.append("T" + line)
            lock.broadcast()
            return true
        }
    }

    func move(_ dx: Double, _ dy: Double) { locked { if live != nil { mx += dx; my += dy; lock.broadcast() } } }
    func scroll(_ dx: Double, _ dy: Double) { locked { if live != nil { sx += dx; sy += dy; lock.broadcast() } } }
}
