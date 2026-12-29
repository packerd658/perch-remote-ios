import SwiftUI
import UIKit

/// The touchpad.
struct PadView: UIViewRepresentable {
    let model: RemoteModel
    func makeUIView(context: Context) -> Pad { Pad(model) }
    func updateUIView(_ v: Pad, context: Context) { }
}

final class Pad: UIView {
    private let model: RemoteModel
    private let dot = UIView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
    private let bump = UIImpactFeedbackGenerator(style: .medium), tick = UIImpactFeedbackGenerator(style: .light)
    private var fingers: [UITouch] = []
    private var last = CGPoint.zero
    private var travel: CGFloat = 0
    private var downAt: TimeInterval = 0, lastAt: TimeInterval = 0
    private var two = false, holding = false, moved = false
    private var timer: Timer?

    init(_ m: RemoteModel) {
        model = m
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = UIColor(red: 0.086, green: 0.110, blue: 0.157, alpha: 1)
        layer.cornerRadius = 24
        clipsToBounds = true
        dot.backgroundColor = UIColor(red: 1, green: 0.706, blue: 0.329, alpha: 0.25)
        dot.layer.cornerRadius = 30
        dot.isUserInteractionEnabled = false
        dot.isHidden = true
        addSubview(dot)
        isAccessibilityElement = true
        accessibilityLabel = "Touchpad"
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func middle() -> CGPoint {
        let p = fingers.prefix(2).map { $0.location(in: self) }
        guard let a = p.first else { return last }
        return p.count > 1 ? CGPoint(x: (a.x + p[1].x) / 2, y: (a.y + p[1].y) / 2) : a
    }

    private func drawDot() {
        dot.isHidden = fingers.isEmpty
        dot.center = last
        dot.transform = holding ? CGAffineTransform(scaleX: 1.4, y: 1.4) : .identity
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let first = fingers.isEmpty
        fingers.append(contentsOf: touches)
        last = middle()
        if first {
            two = false; holding = false; moved = false
            travel = 0
            downAt = touches.first?.timestamp ?? 0
            lastAt = downAt
            bump.prepare()
            timer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in self?.hold() }
        }
        if fingers.count > 1 {
            timer?.invalidate()
            if !holding { two = true }
        }
        drawDot()
    }

    private func hold() {
        guard !fingers.isEmpty, !moved, !two else { return }
        holding = true
        bump.impactOccurred()
        model.send("B")
        drawDot()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let p = middle(), now = touches.first?.timestamp ?? lastAt
        let dx = p.x - last.x, dy = p.y - last.y, d = hypot(dx, dy)
        travel += d
        if !moved && travel < 7 { return } // Ignore a finger that is only settling
        if !moved { moved = true; timer?.invalidate() }
        if two {
            if fingers.count > 1 { model.scroll(Double(dx) * 3.2, Double(dy) * 3.2) }
        } else {
            // Slow finger = fine control, quick finger = big jumps
            let speed = Double(d) / max(1, (now - lastAt) * 1000)
            let gain = 1.5 + 3 * max(0, min(1, (speed - 0.08) / 0.9))
            model.move(Double(dx) * gain, Double(dy) * gain)
        }
        last = p
        lastAt = now
        drawDot()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let at = touches.first?.timestamp ?? 0
        fingers.removeAll { touches.contains($0) }
        guard fingers.isEmpty else { last = middle(); drawDot(); return }
        timer?.invalidate()
        if holding { model.quietly("E") } else if !two && !moved && at - downAt < 0.42 { tick.impactOccurred(); model.send("C") }
        holding = false
        drawDot()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.removeAll { touches.contains($0) }
        guard fingers.isEmpty else { last = middle(); return }
        timer?.invalidate()
        if holding { model.quietly("E") }
        holding = false
        drawDot()
    }
}
