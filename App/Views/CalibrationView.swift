import DuckCore
import SwiftUI

struct CalibrationView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var confirmMode = false
    @State private var confirmCenter = false
    @State private var confirmCapture = false
    @State private var confirmImu = false
    @State private var jointID = 20
    @State private var position = 2048
    @State private var duration = 1000
    @State private var angle = 0.0
    @State private var direction = 1
    @State private var minDeg = -90.0
    @State private var maxDeg = 90.0
    @State private var qw = 1.0
    @State private var qx = 0.0
    @State private var qy = 0.0
    @State private var qz = 0.0

    var body: some View {
        Form {
            FeatureBanner()
            Section("工作模式") {
                KV(k: "当前总线模式", v: model.bus?.mode ?? "—")
                KV(k: "阶段", v: model.bus?.phase ?? "—")
                Text(ServiceOps.switchToCommissioningBody).font(.footnote)
                RiskNote(text: ServiceOps.switchModeRisk)
                Button("切换到标定模式") { confirmMode = true }
                    .disabled(!model.isConnected || model.featureBusy)
            }
            SudoSection(sudo: $sudo)
            Section("单关节移动（robot.busCommand move）") {
                Picker("关节 ID", selection: $jointID) {
                    ForEach(UpstreamRelease.jointIDs, id: \.self) { Text("\($0)").tag($0) }
                }
                Stepper("目标 counts：\(position)", value: $position, in: 0...4095)
                Stepper("时长 \(duration) ms", value: $duration, in: 500...10000, step: 100)
                Button("移动") { move() }.disabled(model.featureBusy || !model.isConnected)
            }
            Section("整组居中") {
                Text(ServiceOps.centerAllBody).font(.footnote)
                RiskNote(text: ServiceOps.centerAllRisk)
                Button("全部顺序回到 2048") { confirmCenter = true }
                    .disabled(model.featureBusy || !model.isConnected)
            }
            Section("保存当前关节标定") {
                Text("请先手动把该关节放到已知角度，再填写方向与限位。").font(.footnote)
                Picker("关节 ID", selection: $jointID) {
                    ForEach(UpstreamRelease.jointIDs, id: \.self) { Text("\($0)").tag($0) }
                }
                HStack { Text("已知角度 °"); TextField("0", value: $angle, format: .number) }
                Picker("方向", selection: $direction) {
                    Text("+1").tag(1); Text("−1").tag(-1)
                }
                HStack { Text("限位最小 °"); TextField("-90", value: $minDeg, format: .number) }
                HStack { Text("限位最大 °"); TextField("90", value: $maxDeg, format: .number) }
                RiskNote(text: ServiceOps.captureRisk)
                Button("保存当前关节") { confirmCapture = true }
                    .disabled(model.featureBusy || !model.isConnected)
            }
            Section("IMU 安装方向") {
                Text("四元数必须为单位长度。请先核对机身安装方向。").font(.footnote)
                HStack { Text("w"); TextField("1", value: $qw, format: .number) }
                HStack { Text("x"); TextField("0", value: $qx, format: .number) }
                HStack { Text("y"); TextField("0", value: $qy, format: .number) }
                HStack { Text("z"); TextField("0", value: $qz, format: .number) }
                RiskNote(text: ServiceOps.verifyImuRisk)
                Button("保存 IMU 方向") { confirmImu = true }
                    .disabled(model.featureBusy || !model.isConnected)
            }
        }
        .navigationTitle("关节标定")
        .confirmationDialog(ServiceOps.switchToCommissioningTitle, isPresented: $confirmMode, titleVisibility: .visible) {
            Button("确认切换到标定模式", role: .destructive) { model.switchMode(to: "commissioning", enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.switchToCommissioningBody + "\n\n风险：" + ServiceOps.switchModeRisk) }
        .confirmationDialog(ServiceOps.centerAllTitle, isPresented: $confirmCenter, titleVisibility: .visible) {
            Button("空间充足，开始居中", role: .destructive) { centerAll() }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.centerAllBody + "\n\n风险：" + ServiceOps.centerAllRisk) }
        .confirmationDialog("保存关节标定", isPresented: $confirmCapture, titleVisibility: .visible) {
            Button("确认保存", role: .destructive) { capture() }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.captureRisk) }
        .confirmationDialog("核对机身安装方向", isPresented: $confirmImu, titleVisibility: .visible) {
            Button("已核对，保存", role: .destructive) { verifyImu() }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.verifyImuRisk) }
    }

    private func move() {
        var c = ServiceOps.Command(action: "move")
        c.id = jointID
        c.position = position
        c.durationMs = duration
        model.sendBusCommand(c)
    }

    private func centerAll() {
        var c = ServiceOps.Command(action: "center")
        c.unassembled = true
        c.durationMs = duration
        model.sendBusCommand(c)
    }

    private func capture() {
        var c = ServiceOps.Command(action: "capture")
        c.id = jointID
        c.angleDeg = angle
        c.direction = direction
        c.minDeg = minDeg
        c.maxDeg = maxDeg
        model.sendBusCommand(c)
    }

    private func verifyImu() {
        var c = ServiceOps.Command(action: "verify-imu")
        c.confirmed = true
        c.mountWXYZ = [qw, qx, qy, qz]
        model.sendBusCommand(c)
    }
}
