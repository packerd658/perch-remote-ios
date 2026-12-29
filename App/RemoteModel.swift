import SwiftUI
import UIKit
import Security

struct TVApp: Identifiable { let id: String; let name: String }

/// Joins the screen to the link. Published values only change on the main thread.
final class RemoteModel: ObservableObject, LinkEvents {
    @Published var statusText = "Looking for your TV"
    @Published var connected = false
    @Published var tvApps: [TVApp] = []
    @Published var toast: String?
    @Published var askingCode = false
    @Published var codeTitle = ""
    @Published var codeMessage = ""
    @Published var typing = false
    @Published var line = ""
    @Published var arrows = UserDefaults.standard.bool(forKey: "arrows") {
        didSet { UserDefaults.standard.set(arrows, forKey: "arrows") }
    }

    private var link: Link!
    private var filling = false
    private var toastCount = 0

    init() {
        let d = UserDefaults.standard
        let me = d.string(forKey: "me") ?? Wire.randomId()
        d.set(me, forKey: "me")
        link = Link(events: self, myId: me, myName: UIDevice.current.model, saved: Keep.load())
    }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        link.start()
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        link.stop()
        askingCode = false
        connected = false
        statusText = "Looking for your TV"
    }

    // MARK: from the link

    private func main(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }

    func status(_ text: String, connected on: Bool) {
        main {
            self.statusText = text
            self.connected = on
            if on { self.askingCode = false } else { self.closeKeyboard() }
        }
    }

    func needCode(tv: String, problem: String?) {
        main {
            self.codeTitle = "Pair with \(tv)"
            self.codeMessage = (problem.map { $0 + "\n\n" } ?? "") + "Open Perch Receiver on the TV and type the code it shows."
            self.askingCode = true
        }
    }

    func message(_ m: String) { main { self.say(m) } }

    func apps(_ list: String) {
        let p = list.components(separatedBy: "\t")
        let all = stride(from: 0, to: p.count - 1, by: 2).map { TVApp(id: p[$0], name: p[$0 + 1]) }
        main { self.tvApps = all }
    }

    func keyboard() { main { self.openKeyboard() } }

    func text(_ now: String) {
        main {
            // Don't overwrite anything typed while the answer was on its way.
            guard self.typing, self.line.isEmpty, !now.isEmpty else { return }
            self.filling = true
            self.line = now
        }
    }

    func save(_ tv: Saved?) { Keep.save(tv) }

    // MARK: from the screen

    func send(_ s: String) { if !link.send(s) { say("Not connected to your TV yet") } }
    func quietly(_ s: String) { link.send(s) }
    func move(_ dx: Double, _ dy: Double) { link.move(dx, dy) }
    func scroll(_ dx: Double, _ dy: Double) { link.scroll(dx, dy) }

    func answer(_ code: String) {
        askingCode = false
        link.code(code.filter { ("0"..."9").contains($0) })
    }

    func useAddress(_ a: String) { askingCode = false; link.useAddress(a) }
    func forget() { askingCode = false; link.forget() }

    func openKeyboard() {
        guard connected else { say("Not connected to your TV yet"); return }
        guard !typing else { return }
        line = ""
        typing = true
        link.send("G")
    }

    func closeKeyboard() {
        guard typing else { return }
        typing = false
        filling = !line.isEmpty
        line = "" // It may have been a password
    }

    func typed(_ s: String) {
        if filling { filling = false; return }
        if typing { link.type(s) }
    }

    func enter() { send("N"); closeKeyboard() }

    func say(_ s: String) {
        toast = s
        toastCount += 1
        let mine = toastCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if self.toastCount == mine { self.toast = nil } }
    }
}

/// Keeps the pairing secret in the iPhone's Keychain.
enum Keep {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "perch-remote",
        kSecAttrAccount as String: "tv",
    ]

    static func load() -> Saved? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: d)
    }

    static func save(_ tv: Saved?) {
        SecItemDelete(query as CFDictionary)
        guard let tv = tv, let d = try? JSONEncoder().encode(tv) else { return }
        var q = query
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
