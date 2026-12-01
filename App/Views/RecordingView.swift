import DuckCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingView: View {
    @EnvironmentObject var model: AppModel
    @State private var sudo = ""
    @State private var shareURL: URL?
    @State private var importer = false
    @State private var replay: JSONValue?
    @State private var replayIndex = 0
    @State private var exportError: String?

    var body: some View {
        Form {
            FeatureBanner()
            Section("录制（本机）") {
                Text("网页中控把 10 Hz 状态流记在电脑内存里（最多 1200 帧）。鸭子板上不另存这份记录。App 在已连接时把同样的状态流记在手机上，导出格式为 microduck-console-recording/v1，可用本页回放，不向鸭子发送动作。")
                    .font(.footnote)
                if model.recordingOn {
                    Button("停止录制", role: .destructive) { model.stopRecording() }
                    Text("已记录 \(model.recorder.frameCount()) 帧").font(.caption)
                } else {
                    Button("开始录制") { model.startRecording() }.disabled(!model.isConnected)
                }
                Button("导出完整回放 JSON") { share(model.exportRecordingData(), name: "microduck-recording.json") }
                    .disabled(model.recorder.frameCount() == 0 && !model.recordingOn)
            }
            Section("诊断包") {
                Text("精简排障报告，不是动作回放。可选地经 sudo 收集板上只读的启动 / UART / 网络诊断（startup_diagnostic.py，不打开串口）。导出前会去掉密码、令牌等字段。")
                    .font(.footnote)
                SudoSection(sudo: $sudo, footer: "启动诊断需要 sudo；失败时仍会导出本机已有的状态摘要。")
                Button("导出诊断包（含启动诊断）") {
                    model.runDiagnostic(enteredSudo: sudo) { data in
                        share(data, name: "microduck-diagnostic.json")
                    }
                }
                Button("仅导出本机摘要") { share(model.exportDiagnosticData(), name: "microduck-diagnostic.json") }
            }
            Section("回放") {
                Button("打开记录文件…") { importer = true }
                if let rec = replay, let frames = rec["frames"]?.array, !frames.isEmpty {
                    Text("\(frames.count) 帧 · \(rec["schema"]?.string ?? "")").font(.caption)
                    Stepper("第 \(replayIndex + 1) / \(frames.count) 帧", value: $replayIndex, in: 0...max(0, frames.count - 1))
                    Button("显示这一帧（只读，不向鸭子发送）") {
                        model.replayFrame = frames[replayIndex]
                    }
                    Button("退出回放") {
                        model.replayFrame = nil
                        replay = nil
                    }
                    Text("历史回放：画面与数值来自记录文件，不代表机器人当前状态。").font(.caption).foregroundStyle(.orange)
                }
            }
            if let exportError { Text(exportError).font(.footnote).foregroundStyle(.red) }
        }
        .navigationTitle("录制与诊断")
        .fileImporter(isPresented: $importer, allowedContentTypes: [UTType.json]) { result in
            switch result {
            case .success(let url):
                guard url.startAccessingSecurityScopedResource() else { return }
                defer { url.stopAccessingSecurityScopedResource() }
                do {
                    let data = try Data(contentsOf: url)
                    replay = try Recording.validate(data)
                    replayIndex = 0
                    exportError = nil
                } catch { exportError = "不是受支持的中控记录，或帧数超出上限" }
            case .failure(let e): exportError = String(describing: e)
            }
        }
        .sheet(item: Binding(get: { shareURL.map(IdentifiedURL.init) }, set: { shareURL = $0?.url })) { item in
            ShareSheet(url: item.url)
        }
    }

    private func share(_ data: Data?, name: String) {
        guard let data else { exportError = "没有可导出的数据"; return }
        if data.count > Recording.maxBytes { exportError = "记录不能超过 64 MB"; return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            shareURL = url
            exportError = nil
        } catch { exportError = String(describing: error) }
    }
}

private struct IdentifiedURL: Identifiable {
    var id: String { url.path }
    var url: URL
}

#if canImport(UIKit)
import UIKit
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
#else
struct ShareSheet: View {
    let url: URL
    var body: some View { Text(url.path) }
}
#endif
