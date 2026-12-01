import DuckCore
import SwiftUI
import UniformTypeIdentifiers

struct FirmwareView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var importer = false
    @State private var confirmFlash = false

    var body: some View {
        Form {
            FeatureBanner()
            Section("本版身份") {
                KV(k: "中控", v: "V315 / \(UpstreamRelease.consoleVersion)")
                KV(k: "服务构建", v: UpstreamRelease.serviceBuild)
                KV(k: "官方版本", v: UpstreamRelease.officialVersion)
                KV(k: "固件包 SHA-256", v: UpstreamRelease.servicePackageSHA256)
                Text("本 App 不随包 30 MiB 官方固件。请选择包含唯一 \(UpstreamRelease.archiveName) 的本版 ZIP（完整中控 ZIP 亦可），校验通过后再升级。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            SudoSection(sudo: $sudo)
            Section("选择并校验") {
                Button("选择固件 ZIP…") { importer = true }
                    .disabled(model.featureBusy)
                if let info = model.firmwareInfo {
                    KV(k: "文件", v: info.name)
                    KV(k: "字节", v: "\(info.bytes)")
                    KV(k: "SHA-256", v: info.sha256)
                    Label("已与本版中控清单一致", systemImage: "checkmark.seal")
                        .foregroundStyle(.green).font(.footnote)
                }
            }
            Section("升级") {
                Text(ServiceOps.firmwareNote).font(.footnote)
                Text(ServiceOps.firmwareExtraWarning).font(.footnote.weight(.semibold)).foregroundStyle(.red)
                RiskNote(text: "失败可能导致无法开机；过程中不要断电。本 App 不会自动试刷。")
                Button("升级所选固件", role: .destructive) { confirmFlash = true }
                    .disabled(!model.isConnected || model.preparedArchive == nil || model.featureBusy)
                ForEach(Array(model.firmwareProgress.enumerated()), id: \.offset) { _, ev in
                    Text("\(ev.0) · \(ev.1) · \(ev.2)").font(.caption).foregroundStyle(ev.1 == "失败" ? Color.red : .secondary)
                }
            }
        }
        .navigationTitle("固件升级")
        .fileImporter(isPresented: $importer, allowedContentTypes: [UTType.zip]) { result in
            switch result {
            case .success(let url):
                guard url.startAccessingSecurityScopedResource() else {
                    model.featureMessage = "无法读取所选文件"
                    return
                }
                defer { url.stopAccessingSecurityScopedResource() }
                do {
                    let data = try Data(contentsOf: url)
                    model.prepareFirmware(zip: data, name: url.lastPathComponent)
                } catch { model.featureMessage = String(describing: error) }
            case .failure(let e):
                model.featureMessage = String(describing: e)
            }
        }
        .confirmationDialog(ServiceOps.firmwareConfirmTitle, isPresented: $confirmFlash, titleVisibility: .visible) {
            Button("确认升级", role: .destructive) { model.flashFirmware(enteredSudo: sudo, confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: { Text(ServiceOps.firmwareConfirmBody) }
    }
}
