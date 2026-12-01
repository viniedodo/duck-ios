import DuckCore
import SwiftUI

struct WifiView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var wifiPassword = ""
    @State private var pendingConnect: WifiManage.Network?
    @State private var pendingForget: WifiManage.Network?
    @State private var confirmHotspot = false

    var body: some View {
        Form {
            FeatureBanner()
            Section("当前状态") {
                if let s = model.wifiStatus {
                    KV(k: "接口", v: s.interface ?? "—")
                    KV(k: "已连接", v: s.connectedSSID ?? "未连接")
                    KV(k: "已保存网络", v: s.savedNetworkCount.map(String.init) ?? "—")
                } else {
                    Text("尚未读取。请先点「读取当前状态」。").font(.footnote).foregroundStyle(.secondary)
                }
                Button("读取当前状态") { model.loadWifi(enteredPassword: sudo, scan: false) }
                    .disabled(!model.isConnected || model.featureBusy)
                Button("扫描网络") { model.loadWifi(enteredPassword: sudo, scan: true) }
                    .disabled(!model.isConnected || model.featureBusy)
            }
            SudoSection(sudo: $sudo)
            Section("附近 / 已保存") {
                ForEach(model.wifiStatus?.networks ?? [], id: \.uuidSSID) { n in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(n.ssid).font(.body.weight(.semibold))
                            if n.connected { Text("已连接").font(.caption).foregroundStyle(.green) }
                            if n.saved { Text("已保存").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            if let sig = n.signal { Text("\(sig)%").font(.caption.monospacedDigit()) }
                        }
                        Text(n.security.isEmpty ? "开放网络" : n.security).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("连接") { pendingConnect = n }
                                .disabled(model.featureBusy)
                            if n.canForget && n.saved {
                                Button("取消保存", role: .destructive) { pendingForget = n }
                                    .disabled(model.featureBusy)
                            }
                        }
                    }
                }
                if (model.wifiStatus?.networks.isEmpty ?? true) {
                    Text("先扫描，再选择网络。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("热点") {
                Text(ServiceOps.hotspotConfirmBody).font(.footnote)
                RiskNote(text: ServiceOps.hotspotRisk)
                Button("清除 Wi-Fi 并开启热点", role: .destructive) { confirmHotspot = true }
                    .disabled(!model.isConnected || model.featureBusy)
            }
        }
        .navigationTitle("Wi-Fi 与热点")
        .confirmationDialog("取消保存 \(pendingForget?.ssid ?? "")", isPresented: Binding(get: { pendingForget != nil }, set: { if !$0 { pendingForget = nil } }), titleVisibility: .visible) {
            Button("确认取消保存", role: .destructive) {
                if let n = pendingForget { model.forgetWifi(uuid: n.uuid, enteredSudo: sudo) }
                pendingForget = nil
            }
            Button("取消", role: .cancel) { pendingForget = nil }
        } message: { Text(WifiManage.forgetRisk) }
        .confirmationDialog(ServiceOps.hotspotConfirmTitle, isPresented: $confirmHotspot, titleVisibility: .visible) {
            Button("确认开启", role: .destructive) { model.enableHotspot(enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.hotspotConfirmBody + "\n\n风险：" + ServiceOps.hotspotRisk) }
        .sheet(item: $pendingConnect) { n in
            NavigationStack {
                Form {
                    Text("连接到 \(n.ssid)")
                    if !n.security.isEmpty {
                        SecureField("Wi-Fi 密码", text: $wifiPassword)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    RiskNote(text: WifiManage.connectRisk)
                    Button("确认连接") {
                        model.connectWifi(ssid: n.ssid, uuid: n.uuid, wifiPassword: wifiPassword, enteredSudo: sudo)
                        wifiPassword = ""
                        pendingConnect = nil
                    }
                    Button("取消", role: .cancel) { pendingConnect = nil }
                }
                .navigationTitle("连接 Wi-Fi")
            }
            .presentationDetents([.medium])
        }
        .onAppear {
            if model.wifiStatus == nil, model.isConnected, !model.featureBusy {
                model.loadWifi(enteredPassword: sudo, scan: false)
            }
        }
    }
}

private extension WifiManage.Network {
    var uuidSSID: String { uuid.isEmpty ? "new-\(ssid)" : uuid + "-" + ssid }
}

extension WifiManage.Network: Identifiable {
    public var id: String { uuidSSID }
}
