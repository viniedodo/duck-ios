import SwiftUI
import UIKit

struct CameraView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var camera = WebRTCCamera()
    @State private var snapshot: UIImage?
    @State private var snapshotError: String?
    @State private var loadingSnapshot = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ZStack {
                        Color.black
                        if camera.videoTrack != nil {
                            RTCVideoView(track: camera.videoTrack)
                                .rotationEffect(.degrees(Double(model.settings.cameraRotation)))
                        } else if let img = snapshot {
                            Image(uiImage: img).resizable().scaledToFit()
                                .rotationEffect(.degrees(Double(model.settings.cameraRotation)))
                        } else {
                            Text(statusText).foregroundStyle(Color.white.opacity(0.8)).padding()
                        }
                    }
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .clipped()
                    .listRowInsets(EdgeInsets())

                    HStack {
                        Text(statusText).font(.footnote).foregroundStyle(statusColor)
                        Spacer()
                    }
                    if camera.status == .idle || isFailed {
                        Button("连接视频（WebRTC）") {
                            camera.connect(host: model.settings.host.trimmingCharacters(in: .whitespaces),
                                           port: model.settings.signallingPort)
                        }
                    } else {
                        Button("断开视频", role: .destructive) { camera.disconnect() }
                    }
                    Picker("旋转", selection: $model.settings.cameraRotation) {
                        ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) }
                    }
                } footer: {
                    Text("与上游中控相同：只接收、iceServers 为空，手机与鸭子需在同一局域网且 UDP 互通。最后一个视频会话退出后 mediad 会让摄像头休眠。")
                }

                Section {
                    Button(loadingSnapshot ? "正在获取…" : "拍一张快照（GET /frame）") { Task { await fetchSnapshot() } }
                        .disabled(loadingSnapshot)
                    if let e = snapshotError { Text(e).font(.footnote).foregroundStyle(.red) }
                    if let img = snapshot {
                        ShareLink(item: Image(uiImage: img), preview: SharePreview("duck-frame.png", image: Image(uiImage: img)))
                    }
                } header: {
                    Text("快照（备用）")
                } footer: {
                    Text("mediad 的 http://地址:\(model.settings.snapshotPort)/frame 返回一张已摆正的 PNG。摄像头冷启动时可能要等几秒或失败，这时请用上面的视频。")
                }
            }
            .navigationTitle("摄像头")
        }
        .onDisappear { camera.disconnect() }
    }

    private var isFailed: Bool { if case .failed = camera.status { return true } else { return false } }

    private var statusText: String {
        switch camera.status {
        case .idle: return "点击连接唤醒采集"
        case .connecting(let s): return s
        case .live: return "摄像头已连接"
        case .failed(let s): return s
        }
    }

    private var statusColor: Color {
        switch camera.status {
        case .live: return .green
        case .failed: return .red
        default: return .secondary
        }
    }

    private func fetchSnapshot() async {
        let host = model.settings.host.trimmingCharacters(in: .whitespaces)
        guard DeviceSettings.isValidHost(host),
              let url = URL(string: "http://\(host):\(model.settings.snapshotPort)/frame") else {
            snapshotError = "地址无效"
            return
        }
        loadingSnapshot = true
        defer { loadingSnapshot = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let img = UIImage(data: data) else {
                snapshotError = "mediad 没有返回图片（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）"
                return
            }
            snapshot = img
            snapshotError = nil
        } catch {
            snapshotError = "快照失败：\(error.localizedDescription)"
        }
    }
}
