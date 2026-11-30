import Foundation
import SwiftUI
import UIKit
import WebRTC

/// mediad 只收不发的 WebRTC 客户端，信令流程逐条对应上游 static/camera.js：
/// welcome → {type:list}；list → producers[0].id → {type:startSession, peerId}；
/// sessionStarted → 建 RTCPeerConnection(iceServers: [])；peer.sdp(offer) → answer；
/// peer.ice ⇄ {candidate, sdpMLineIndex}；error / endSession → 结束。断开时发 {type:endSession}。
@MainActor
final class WebRTCCamera: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting(String)
        case live
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var videoTrack: RTCVideoTrack?

    private static let factory: RTCPeerConnectionFactory = {
        // 手机只看画面：关闭 WebRTC 的音频单元，不会请求麦克风，也不会外放鸭子的声音。
        let audio = RTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    private var ws: URLSessionWebSocketTask?
    private var pc: RTCPeerConnection?
    private var sessionId: String?
    private var sessionRequested = false
    private var pendingICE: [RTCIceCandidate] = []
    private var generation = 0
    private var deadline: Task<Void, Never>?

    func connect(host: String, port: Int) {
        disconnect(report: false)
        generation += 1
        let gen = generation
        guard DeviceSettings.isValidHost(host), (1...65535).contains(port),
              let url = URL(string: "ws://\(host):\(port)") else {
            status = .failed("请输入有效的摄像头主机和端口")
            return
        }
        status = .connecting("正在连接 mediad…")
        let task = URLSession.shared.webSocketTask(with: url)
        ws = task
        task.resume()
        receive(task, gen)
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, gen == self.generation, self.status != .live else { return }
            self.fail("连接超时：检查 mediad、信令端口及两端局域网 UDP。")
        }
    }

    func disconnect(report: Bool = true) {
        generation += 1
        deadline?.cancel()
        if let sid = sessionId { send(["type": "endSession", "sessionId": sid]) }
        pc?.delegate = nil
        pc?.close()
        pc = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        videoTrack = nil
        sessionId = nil
        sessionRequested = false
        pendingICE = []
        if report { status = .idle }
    }

    private func fail(_ message: String) {
        disconnect(report: false)
        status = .failed(message)
    }

    private func send(_ obj: [String: Any]) {
        guard let ws, let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(text)) { _ in }
    }

    private func receive(_ task: URLSessionWebSocketTask, _ gen: Int) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .failure:
                    self.fail("摄像头信令无法连接；检查地址、8443 端口和 mediad 状态。")
                case .success(let message):
                    var data: Data?
                    switch message {
                    case .string(let s): data = s.data(using: .utf8)
                    case .data(let d): data = d
                    @unknown default: data = nil
                    }
                    if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                        self.handle(obj, gen)
                    }
                    if gen == self.generation { self.receive(task, gen) }
                }
            }
        }
    }

    private func handle(_ msg: [String: Any], _ gen: Int) {
        switch msg["type"] as? String {
        case "welcome":
            send(["type": "list"])
        case "list":
            guard !sessionRequested, sessionId == nil else { return }
            let producers = msg["producers"] as? [[String: Any]] ?? []
            guard let id = producers.first?["id"] as? String else {
                // 刚重启的 mediad 先发 welcome 再完成编码器探测：250 ms 后再问一次（同上游）。
                status = .connecting("摄像头正在准备视频，等待就绪…")
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self, gen == self.generation, !self.sessionRequested else { return }
                    self.send(["type": "list"])
                }
                return
            }
            sessionRequested = true
            send(["type": "startSession", "peerId": id])
        case "sessionStarted":
            sessionId = msg["sessionId"] as? String
            let cfg = RTCConfiguration()
            cfg.iceServers = []
            cfg.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard let pc = Self.factory.peerConnection(with: cfg, constraints: constraints, delegate: self) else {
                fail("无法创建 WebRTC 连接")
                return
            }
            self.pc = pc
            pendingICE = []
        case "peer":
            guard let pc, let sid = sessionId, (msg["sessionId"] as? String) == sid else { return }
            if let sdp = msg["sdp"] as? [String: Any], let typeStr = sdp["type"] as? String, let body = sdp["sdp"] as? String {
                let type: RTCSdpType = typeStr == "offer" ? .offer : (typeStr == "answer" ? .answer : .prAnswer)
                pc.setRemoteDescription(RTCSessionDescription(type: type, sdp: body)) { [weak self] error in
                    Task { @MainActor in
                        guard let self, gen == self.generation else { return }
                        if let error { self.fail("设置远端描述失败：\(error.localizedDescription)"); return }
                        for c in self.pendingICE { pc.add(c) { _ in } }
                        self.pendingICE = []
                        if type == .offer { self.answer(pc, sid, gen) }
                    }
                }
            } else if let ice = msg["ice"] as? [String: Any], let cand = ice["candidate"] as? String {
                let idx = (ice["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0
                let c = RTCIceCandidate(sdp: cand, sdpMLineIndex: idx, sdpMid: nil)
                if pc.remoteDescription != nil { pc.add(c) { _ in } } else { pendingICE.append(c) }
            }
        case "error":
            fail((msg["details"] as? String) ?? "mediad 信令返回错误")
        case "endSession":
            fail("mediad 已结束视频会话")
        default:
            break
        }
    }

    private func answer(_ pc: RTCPeerConnection, _ sid: String, _ gen: Int) {
        let c = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "false"],
                                    optionalConstraints: nil)
        pc.answer(for: c) { [weak self] sdp, error in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                guard let sdp, error == nil else { self.fail("创建应答失败"); return }
                pc.setLocalDescription(sdp) { [weak self] err in
                    Task { @MainActor in
                        guard let self, gen == self.generation else { return }
                        if let err { self.fail("设置本地描述失败：\(err.localizedDescription)"); return }
                        self.send(["type": "peer", "sessionId": sid, "sdp": ["type": "answer", "sdp": sdp.sdp]])
                    }
                }
            }
        }
    }

    fileprivate func attach(_ track: RTCMediaStreamTrack?) {
        if let v = track as? RTCVideoTrack { videoTrack = v }
    }

    fileprivate func iceCandidate(_ c: RTCIceCandidate) {
        guard let sid = sessionId else { return }
        send(["type": "peer", "sessionId": sid, "ice": ["candidate": c.sdp, "sdpMLineIndex": Int(c.sdpMLineIndex)]])
    }

    fileprivate func connectionState(_ s: RTCPeerConnectionState) {
        switch s {
        case .connected:
            deadline?.cancel()
            status = .live
        case .failed, .disconnected:
            fail("视频链路中断，请检查网络后重连")
        default: break
        }
    }
}

extension WebRTCCamera: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        let track = stream.videoTracks.first
        Task { @MainActor in self.attach(track) }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in self.iceCandidate(candidate) }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        // 上游同样只接收、不在数据通道上发任何控制命令。
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in self.connectionState(newState) }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver,
                                    streams mediaStreams: [RTCMediaStream]) {
        let track = rtpReceiver.track
        Task { @MainActor in self.attach(track) }
    }
}

/// RTCMTLVideoView 的 SwiftUI 包装。
struct RTCVideoView: UIViewRepresentable {
    let track: RTCVideoTrack?

    final class Coordinator { var current: RTCVideoTrack? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let v = RTCMTLVideoView(frame: .zero)
        v.videoContentMode = .scaleAspectFit
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        guard context.coordinator.current !== track else { return }
        context.coordinator.current?.remove(view)
        track?.add(view)
        context.coordinator.current = track
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.current?.remove(view)
        coordinator.current = nil
    }
}
