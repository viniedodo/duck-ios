import DuckCore
import SwiftUI

enum Fmt {
    static func num(_ v: Double?, _ digits: Int = 1, unit: String = "") -> String {
        guard let v, v.isFinite else { return "—" }
        return String(format: "%.\(digits)f", v) + unit
    }
    static func int(_ v: Int?, unit: String = "") -> String { v.map { "\($0)\(unit)" } ?? "—" }
    static func bool(_ v: Bool?, yes: String = "是", no: String = "否") -> String { v.map { $0 ? yes : no } ?? "—" }
    static func bytes(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: "%.0f MB", v / 1_048_576)
    }
    static func duration(_ s: Double?) -> String {
        guard let s else { return "—" }
        let m = Int(s) / 60, h = m / 60
        return h > 0 ? "\(h) 小时 \(m % 60) 分" : "\(m) 分 \(Int(s) % 60) 秒"
    }
}

struct KV: View {
    let k: String
    let v: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(v).multilineTextAlignment(.trailing).font(.body.monospacedDigit()).textSelection(.enabled)
        }
    }
}

struct StatusDot: View {
    let up: Bool?
    var body: some View {
        Circle().fill(up == nil ? Color.gray : (up! ? Color.green : Color.red)).frame(width: 9, height: 9)
    }
}

/// 所有页面顶部常驻的停止条。
struct StopBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            StatusDot(up: model.isConnected)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isConnected ? "\(model.settings.username)@\(model.settings.host)" : "未连接")
                    .font(.footnote.weight(.semibold))
                Text(model.lastStopResult ?? "STOP = 速度归零 + robot.stop；不是卸力，也不是物理急停")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button(action: { model.stop() }) {
                Text("STOP").font(.title3.weight(.heavy)).frame(minWidth: 92, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityLabel("停止移动")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

struct NotConnectedHint: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle)
            Text("先在「连接」页连接 Zero").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
