import DuckCore
import SwiftUI

/// 触屏摇杆：输出 x 右正、y 上正，范围 [-1, 1]；松手回零。
struct JoystickView: View {
    let title: String
    let onChange: (StickState) -> Void
    @State private var knob: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = side / 2
            let knobR = side * 0.18
            ZStack {
                Circle().fill(Color.secondary.opacity(0.15))
                Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                Circle().stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3]))
                    .frame(width: side * 0.2, height: side * 0.2) // 死区 0.1
                Text(title).font(.caption).foregroundStyle(.secondary).offset(y: -radius + 14)
                Circle().fill(Color.accentColor)
                    .frame(width: knobR * 2, height: knobR * 2)
                    .offset(knob)
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                        var dx = g.location.x - c.x, dy = g.location.y - c.y
                        let limit = radius - knobR
                        let len = (dx * dx + dy * dy).squareRoot()
                        if len > limit, len > 0 { dx *= limit / len; dy *= limit / len }
                        knob = CGSize(width: dx, height: dy)
                        onChange(StickState(x: Double(dx / limit), y: Double(-dy / limit)))
                    }
                    .onEnded { _ in
                        knob = .zero
                        onChange(.zero)
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
