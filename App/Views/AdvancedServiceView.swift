import DuckCore
import SwiftUI

struct AdvancedServiceView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var confirmMotion = false
    @State private var confirmCalib = false
    @State private var confirmReconnect = false
    @State private var confirmScale = false
    @State private var confirmPad = false
    @State private var confirmChorale = false
    @State private var mouth = 50.0
    @State private var head = 1.0
    @State private var scale = 1.0
    @State private var modelKey = "official"

    var body: some View {
        Form {
            FeatureBanner()
            SudoSection(sudo: $sudo)
            Section("工作模式") {
                KV(k: "当前", v: model.bus?.mode ?? "—")
                Button("切换到标定模式") { confirmCalib = true }
                Button("切换到运动模式") { confirmMotion = true }
                Button("重启固件（reconnect）") { confirmReconnect = true }
                RiskNote(text: ServiceOps.switchModeRisk)
            }.disabled(!model.isConnected || model.featureBusy)

            Section("手柄幅度（运行中）") {
                Text("对应网页控制页的嘴巴开合与头部幅度，经 service.sh pad-settings 写入。").font(.footnote)
                Slider(value: $mouth, in: 0...100, step: 1) { Text("嘴巴") }
                KV(k: "嘴巴开合", v: String(format: "%.0f%%", mouth))
                Picker("头部幅度", selection: $head) {
                    Text("0.5 rad").tag(0.5)
                    Text("1 rad").tag(1.0)
                    Text("2.5 rad").tag(2.5)
                }
                Button("应用幅度") { confirmPad = true }
            }.disabled(!model.isConnected || model.featureBusy)

            Section("动作缩放") {
                Text(ServiceOps.scaleConfirmBody).font(.footnote)
                TextField("模型（official 或 32 位 hex）", text: $modelKey)
                    .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                Slider(value: $scale, in: 0.10...1.00, step: 0.01)
                KV(k: "缩放", v: String(format: "%.2f", scale))
                RiskNote(text: ServiceOps.scaleRisk)
                Button("应用动作缩放") { confirmScale = true }
            }.disabled(!model.isConnected || model.featureBusy)

            Section("合唱") {
                Text(ServiceOps.choralePrepareBody).font(.footnote)
                RiskNote(text: ServiceOps.choralePrepareRisk)
                Button("首次启用 / 检查") { confirmChorale = true }
                Button("开始合唱") { model.chorale(active: true) }
                Button("停止合唱") { model.chorale(active: false) }
            }.disabled(!model.isConnected || model.featureBusy)
        }
        .navigationTitle("模式与参数")
        .confirmationDialog(ServiceOps.switchToCommissioningTitle, isPresented: $confirmCalib, titleVisibility: .visible) {
            Button("确认切换", role: .destructive) { model.switchMode(to: "commissioning", enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.switchToCommissioningBody + "\n\n风险：" + ServiceOps.switchModeRisk) }
        .confirmationDialog(ServiceOps.switchToMotionTitle, isPresented: $confirmMotion, titleVisibility: .visible) {
            Button("确认切换", role: .destructive) { model.switchMode(to: "motion", enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.switchToMotionBody + "\n\n风险：" + ServiceOps.switchModeRisk) }
        .confirmationDialog(ServiceOps.reconnectConfirmTitle, isPresented: $confirmReconnect, titleVisibility: .visible) {
            Button("确认重启固件", role: .destructive) { model.reconnectService(enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.reconnectConfirmBody + "\n\n风险：" + ServiceOps.reconnectRisk) }
        .confirmationDialog("应用手柄幅度", isPresented: $confirmPad, titleVisibility: .visible) {
            Button("确认应用") { model.setPadSettings(mouth: mouth, head: head, enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text("将把嘴巴开合 \(Int(mouth))%、头部幅度 \(head) rad 写入正在运行的服务。") }
        .confirmationDialog(ServiceOps.scaleConfirmTitle, isPresented: $confirmScale, titleVisibility: .visible) {
            Button("确认应用", role: .destructive) { model.setActionScale(model: modelKey, scale: (scale * 100).rounded() / 100, enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.scaleConfirmBody + "\n\n风险：" + ServiceOps.scaleRisk) }
        .confirmationDialog(ServiceOps.choralePrepareTitle, isPresented: $confirmChorale, titleVisibility: .visible) {
            Button("已卸力，开始启用", role: .destructive) { model.prepareChorale(enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.choralePrepareBody + "\n\n风险：" + ServiceOps.choralePrepareRisk) }
    }
}
