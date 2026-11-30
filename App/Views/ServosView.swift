import DuckCore
import SwiftUI

struct ServosView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if !model.isConnected {
                    NotConnectedHint()
                } else if let bus = model.bus {
                    list(bus)
                } else {
                    ProgressView("等待 robot.busStatus")
                }
            }
            .navigationTitle("舵机")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let bus = model.bus {
                        ShareLink(item: bus.csv(), preview: SharePreview("servos.csv")) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .onAppear { model.setBusFast(true) }
        .onDisappear { model.setBusFast(false) }
        .onChange(of: model.isConnected) { if $0 { model.setBusFast(true) } }
    }

    private func list(_ bus: BusStatusReport) -> some View {
        List {
            Section {
                KV(k: "模式", v: bus.isCommissioning ? "调试（commissioning）" : (bus.mode ?? "运动"))
                if let p = bus.phase { KV(k: "阶段", v: p) }
                KV(k: "已 HOME", v: Fmt.bool(bus.homed))
                KV(k: "策略启用", v: Fmt.bool(bus.policyEnabled))
                if let t = bus.torqueState { KV(k: "扭矩", v: t + (bus.torqueConfirmed == true ? "（已确认）" : "")) }
                KV(k: "采样年龄", v: Fmt.num(bus.sampleAgeMS, 0, unit: " ms"))
                if let at = model.lastBusAt { KV(k: "更新于", v: at.formatted(date: .omitted, time: .standard)) }
            } footer: {
                Text("只读监控：数值来自 robot.busStatus（与上游中控「舵机状态」相同）。校准、编号、测试模式会写舵机 EEPROM，本 App 不提供。")
            }
            Section("15 个关节") {
                ForEach(bus.servos) { s in ServoRowView(s: s) }
            }
        }
    }
}

private struct ServoRowView: View {
    let s: ServoRow
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                StatusDot(up: s.present ? (s.fresh ?? true) : false)
                Text("\(s.id) · \(s.label)").font(.subheadline.weight(.semibold))
                Spacer()
                if s.calibrated == false { Text("未校准").font(.caption).foregroundStyle(.orange) }
                if !s.present { Text("无响应").font(.caption).foregroundStyle(.red) }
            }
            HStack(spacing: 12) {
                cell("角度", Fmt.num(s.angleDeg, 1, unit: "°"))
                cell("目标", Fmt.num(s.targetDeg, 1, unit: "°"))
                cell("位置", Fmt.int(s.positionRaw))
                cell("速度", Fmt.num(s.velocityRPM, 1, unit: "rpm"))
            }
            HStack(spacing: 12) {
                cell("电压", Fmt.num(s.voltageV, 1, unit: "V"))
                cell("温度", Fmt.num(s.temperatureC, 0, unit: "°C"), warn: (s.temperatureC ?? 0) >= 60)
                cell("电流", Fmt.num(s.currentMA, 0, unit: "mA"))
                cell("负载", Fmt.num(s.loadRaw, 0))
            }
        }
        .padding(.vertical, 2)
    }

    private func cell(_ k: String, _ v: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.caption.monospacedDigit()).foregroundStyle(warn ? Color.red : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
