import DuckCore
import SwiftUI

struct NumberingView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var confirmEnter = false
    @State private var confirmStop = false
    @State private var confirmWrite = false
    @State private var confirmCenter = false
    @State private var selected: Int?
    @State private var targetID = 20

    var body: some View {
        Form {
            FeatureBanner()
            Section("说明") {
                Text("先断电，按实拍核对电源极性与线序。扫描可接多颗舵机及 IMU。扫描完成后，在待修改舵机所在行选择目标关节编号；空闲编号直接保存，已占用编号则互换这两颗舵机。选择舵机后可把当前位置设为 2048 中位，对应关节需重新标定。")
                    .font(.footnote)
                RiskNote(text: Maintenance.enterRisk + " " + Maintenance.writeRisk)
            }
            SudoSection(sudo: $sudo)
            Section("进入编号模式") {
                if !model.maintenanceActive {
                    Button("检查并进入编号") { confirmEnter = true }
                        .disabled(!model.isConnected || model.featureBusy)
                } else {
                    KV(k: "会话", v: model.maintenanceState?["session_id"]?.string ?? "已进入")
                    Button("结束维护") {
                        let r = Maintenance.Request(action: "end")
                        model.runMaintenance(r, enteredSudo: sudo)
                    }
                    .disabled(model.featureBusy)
                }
            }
            if model.maintenanceActive {
                Section("扫描与编号") {
                    Button("扫描 ID 1–250") {
                        model.runMaintenance(Maintenance.Request(action: "scan"), enteredSudo: sudo)
                    }.disabled(model.featureBusy)
                    Button("停止扫描") {
                        model.runMaintenance(Maintenance.Request(action: "scan-stop"), enteredSudo: sudo)
                    }.disabled(model.featureBusy)
                    ForEach(Array(model.scanDevices.enumerated()), id: \.offset) { _, row in
                        let id = row["id"]?.int
                        Button {
                            selected = id
                        } label: {
                            HStack {
                                Text("ID \(id.map(String.init) ?? "—")")
                                Spacer()
                                Text(row["kind"]?.string ?? "")
                                if selected == id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Picker("目标关节编号", selection: $targetID) {
                        ForEach(UpstreamRelease.jointIDs, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Button("保存编号") { confirmWrite = true }
                        .disabled(selected == nil || model.featureBusy)
                    Button("中位校准（当前位置 → 2048）") { confirmCenter = true }
                        .disabled(selected == nil || model.featureBusy)
                    Button("核验编号链") {
                        model.runMaintenance(Maintenance.Request(action: "verify-chain"), enteredSudo: sudo)
                    }.disabled(model.featureBusy)
                }
            }
        }
        .navigationTitle("舵机编号")
        .confirmationDialog("进入编号模式", isPresented: $confirmEnter, titleVisibility: .visible) {
            Button("总线仍在运行时也停止并进入", role: .destructive) { confirmStop = true; model.enterMaintenance(mode: "numbering", enteredSudo: sudo, stopConfirmed: true) }
            Button("仅在总线已停止时进入") { model.enterMaintenance(mode: "numbering", enteredSudo: sudo, stopConfirmed: false) }
            Button("取消", role: .cancel) {}
        } message: { Text(Maintenance.stopConfirmBody + "\n\n风险：" + Maintenance.stopRisk) }
        .confirmationDialog("保存编号", isPresented: $confirmWrite, titleVisibility: .visible) {
            Button("确认保存", role: .destructive) { write() }
            Button("取消", role: .cancel) {}
        } message: { Text("保存仅把所选 ID 改为目标关节编号（若目标已被占用则互换）。写入不会自动重发。\n\n风险：\(Maintenance.writeRisk)") }
        .confirmationDialog(Maintenance.centerCalibrateTitle, isPresented: $confirmCenter, titleVisibility: .visible) {
            Button("确认将当前位置设为 2048", role: .destructive) { center() }
            Button("取消", role: .cancel) {}
        } message: { Text(Maintenance.centerCalibrateBody) }
    }

    private func write() {
        guard let old = selected else { return }
        var r = Maintenance.Request(action: "write")
        r.oldID = old
        r.newID = targetID
        r.selectedServoConfirmed = true
        // 与网页相同：目标关节已被另一颗已扫描舵机占用时才带 swap=true。
        let occupied = model.scanDevices.contains { $0["id"]?.int == targetID && $0["id"]?.int != old }
        if old != targetID && occupied { r.swap = true }
        model.runMaintenance(r, enteredSudo: sudo)
    }

    private func center() {
        guard let id = selected else { return }
        var r = Maintenance.Request(action: "center-calibrate")
        r.servoID = id
        r.selectedServoConfirmed = true
        r.centerConfirmed = true
        model.runMaintenance(r, enteredSudo: sudo)
    }
}
