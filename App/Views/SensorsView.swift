import DuckCore
import SwiftUI

struct SensorsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if model.isConnected { content } else { NotConnectedHint() }
            }
            .navigationTitle("传感器")
        }
        .onAppear { model.setTof(true) }
        .onDisappear { model.setTof(false) }
        .onChange(of: model.isConnected) { if $0 { model.setTof(true) } }
    }

    private var content: some View {
        List {
            Section("IMU 姿态 · robot.state") {
                if let s = model.state, let rp = s.rollPitchDeg {
                    HorizonView(roll: rp.roll, pitch: rp.pitch).frame(height: 140)
                    KV(k: "横滚 / 俯仰", v: "\(Fmt.num(rp.roll, 1, unit: "°")) / \(Fmt.num(rp.pitch, 1, unit: "°"))")
                    KV(k: "重力向量", v: (s.gravity ?? []).map { String(format: "%.2f", $0) }.joined(separator: ", "))
                    if let g = s.imuGyro { KV(k: "角速度 rad/s", v: g.map { String(format: "%.2f", $0) }.joined(separator: ", ")) }
                    KV(k: "倒地", v: Fmt.bool(s.fallen))
                } else {
                    Text("等待姿态流").foregroundStyle(.secondary)
                }
            }
            Section {
                if let sub = model.tofSubscription, !sub.accepted {
                    Text("tofd 未接受订阅：\(sub.unavailable ?? "传感器不可用")").foregroundStyle(.orange)
                }
                if let f = model.tof {
                    TofGrid(frame: f)
                    KV(k: "有效区域", v: "\(f.validCount) / \(f.rows * f.cols)")
                    KV(k: "最近 / 最远", v: "\(Fmt.int(f.nearestMM, unit: " mm")) / \(Fmt.int(f.farthestMM, unit: " mm"))")
                    KV(k: "帧号", v: "\(f.seq)")
                } else {
                    Text("等待 tof.frame").foregroundStyle(.secondary)
                }
            } header: {
                Text("头部 ToF · tof.stream")
            } footer: {
                Text("只有状态码 5 / 9 且距离 > 0 的区域视为有效（与上游 ai_tof.py 相同），无效区域显示为灰色。")
            }
        }
    }
}

struct HorizonView: View {
    let roll: Double
    let pitch: Double
    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            ZStack {
                Rectangle().fill(Color.blue.opacity(0.25))
                Rectangle().fill(Color.brown.opacity(0.45))
                    .frame(width: g.size.width * 3, height: h * 2)
                    .offset(y: h + CGFloat(max(-45, min(45, pitch))) / 45 * h / 2)
                    .rotationEffect(.degrees(-roll))
                Rectangle().fill(Color.yellow).frame(width: 60, height: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct TofGrid: View {
    let frame: TofFrameData
    var body: some View {
        let cols = max(frame.cols, 1)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: cols), spacing: 2) {
            ForEach(Array(frame.distanceMM.enumerated()), id: \.offset) { _, mm in
                ZStack {
                    Rectangle().fill(color(mm))
                    Text(mm.map { "\($0)" } ?? "—").font(.system(size: 9).monospacedDigit()).foregroundStyle(.white)
                }
                .aspectRatio(1, contentMode: .fit)
            }
        }
    }

    private func color(_ mm: Int?) -> Color {
        guard let mm else { return .gray.opacity(0.5) }
        let t = min(max(Double(mm) / 2000, 0), 1) // 近 = 红，远 = 蓝
        return Color(hue: 0.66 * t, saturation: 0.85, brightness: 0.85)
    }
}
