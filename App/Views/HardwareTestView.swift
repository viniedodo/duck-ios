import DuckCore
import SwiftUI

struct HardwareTestView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var confirmEnter = false

    var body: some View {
        Form {
            FeatureBanner()
            Section("说明") {
                Text("点击测试菜单，按提示停止总线并进入；转动 IMU 观察姿态，对 HAT 麦克风说话，再播放鸭叫检查扬声器。单 IMU 测试无需舵机、编号或标定。")
                    .font(.footnote)
                RiskNote(text: Maintenance.stopRisk)
            }
            SudoSection(sudo: $sudo)
            Section("会话") {
                if model.maintenanceActive, model.maintenanceState?["mode"]?.string == "hardware-test" {
                    Button("结束测试") {
                        model.runMaintenance(Maintenance.Request(action: "end"), enteredSudo: sudo)
                    }.disabled(model.featureBusy)
                } else {
                    Button("检查并进入板卡测试") { confirmEnter = true }
                        .disabled(!model.isConnected || model.featureBusy)
                }
            }
            if model.maintenanceActive {
                Section("IMU") {
                    Button("开始读取姿态") { model.runMaintenance(Maintenance.Request(action: "imu-start"), enteredSudo: sudo) }
                    Button("停止") { model.runMaintenance(Maintenance.Request(action: "imu-stop"), enteredSudo: sudo) }
                }.disabled(model.featureBusy)
                Section("麦克风 / 扬声器") {
                    Button("开始收音") { model.runMaintenance(Maintenance.Request(action: "mic-start"), enteredSudo: sudo) }
                    Button("停止收音") { model.runMaintenance(Maintenance.Request(action: "mic-stop"), enteredSudo: sudo) }
                    Button("播放鸭叫") { model.runMaintenance(Maintenance.Request(action: "duck-play"), enteredSudo: sudo) }
                    Button("停止播放") { model.runMaintenance(Maintenance.Request(action: "duck-stop"), enteredSudo: sudo) }
                }.disabled(model.featureBusy)
                if let imu = model.maintenanceState?["imu"] {
                    Section("IMU 回读") {
                        KV(k: "状态", v: imu["status"]?.string ?? "—")
                        KV(k: "横滚", v: imu["roll_deg"]?.double.map { String(format: "%.1f°", $0) } ?? "—")
                        KV(k: "俯仰", v: imu["pitch_deg"]?.double.map { String(format: "%.1f°", $0) } ?? "—")
                        KV(k: "原因", v: imu["reason"]?.string ?? "—")
                    }
                }
            }
        }
        .navigationTitle("板卡测试")
        .confirmationDialog("进入测试模式", isPresented: $confirmEnter, titleVisibility: .visible) {
            Button("停止总线并进入", role: .destructive) { model.enterMaintenance(mode: "hardware-test", enteredSudo: sudo, stopConfirmed: true) }
            Button("仅在总线已停止时进入") { model.enterMaintenance(mode: "hardware-test", enteredSudo: sudo, stopConfirmed: false) }
            Button("取消", role: .cancel) {}
        } message: { Text(Maintenance.stopConfirmBody + "\n\n风险：" + Maintenance.stopRisk) }
    }
}
