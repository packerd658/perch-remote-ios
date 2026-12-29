import SwiftUI
import UIKit

/// Four arrows around an OK button. Hold an arrow to keep going, or hold OK for an app's menu.
struct DpadView: View {
    @EnvironmentObject private var model: RemoteModel
    @State private var down: Character?
    @State private var held = false
    @State private var press = 0
    private let sideX: [CGFloat] = [1, 0, -1, 0], sideY: [CGFloat] = [0, 1, 0, -1]

    var body: some View {
        GeometryReader { g in
            let big = min(min(g.size.width, g.size.height) / 2 - 10, 165), small = big * 0.38
            let mid = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            ZStack {
                Circle().fill(Color.key).frame(width: big * 2, height: big * 2)
                ForEach(Array("rdlu").indices, id: \.self) { i in
                    let way = Array("rdlu")[i]
                    Wedge(index: i).fill(down == way ? Color.pressed : .clear).frame(width: big * 2, height: big * 2)
                    Image(systemName: ["chevron.right", "chevron.down", "chevron.left", "chevron.up"][i])
                        .font(.system(size: 22, weight: .semibold))
                        .offset(x: sideX[i] * (big + small) / 2, y: sideY[i] * (big + small) / 2)
                }
                Circle().fill(Color.pad).frame(width: small * 2 + 10, height: small * 2 + 10)
                Circle().fill(down == "o" ? Color.amber.opacity(0.8) : Color.amber).frame(width: small * 2, height: small * 2)
                Text("OK").font(.system(size: small * 0.5, weight: .semibold)).foregroundColor(.ink)
            }
            .position(mid)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if down == nil { begin(at(v.startLocation, mid, big, small)) } }
                .onEnded { _ in finish() })
        }
        .onDisappear { press += 1; down = nil }
        .accessibilityElement()
        .accessibilityLabel("D-pad")
    }

    private func at(_ p: CGPoint, _ c: CGPoint, _ big: CGFloat, _ small: CGFloat) -> Character? {
        let d = hypot(p.x - c.x, p.y - c.y)
        if d <= small * 1.08 { return "o" }
        if d > big * 1.2 { return nil }
        let turn = atan2(p.y - c.y, p.x - c.x) * 180 / .pi + 405
        return Array("rdlu")[Int(turn / 90) % 4]
    }

    private func begin(_ w: Character?) {
        guard let w = w else { return }
        down = w
        held = false
        press += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if w != "o" { model.send("D\(w)") }
        again(press, w, after: w == "o" ? 0.55 : 0.42)
    }

    private func again(_ mine: Int, _ w: Character, after: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            guard press == mine, down == w else { return }
            held = true
            if w == "o" {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                model.send("L")
            } else {
                model.quietly("R\(w)")
                again(mine, w, after: 0.19)
            }
        }
    }

    private func finish() {
        if down == "o" && !held { model.send("Y") }
        down = nil
        press += 1
    }
}

private struct Wedge: Shape {
    let index: Int
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        p.move(to: c)
        p.addArc(center: c, radius: r.width / 2, startAngle: .degrees(Double(index) * 90 - 45),
                 endAngle: .degrees(Double(index) * 90 + 45), clockwise: false)
        p.closeSubpath()
        return p
    }
}
