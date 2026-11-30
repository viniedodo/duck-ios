import DuckCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("连接") {
                    HStack {
                        StatusDot(up: model.isConnected)
                        Text(phaseText)
                        Spacer()
                        if model.phase == .connecting { ProgressView() }
                    }
                    if model.isConnected {
                        Button("断开", role: .destructive) { model.disconnect() }
                    } else {
                        Button("连接 \(model.settings.username)@\(model.settings.host)") { model.connect() }
                            .disabled(model.phase == .connecting)
                    }
                    NavigationLink("连接设置") { ConnectView() }
                    NavigationLink("系统日志（\(model.logs.count)）") { LogView() }
                }

                if model.isConnected {
                    healthSection
                    stateSection
                    policySection
                    systemSection
                    linkSection
                }
            }
            .navigationTitle("Microduck 中控")
            .refreshable { model.refreshCatalog() }
        }
    }

    private var phaseText: String {
        switch model.phase {
        case .idle: return "未连接"
        case .connecting: return "连接中…"
        case .connected: return "已连接"
        case .failed(let why): return why
        }
    }

    @ViewBuilder private var healthSection: some View {
        Section("链路与安全 · robot.health") {
            if let h = model.health {
                KV(k: "健康", v: h.healthy == true ? (h.degraded ? "降级运行" : "正常") : (h.healthy == false ? "异常" : "—"))
                if let r = h.reason { KV(k: "原因", v: r) }
                KV(k: "电池", v: "\(Fmt.num(h.batteryVolts, 2, unit: " V")) · \(Fmt.num(h.batteryPercent, 0, unit: "%"))")
                KV(k: "最热舵机", v: "\(h.hottestMotor ?? "—") \(Fmt.num(h.motorMaxC, 1, unit: " °C"))（均值 \(Fmt.num(h.motorMeanC, 1, unit: " °C"))）")
                KV(k: "CPU 温度", v: Fmt.num(h.cpuTempC, 1, unit: " °C") + (h.cpuThrottled == true ? " · 降频" : ""))
                KV(k: "控制循环", v: "\(Fmt.num(h.loopAchievedHz, 1)) / \(Fmt.num(h.loopTargetHz, 0)) Hz · 丢拍 \(Fmt.int(h.loopMissed))")
                KV(k: "总线连续错误", v: Fmt.int(h.busConsecutiveErrors))
                KV(k: "IMU", v: h.imuReady == true ? (h.imuFrozen == true ? "数据冻结" : "就绪") : "未就绪")
            } else {
                Text("等待官方健康响应").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var stateSection: some View {
        Section("运动状态 · robot.state") {
            if let s = model.state {
                KV(k: "当前策略", v: s.policy ?? "—")
                KV(k: "倒地 / 卸力", v: "\(Fmt.bool(s.fallen)) / \(Fmt.bool(s.limp))")
                KV(k: "请求速度", v: vec(s.requested))
                KV(k: "实际速度", v: vec(s.applied))
                if !s.limitedBy.isEmpty { KV(k: "限幅原因", v: s.limitedBy.joined(separator: "、")) }
                KV(k: "循环", v: "\(Fmt.num(s.loopHz, 1)) Hz · 丢拍 \(Fmt.int(s.loopMissed))")
                KV(k: "里程计", v: "\(vec(s.odomPosition)) · θ \(Fmt.num(s.odomYaw.map { $0 * 180 / .pi }, 1, unit: "°"))")
            } else {
                Text("等待姿态流").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var policySection: some View {
        Section("模型与技能 · robot.policies / robot.skills") {
            if let p = model.policies {
                KV(k: "驱动模式", v: p.mode ?? "—")
                KV(k: "策略启用", v: Fmt.bool(p.enabled))
                KV(k: "已 HOME", v: Fmt.bool(p.homed))
                KV(k: "坐下", v: Fmt.bool(p.sitting))
                if let e = p.changeError { KV(k: "切换错误", v: e) }
                ForEach(p.slots) { slot in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(slot.slot).font(.subheadline.weight(.semibold))
                        Text(slot.path ?? "未安装").font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let e = slot.error { Text(e).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
            if let k = model.skills {
                KV(k: "技能", v: k.allNames.joined(separator: "、"))
            }
        }
    }

    @ViewBuilder private var systemSection: some View {
        Section("Zero 系统") {
            if let s = model.system {
                KV(k: "主机名", v: s.hostname ?? "—")
                KV(k: "运行时间", v: Fmt.duration(s.uptimeS))
                KV(k: "CPU", v: "\(Fmt.num(s.cpuPercent, 0, unit: "%")) · \(Fmt.num(s.cpuTempC, 1, unit: " °C"))")
                KV(k: "内存可用", v: "\(Fmt.bytes(s.memoryAvailable)) / \(Fmt.bytes(s.memoryTotal))")
                KV(k: "摄像头采集", v: s.cameraCapture ?? "—")
                KV(k: "实体手柄", v: s.physicalPadConnected ? s.gamepads.filter { !$0.isConsoleWebpad }.map(\.name).joined(separator: "、") : "未连接")
                ForEach(s.identities.keys.sorted(), id: \.self) { k in KV(k: k, v: s.identities[k] ?? "") }
            } else {
                Text("等待系统信息").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var linkSection: some View {
        Section("数据通道") {
            ForEach(LinkName.allCases, id: \.self) { n in
                HStack(alignment: .top) {
                    StatusDot(up: model.links[n]?.up)
                    VStack(alignment: .leading) {
                        Text(n.rawValue)
                        Text(model.links[n]?.detail ?? "未启动").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func vec(_ v: [Double]?) -> String {
        guard let v else { return "—" }
        return v.map { String(format: "%.2f", $0) }.joined(separator: ", ")
    }
}
