import DuckCore
import SwiftUI
import UIKit

struct ConnectView: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    @State private var loadedFor = ""

    var body: some View {
        Form {
            Section {
                TextField("地址（IP 或主机名）", text: $model.settings.host)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Stepper("SSH 端口 \(model.settings.sshPort)", value: $model.settings.sshPort, in: 1...65535)
                TextField("用户名", text: $model.settings.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Zero 地址") } footer: {
                Text("与电脑中控相同，App 通过 SSH 连接 Zero。家里网络默认 192.168.1.189；也可填 radxa-zero3.local，或连上鸭子热点后填 10.42.0.1。首次连接 iOS 会请求「本地网络」权限，请允许。")
            }

            Section("登录方式") {
                Picker("方式", selection: $model.settings.authMode) {
                    ForEach(AuthMode.allCases) { Text($0.label).tag($0) }
                }
                if model.settings.authMode == .password {
                    SecureField("SSH 密码（存本机钥匙串）", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { model.savePassword(password) }
                    Button("保存密码") { model.savePassword(password) }
                } else {
                    if let pub = model.devicePublicKey {
                        Text(pub).font(.caption2.monospaced()).textSelection(.enabled)
                        Button("复制公钥") { UIPasteboard.general.string = pub }
                        Text("在电脑上用已有的 SSH 登录 Zero，把这一行追加到 ~/.ssh/authorized_keys。App 不会替你修改 Zero。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(model.devicePublicKey == nil ? "生成本机密钥" : "重新生成（旧公钥作废）") { model.generateDeviceKey() }
                }
            }

            Section {
                if model.isConnected {
                    Button("断开", role: .destructive) { model.disconnect() }
                } else {
                    Button("连接") {
                        if model.settings.authMode == .password { model.savePassword(password) }
                        model.connect()
                    }.disabled(model.phase == .connecting)
                }
                if case .failed(let why) = model.phase { Text(why).foregroundStyle(.red).font(.footnote) }
                if let fp = HostKeyStore.pinned(model.settings.hostKeyID) {
                    KV(k: "已信任指纹", v: fp)
                    Button("清除此主机的指纹记录", role: .destructive) { model.forgetHostKey() }
                }
            }

            Section {
                Stepper("信令端口 \(model.settings.signallingPort)", value: $model.settings.signallingPort, in: 1...65535)
                Stepper("快照端口 \(model.settings.snapshotPort)", value: $model.settings.snapshotPort, in: 1...65535)
                Picker("画面旋转", selection: $model.settings.cameraRotation) {
                    ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) }
                }
            } header: { Text("摄像头（mediad）") } footer: {
                Text("视频与上游中控一样走 mediad 的 WebRTC 信令 ws://地址:8443（明文、局域网，mediad 本身不做认证）；快照走 http://地址:8080/frame。")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("满偏行走速度 \(String(format: "%.2f", model.settings.linearSpeed)) m/s")
                    Slider(value: $model.settings.linearSpeed, in: 0.05...PadSettings.maxLinearSpeed, step: 0.01)
                }
                VStack(alignment: .leading) {
                    Text("满偏转向 \(String(format: "%.2f", model.settings.yawRate)) rad/s")
                    Slider(value: $model.settings.yawRate, in: 0.2...PadSettings.maxYawRate, step: 0.05)
                }
                Picker("头部幅度", selection: $model.settings.headScale) {
                    ForEach(PadSettings.allowedHeadScales, id: \.self) { Text(String(format: "%.1f", $0)).tag($0) }
                }
                VStack(alignment: .leading) {
                    Text("嘴巴幅度 \(Int(model.settings.mouthPercent))%")
                    Slider(value: $model.settings.mouthPercent, in: 0...100, step: 5)
                }
                Stepper("姿态流 \(model.settings.stateHz) Hz（重连后生效）", value: $model.settings.stateHz, in: 1...50)
            } header: { Text("触屏手柄") } footer: {
                Text("上游网页手柄满偏 0.3 m/s、转向 1.5 rad/s；App 默认更慢（0.15 m/s、1.0 rad/s），上限与上游相同。")
            }
        }
        .navigationTitle("连接设置")
        .onAppear(perform: loadPassword)
        .onChange(of: model.settings.passwordAccount) { _ in loadPassword() }
    }

    private func loadPassword() {
        guard loadedFor != model.settings.passwordAccount else { return }
        loadedFor = model.settings.passwordAccount
        password = model.savedPassword()
    }
}
