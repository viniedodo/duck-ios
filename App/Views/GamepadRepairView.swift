import DuckCore
import SwiftUI

/// 上游 static/gamepad-repair.js「手柄连接 / 修复」面板的原生版。
struct GamepadRepairView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var pair = false
    @State private var sudo = ""
    @State private var confirmPair = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("打开 Nova 2 Lite，保持 **A+HOME** 模式，松开摇杆和按键。正常连接保留原配对，按层恢复缺失的输入服务；已连接时直接返回。")
                    TextField("手柄 MAC（可留空自动识别）", text: $address, prompt: Text("例如 53:81:7F:20:AE:AB"))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.body.monospaced())
                    Toggle("首次／重新配对：手柄已进入配对模式，机身有支撑；允许卸力，并删除所选手柄已有的配对", isOn: $pair)
                } footer: {
                    Text("仅首次／重新配对会暂停实体输入并卸力。慢闪时按住 HOME+截图键 2–3 秒进入配对；手机连接服务只恢复原状态。")
                }
                .disabled(blocked)

                Section {
                    if model.repair.needsPassword || !model.hasSudoPassword {
                        SecureField("Zero sudo 密码", text: $sudo)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Toggle("记住到本机钥匙串", isOn: $model.rememberSudoInKeychain)
                    if model.hasSudoPassword {
                        Button("清除已记住的 sudo 密码", role: .destructive) { model.forgetSudoPassword() }
                    }
                } header: { Text("sudo 权限") } footer: {
                    Text("手柄修复需要 root（与电脑中控相同）。密码只通过 SSH 的标准输入交给 sudo，不出现在命令行或日志里；默认只在 App 本次运行期间记住，勾选后才存入钥匙串。留空时先尝试免密 sudo。")
                }

                Section {
                    if model.repair.running {
                        HStack { ProgressView(); Text(model.repair.current?.message ?? "正在提交修复…").font(.footnote) }
                        Button("停止等待", role: .cancel) { model.cancelRepairWait() }
                    } else {
                        Button(pair ? "开始配对" : "连接／修复") {
                            if pair { confirmPair = true } else { start() }
                        }
                        .disabled(blocked)
                    }
                    Text("执行一次，不自动重试或重启 Zero").font(.caption).foregroundStyle(.secondary)
                    if let e = model.repair.error {
                        Text(e).font(.footnote).foregroundStyle(model.repair.needsPassword ? Color.orange : Color.red)
                    }
                    if let r = model.repair.receipt {
                        Label(r.message, systemImage: r.completed && r.phase == "ready" ? "checkmark.circle.fill"
                              : r.phase == "pair_required" ? "exclamationmark.circle" : "xmark.octagon")
                            .foregroundStyle(r.completed && r.phase == "ready" ? Color.green : (r.completed ? Color.orange : Color.red))
                            .font(.footnote)
                        ForEach(r.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    }
                    if !model.isConnected { Text("先连接 Zero 的 SSH，再开始修复。").font(.footnote).foregroundStyle(.secondary) }
                }

                Section("核对结果") {
                    Text(evidenceText).font(.caption)
                    ForEach(model.repair.steps.filter { $0.status != "waiting" }, id: \.phase) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(p.title) · \(statusText(p.status))").font(.caption.weight(.semibold))
                                .foregroundStyle(p.status == "failed" ? Color.red : (p.status == "success" ? Color.green : Color.orange))
                            Text(p.message).font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("手柄连接修复")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("收起") { dismiss() } } }
            .confirmationDialog("首次／重新配对", isPresented: $confirmPair, titleVisibility: .visible) {
                Button("机身已托住，开始配对", role: .destructive) { start() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会暂停实体手柄输入，并让 robotd 卸力（所有关节断电，鸭子会瘫倒，完成后不会自动 HOME）；随后删除所选手柄的旧配对、重启蓝牙适配器电源并重新扫描配对。请先用手托住鸭子，并让手柄进入配对模式。")
            }
            .onChange(of: model.repair.pairSucceeded) { if $0 { pair = false } }
        }
    }

    private var blocked: Bool { !model.isConnected || model.repair.running }

    private func start() {
        let typed = sudo
        model.startRepair(address: address, operation: pair ? .pair : .repair, enteredPassword: typed)
        sudo = ""
    }

    private func statusText(_ s: String) -> String { s == "success" ? "成功" : s == "failed" ? "失败" : "提示" }

    private var evidenceText: String {
        let r = model.repair.receipt?.evidence ?? model.repair.evidence
        func yes(_ v: Bool?) -> String { v == true ? "已确认" : v == false ? "未就绪" : "未核对" }
        guard let r else { return "尚未执行连接核对" }
        let bridge: Bool? = (r.virtual == nil && r.bridgeActive == nil) ? nil : (r.virtual == true && r.bridgeActive == true)
        return "\(model.repair.running ? "本次核对" : "上次核对")：\(r.address.flatMap { $0.isEmpty ? nil : $0 } ?? "目标手柄") · 蓝牙 \(yes(r.bluetoothConnected)) · 实体输入 \(yes(r.physical)) · Xbox 桥接 \(yes(bridge)) · padd 打开 Xbox \(yes(r.paddOpen))"
    }
}
