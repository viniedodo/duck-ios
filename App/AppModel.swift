import DuckCore
import Foundation
import SwiftUI

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let at: Date
    let text: String
}

struct PendingHostKey: Identifiable, Equatable {
    var id: String { fingerprint }
    let fingerprint: String
    let openSSH: String
    let hostID: String
}

enum ConnectionPhase: Equatable {
    case idle
    case connecting
    case connected
    case failed(String)
}

/// 需要二次确认的危险操作。文案说明后果；robotd 自身仍会按状态拒绝不安全的请求。
enum DangerousAction: String, Identifiable {
    case start, relax, shutdown, initHome, enableOff
    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "Start：HOME / 启用·关闭策略"
        case .relax: return "卸力（robot.relax）"
        case .shutdown: return "坐下并关机（robot.shutdown）"
        case .initHome: return "上力回 HOME（robot.init）"
        case .enableOff: return "关闭策略回 HOME（robot.enable on=false）"
        }
    }

    var warning: String {
        switch self {
        case .start: return "与实体手柄 Start 相同：未 HOME 时上力并回到 HOME 姿态；已 HOME 时切换行走策略开/关。确认鸭子放在平地、周围无障碍。"
        case .relax: return "所有关节立即断电，鸭子会瘫倒。请先用手托住它。"
        case .shutdown: return "鸭子先坐下，然后 Zero 关机。关机后需要重新上电才能连接。"
        case .initHome: return "所有关节上力并缓慢回到 HOME 姿态。请扶稳鸭子。"
        case .enableOff: return "关闭行走策略，关节保持 HOME 目标。"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings = DeviceSettings.load() {
        didSet { settings.save() }
    }
    @Published var phase: ConnectionPhase = .idle
    @Published var pendingHostKey: PendingHostKey?
    @Published var health: HealthReport?
    @Published var state: RobotStateSnapshot?
    @Published var capabilities: JSONValue?
    @Published var bus: BusStatusReport?
    @Published var tof: TofFrameData?
    @Published var tofSubscription: TofSubscription?
    @Published var system: SystemInfo?
    @Published var skills: SkillsReport?
    @Published var policies: PoliciesReport?
    @Published var bindings: [PadBindingInfo] = []
    @Published var links: [LinkName: (up: Bool, detail: String)] = [:]
    @Published var logs: [LogEntry] = []
    @Published var lastStateAt: Date?
    @Published var lastBusAt: Date?
    @Published var padMode: PadMode = .drive
    @Published var busyAction: String?
    @Published var lastStopResult: String?
    @Published var repair = RepairState()
    @Published var featureBusy = false
    let recorder = Recording.Store()
    @Published var wifiStatus: WifiManage.Status?
    @Published var wifiBusy = false
    @Published var firmwareInfo: FirmwarePackage.Info?
    @Published var firmwareProgress: [(String, String, String)] = []
    @Published var preparedArchive: Data?
    @Published var preflight: JSONValue?
    @Published var maintenanceState: JSONValue?
    @Published var maintenanceToken: String?
    @Published var workerPath: String?
    @Published var scanDevices: [JSONValue] = []

    @Published var recordingOn = false
    @Published var replayFrame: JSONValue?
    @Published var featureMessage: String?
    /// 与上游 sudo_credential 相同：默认只在本次运行期间记在内存；用户勾选后才存入钥匙串。
    @Published var rememberSudoInKeychain = UserDefaults.standard.bool(forKey: "rememberSudoInKeychain") {
        didSet {
            UserDefaults.standard.set(rememberSudoInKeychain, forKey: "rememberSudoInKeychain")
            if !rememberSudoInKeychain { Keychain.delete(account: settings.sudoAccount) }
        }
    }
    private var sudoPassword: String?
    private var repairTask: Task<Void, Never>?

    private(set) var session: DuckSession?
    private var eventsTask: Task<Void, Never>?
    private var padTask: Task<Void, Never>?
    private var padFrame = PadFrame.idle
    private var padWasActive = false
    private var stateCount = 0

    var isConnected: Bool { phase == .connected }

    /// 上游规则：实体手柄接入时，网页（这里是 App）输入禁用。
    var motionInputBlockedReason: String? {
        if !isConnected { return "未连接" }
        if repair.running { return "手柄连接修复进行中，App 摇杆与动作已暂停" }
        if featureBusy { return "维护或服务操作进行中，App 摇杆与动作已暂停" }
        if system?.physicalPadConnected == true { return "实体手柄已连接，App 摇杆已禁用（与上游中控相同）" }
        return nil
    }

    // MARK: 日志

    func log(_ text: String) {
        logs.append(LogEntry(at: Date(), text: text))
        if logs.count > 2000 { logs.removeFirst(logs.count - 2000) }
    }

    func exportLog() -> String {
        let f = ISO8601DateFormatter()
        return logs.map { "\(f.string(from: $0.at))  \($0.text)" }.joined(separator: "\n") + "\n"
    }

    // MARK: 密钥

    var devicePublicKey: String? {
        guard let raw = Keychain.get(account: DeviceSettings.deviceKeyAccount) else { return nil }
        return DeviceKey.publicLine(raw: raw)
    }

    func generateDeviceKey() {
        let k = DeviceKey.generate()
        if Keychain.set(k.raw, account: DeviceSettings.deviceKeyAccount) {
            log("已生成本机 Ed25519 登录密钥；把公钥加入 Zero 的 ~/.ssh/authorized_keys 后即可免密登录")
        } else {
            log("本机密钥写入 Keychain 失败")
        }
        objectWillChange.send()
    }

    func savedPassword() -> String { Keychain.getString(account: settings.passwordAccount) ?? "" }

    func savePassword(_ pw: String) {
        if pw.isEmpty { Keychain.delete(account: settings.passwordAccount) }
        else { _ = Keychain.setString(pw, account: settings.passwordAccount) }
    }

    func forgetHostKey() {
        HostKeyStore.forget(settings.hostKeyID)
        log("已清除 \(settings.hostKeyID) 的主机指纹记录；下次连接需要重新核对")
    }

    // MARK: 连接

    func connect(acceptFingerprint: String? = nil) {
        guard phase != .connecting else { return }
        let s = settings
        guard DeviceSettings.isValidHost(s.host), (1...65535).contains(s.sshPort) else {
            phase = .failed("地址或端口无效")
            return
        }
        let auth: SSHAuth
        switch s.authMode {
        case .password:
            auth = .password(savedPassword())
        case .deviceKey:
            guard let raw = Keychain.get(account: DeviceSettings.deviceKeyAccount) else {
                phase = .failed("还没有本机密钥，请先在连接页生成")
                return
            }
            auth = .ed25519(rawRepresentation: raw)
        }
        let config = ConnectionConfig(host: s.host.trimmingCharacters(in: .whitespaces), port: s.sshPort,
                                      username: s.username, auth: auth,
                                      hostKey: HostKeyPolicy(pinned: HostKeyStore.pinned(s.hostKeyID), acceptOnce: acceptFingerprint),
                                      stateHz: s.stateHz)
        phase = .connecting
        log("连接 \(s.username)@\(s.host):\(s.sshPort)…")
        Task {
            do {
                let session = try await DuckSession.connect(config)
                HostKeyStore.pin(s.hostKeyID, fingerprint: session.hostFingerprint)
                self.attach(session)
            } catch let e as DuckSSHError {
                if case .unknownHostKey(let fp, let line) = e {
                    self.pendingHostKey = PendingHostKey(fingerprint: fp, openSSH: line, hostID: s.hostKeyID)
                    self.phase = .idle
                } else {
                    self.phase = .failed(e.description)
                }
                self.log("连接失败：\(e.description)")
            } catch {
                let text = Self.describe(error)
                self.phase = .failed(text)
                self.log("连接失败：\(text)")
            }
        }
    }

    static func describe(_ error: Error) -> String {
        let raw = String(describing: error)
        let lower = raw.lowercased()
        if lower.contains("connection refused") { return "目标拒绝 SSH 连接，请检查 IP 和 Zero 的 SSH 服务" }
        if lower.contains("timeout") || lower.contains("timed out") { return "连接超时：检查 IP、同一局域网，以及是否允许了本地网络权限" }
        if lower.contains("unknownhost") || lower.contains("resolve") || lower.contains("nodename") { return "无法解析主机名，请改用 IP" }
        return raw
    }

    func confirmHostKey(_ p: PendingHostKey) {
        pendingHostKey = nil
        log("用户已核对并信任主机指纹 \(p.fingerprint)")
        connect(acceptFingerprint: p.fingerprint)
    }

    private func attach(_ session: DuckSession) {
        self.session = session
        phase = .connected
        log("已连接，主机指纹 \(session.hostFingerprint)")
        eventsTask = Task { [weak self] in
            for await e in session.events {
                guard let self else { return }
                self.handle(e)
            }
        }
        Task {
            await session.startStreams()
            await session.refreshCatalog()
        }
        startPadLoop()
    }

    private func handle(_ e: SessionEvent) {
        switch e {
        case .link(let n, let up, let d):
            let prev = links[n]
            links[n] = (up, d)
            if prev?.up != up || (!up && prev?.detail != d) { log("[\(n.rawValue)] \(up ? "已连接" : "断开")：\(d)") }
        case .health(let h): health = h
        case .state(let s):
            // 10 Hz 足够显示；避免 SwiftUI 过度刷新
            state = s
            lastStateAt = Date()
            if recordingOn { recordLiveFrame() }
        case .capabilities(let c): capabilities = c
        case .bus(let b):
            bus = b
            lastBusAt = Date()
        case .tofSubscription(let s): tofSubscription = s
        case .tof(let f): tof = f
        case .system(let s):
            let hadPad = system?.physicalPadConnected
            system = s
            if hadPad != s.physicalPadConnected, s.physicalPadConnected {
                releasePad()
                log("检测到实体手柄：\(s.gamepads.filter { !$0.isConsoleWebpad }.map(\.name).joined(separator: "、"))；App 摇杆已禁用")
            }
        case .skills(let s): skills = s
        case .policies(let p): policies = p
        case .bindings(let b): bindings = b
        case .log(let t): log(t)
        case .closed(let reason):
            log(reason)
            teardown(reason: reason)
        }
    }

    func disconnect() {
        let s = session
        Task { await s?.close() }
        teardown(reason: "已断开")
    }

    private func teardown(reason: String) {
        padTask?.cancel()
        padTask = nil
        padFrame = .idle
        session = nil
        eventsTask?.cancel()
        eventsTask = nil
        links = [:]
        if phase == .connected || phase == .connecting { phase = reason == "已断开" ? .idle : .failed(reason) }
    }

    func refreshCatalog() {
        guard let s = session else { return }
        Task { await s.refreshCatalog() }
    }

    func setTof(_ on: Bool) {
        guard let s = session else { return }
        Task { await s.setTof(enabled: on) }
    }

    func setBusFast(_ fast: Bool) {
        guard let s = session else { return }
        Task { await s.setBusInterval(fast ? 0.25 : 1.0) }
    }

    // MARK: 停止 / 动作

    func stop() {
        padFrame = .idle
        padWasActive = false
        guard let s = session else {
            lastStopResult = "未连接：请用实体手柄 Select 或断电"
            return
        }
        lastStopResult = "STOP 发送中…"
        Task {
            switch await s.emergencyStop() {
            case .success: self.lastStopResult = "STOP 已确认（速度归零；不是卸力，也不是物理急停）"
            case .failure(let e): self.lastStopResult = "STOP 未确认：\(e)"
            }
        }
    }

    func appWillResignActive() {
        if padWasActive { stop() } else { releasePad() }
    }

    func perform(_ action: DangerousAction) {
        guard let s = session, !repair.running else { return }
        busyAction = action.title
        Task {
            defer { self.busyAction = nil }
            do {
                switch action {
                case .start:
                    let which = try await s.startButton()
                    self.log("Start → \(which)")
                case .relax: try await s.request("robot.relax", [:])
                case .shutdown: try await s.request("robot.shutdown", nil, timeout: 8)
                case .initHome: try await s.request("robot.init", nil, timeout: 8)
                case .enableOff: try await s.request("robot.enable", ["on": false])
                }
                await s.refreshCatalog()
            } catch {
                self.log("\(action.title) 未执行：\(error)")
            }
        }
    }

    func doSkill(_ name: String) {
        guard let s = session, motionInputBlockedReason == nil else { return }
        Task { try? await s.request("robot.do", ["skill": .string(name)]) }
    }

    func playSound(_ tag: String) {
        guard let s = session else { return }
        Task { try? await s.request("robot.sound", ["tag": .string(tag)]) }
    }

    // MARK: 触屏手柄（20 Hz 连续意图，松手即释放）

    func updatePad(left: StickState? = nil, right: StickState? = nil, mouth: Double? = nil) {
        guard motionInputBlockedReason == nil else { return }
        if let left { padFrame.left = left }
        if let right { padFrame.right = right }
        if let mouth { padFrame.mouth = mouth }
    }

    func setPadMode(_ m: PadMode) {
        let old = padMode
        padMode = m
        if old == .body, m != .body, let s = session {
            Task { try? await s.sendIntents([("robot.pose", ["active": false])]) }
        }
    }

    func releasePad() {
        padFrame = .idle
    }

    private func startPadLoop() {
        padTask?.cancel()
        padTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self else { return }
                guard let s = self.session else { continue }
                let frame = self.padFrame
                let blocked = self.motionInputBlockedReason != nil
                if frame.isActive && !blocked {
                    self.padWasActive = true
                    let calls = PadMapper.intents(for: frame, mode: self.padMode, settings: self.settings.padSettings)
                    do { try await s.sendIntents(calls) } catch {
                        self.padFrame = .idle
                        self.log("摇杆输入未发送（不补发）：\(error)")
                    }
                } else if self.padWasActive {
                    self.padWasActive = false
                    try? await s.sendIntents(PadMapper.releaseIntents(mode: self.padMode))
                }
            }
        }
    }

    // MARK: 手柄连接修复（上游 gamepad_repair.py，原样在 Zero 上以 sudo 运行）

    var hasSudoPassword: Bool {
        sudoPassword != nil || (rememberSudoInKeychain && Keychain.getString(account: settings.sudoAccount) != nil)
    }

    /// 密码错误时丢弃内存和钥匙串中的 sudo 密码（不写日志）。
    func discardSudoPassword() {
        sudoPassword = nil
        Keychain.delete(account: settings.sudoAccount)
    }

    func forgetSudoPassword() {
        sudoPassword = nil
        Keychain.delete(account: settings.sudoAccount)
        log("已清除 Zero sudo 密码")
        objectWillChange.send()
    }

    /// - enteredPassword: 本次在界面输入的密码（可空：先用已记住的；都没有时与上游一样尝试 `sudo -n`）。
    func startRepair(address: String, operation: GamepadRepair.Operation, enteredPassword: String?) {
        guard let s = session, !repair.running else { return }
        guard GamepadRepair.normalizeAddress(address) != nil else {
            repair.error = GamepadRepair.Failure.invalidAddress.description
            return
        }
        let typed = enteredPassword.flatMap { $0.isEmpty ? nil : $0 }
        if let typed, !GamepadRepair.isValidSudoPassword(typed) {
            repair.error = GamepadRepair.Failure.invalidPassword.description
            return
        }
        let stored = rememberSudoInKeychain ? Keychain.getString(account: settings.sudoAccount) : nil
        let password = typed ?? sudoPassword ?? stored
        // 本端摇杆先松开（发送一次释放意图）；卸力与否完全由板上脚本按上游流程决定。
        releasePad()
        repair = RepairState(running: true, operation: operation)
        // 进度按到达顺序在主线程上处理。
        var cont: AsyncStream<RepairEvent>.Continuation!
        let events = AsyncStream<RepairEvent>(bufferingPolicy: .unbounded) { cont = $0 }
        let sink = cont!
        Task {
            for await e in events {
                switch e {
                case .progress(let p): self.repairProgress(p)
                case .detail(let d): self.log("手柄 / 详情：\(d)")
                }
            }
        }
        repairTask = Task {
            defer { sink.finish() }
            do {
                let receipt = try await s.runGamepadRepair(
                    address: address, operation: operation, password: password,
                    onProgress: { p in sink.yield(.progress(p)) },
                    onDetail: { d in sink.yield(.detail(d)) })
                // 上游：命令成功后才记住本次输入的密码。
                if let typed { self.rememberSudo(typed) }
                self.repair.receipt = receipt
                if receipt.completed && receipt.phase == "ready" && operation == .pair { self.repair.pairSucceeded = true }
            } catch let f as GamepadRepair.Failure {
                switch f {
                case .passwordRequired:
                    self.repair.needsPassword = true
                case .passwordIncorrect:
                    self.sudoPassword = nil
                    Keychain.delete(account: self.settings.sudoAccount)
                    self.repair.needsPassword = true
                case .timedOut:
                    if Task.isCancelled {
                        self.repair.error = "已停止等待。板上事务没有被中断：它有 120 秒上限，结束时会恢复它暂停过的服务；请稍后点「连接／修复」核对结果（不会重复配对）。"
                        self.repair.running = false
                        return
                    }
                default: break
                }
                self.repair.error = f.description
            } catch {
                self.repair.error = "手柄修复失败：\(error)"
            }
            self.repair.running = false
            self.refreshCatalog()
        }
    }

    func cancelRepairWait() {
        repairTask?.cancel()
    }

    func resolvedSudoPassword(entered: String?) -> String? {
        let typed = entered.flatMap { $0.isEmpty ? nil : $0 }
        let stored = rememberSudoInKeychain ? Keychain.getString(account: settings.sudoAccount) : nil
        return typed ?? sudoPassword ?? stored
    }

    func rememberSudo(_ pw: String) {
        sudoPassword = pw
        if rememberSudoInKeychain { Keychain.setString(pw, account: settings.sudoAccount) }
    }

    private func repairProgress(_ p: GamepadRepair.Progress) {
        if let i = repair.steps.firstIndex(where: { $0.phase == p.phase }) { repair.steps[i] = p } else { repair.steps.append(p) }
        repair.current = p
        if let e = p.evidence { repair.evidence = e }
        if ["success", "failed", "warning"].contains(p.status) {
            log("手柄 / \(p.title)：\(p.status == "success" ? "成功" : p.status == "failed" ? "失败" : "提示") · \(p.message)")
        }
    }
}

enum RepairEvent: Sendable {
    case progress(GamepadRepair.Progress)
    case detail(String)
}

struct RepairState {
    var running = false
    var operation: GamepadRepair.Operation = .repair
    var steps: [GamepadRepair.Progress] = []
    var current: GamepadRepair.Progress?
    var evidence: GamepadRepair.Evidence?
    var receipt: GamepadRepair.Receipt?
    var error: String?
    var needsPassword = false
    var pairSucceeded = false
}
