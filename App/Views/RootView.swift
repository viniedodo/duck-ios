import DuckCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            StopBar()
            TabView {
                OverviewView().tabItem { Label("总览", systemImage: "speedometer") }
                ControlView().tabItem { Label("控制", systemImage: "gamecontroller") }
                ServosView().tabItem { Label("舵机", systemImage: "gearshape.2") }
                SensorsView().tabItem { Label("传感器", systemImage: "dot.radiowaves.left.and.right") }
                CameraView().tabItem { Label("摄像头", systemImage: "video") }
                MaintainHubView().tabItem { Label("维护", systemImage: "wrench.and.screwdriver") }
            }
        }
        .sheet(item: $model.pendingHostKey) { p in
            HostKeySheet(pending: p)
        }
    }
}

struct HostKeySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pending: PendingHostKey

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("这是 App 第一次连接 \(pending.hostID)。请在 Zero 上（或你电脑里已连过的 known_hosts）核对下面的指纹一致后再信任。")
                    Text("在 Zero 上执行：\nssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub")
                        .font(.footnote.monospaced())
                }
                Section("主机指纹") {
                    Text(pending.fingerprint).font(.body.monospaced()).textSelection(.enabled)
                    Text(pending.openSSH).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Section {
                    Button("我已核对，信任并连接") {
                        model.confirmHostKey(pending)
                        dismiss()
                    }
                    Button("取消", role: .cancel) {
                        model.pendingHostKey = nil
                        dismiss()
                    }
                }
            }
            .navigationTitle("核对主机指纹")
        }
    }
}
