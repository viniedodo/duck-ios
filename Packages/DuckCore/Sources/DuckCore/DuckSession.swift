import Foundation

public struct ConnectionConfig: Sendable {
    public var host: String
    public var port: Int
    public var username: String
    public var auth: SSHAuth
    public var hostKey: HostKeyPolicy
    public var robotdSocket: String
    public var tofSocket: String
    /// robot.subscribe 的频率。上游 SSH 原始流跟随 50 Hz；手机端显示 10 Hz 足够且省电。
    public var stateHz: Int

    public init(host: String, port: Int = 22, username: String = "radxa", auth: SSHAuth,
                hostKey: HostKeyPolicy, robotdSocket: String = RemoteCommands.robotdSocket,
                tofSocket: String = RemoteCommands.tofdSocket, stateHz: Int = 10) {
        self.host = host
        self.port = port
        self.username = username
        self.auth = auth
        self.hostKey = hostKey
        self.robotdSocket = robotdSocket
        self.tofSocket = tofSocket
        self.stateHz = min(max(stateHz, 1), 50)
    }
}

public enum LinkName: String, Sendable, CaseIterable {
    case control = "控制"
    case state = "姿态流"
    case poll = "健康/舵机"
    case tof = "ToF"
    case system = "系统信息"
}

public enum SessionEvent: Sendable {
    case link(LinkName, up: Bool, detail: String)
    case health(HealthReport)
    case state(RobotStateSnapshot)
    case capabilities(JSONValue)
    case bus(BusStatusReport)
    case tofSubscription(TofSubscription)
    case tof(TofFrameData)
    case system(SystemInfo)
    case skills(SkillsReport)
    case policies(PoliciesReport)
    case bindings([PadBindingInfo])
    case log(String)
    case closed(String)
}

/// 一次到鸭子的会话：一条 SSH 连接 + 若干 exec 桥（每条对应上游中控的一条 SSH 通道）。
/// 只读数据流自动重连（间隔 2 秒，与 agent.py 的 `stop.wait(2)` 相同）；控制请求失败绝不重发。
public actor DuckSession {
    public nonisolated let events: AsyncStream<SessionEvent>
    private let emit: AsyncStream<SessionEvent>.Continuation
    public nonisolated let config: ConnectionConfig
    public nonisolated let hostFingerprint: String
    private let ssh: DuckSSHConnection
    private var control: RPCClient?
    /// STOP 专用链路：不与其它请求排队（robotd 对同一连接按序处理，robot.init 等可能耗时数秒）。
    private var stopLink: RPCClient?
    private var tasks: [LinkName: Task<Void, Never>] = [:]
    private var busInterval: Double = 1.0
    private var lastTargets: [Double?] = []
    private var closed = false

    private init(config: ConnectionConfig, ssh: DuckSSHConnection) {
        self.config = config
        self.ssh = ssh
        self.hostFingerprint = ssh.hostFingerprint
        var c: AsyncStream<SessionEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(256)) { c = $0 }
        self.emit = c
    }

    public static func connect(_ config: ConnectionConfig) async throws -> DuckSession {
        let ssh = try await DuckSSHConnection.connect(host: config.host, port: config.port, username: config.username,
                                                      auth: config.auth, hostKey: config.hostKey)
        let session = DuckSession(config: config, ssh: ssh)
        await session.watchSSH()
        return session
    }

    private func watchSSH() {
        ssh.closeFuture.whenComplete { [weak self] _ in
            Task { await self?.shutdown(reason: "SSH 连接已断开") }
        }
    }

    // MARK: 链路

    private func openLink(_ name: LinkName, socket: String) async throws -> RPCClient {
        let exec = try await ssh.openExec(try RemoteCommands.bridge(socketPath: socket))
        let client = RPCClient(name: name.rawValue, channel: exec)
        await client.start()
        return client
    }

    private func controlLink() async throws -> RPCClient {
        if closed { throw DuckSSHError.closed }
        if let c = control, await !c.isClosed { return c }
        let c = try await openLink(.control, socket: config.robotdSocket)
        control = c
        emit.yield(.link(.control, up: true, detail: config.robotdSocket))
        return c
    }

    private func prepareStopLink() async {
        if let s = stopLink, await !s.isClosed { return }
        stopLink = try? await openLink(.control, socket: config.robotdSocket)
    }

    public func startStreams() async {
        guard !closed else { return }
        await prepareStopLink()
        if tasks[.state] == nil { tasks[.state] = Task { await self.stateLoop() } }
        if tasks[.poll] == nil { tasks[.poll] = Task { await self.pollLoop() } }
        if tasks[.system] == nil { tasks[.system] = Task { await self.systemLoop() } }
    }

    public func setTof(enabled: Bool) {
        if enabled, !closed, tasks[.tof] == nil {
            tasks[.tof] = Task { await self.tofLoop() }
        } else if !enabled, let t = tasks.removeValue(forKey: .tof) {
            t.cancel()
            emit.yield(.link(.tof, up: false, detail: "已暂停（离开传感器页）"))
        }
    }

    /// 舵机页可见时加快到 0.25 s；其他页面 1 s（只用于读取 homed 等状态）。
    public func setBusInterval(_ seconds: Double) {
        busInterval = min(max(seconds, 0.1), 5)
    }

    private func retryDelay() async {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
    }

    private func stateLoop() async {
        while !Task.isCancelled && !closed {
            do {
                let link = try await openLink(.state, socket: config.robotdSocket)
                let caps = try await link.request("robot.subscribe", ["hz": .num(Double(config.stateHz))], timeout: 5)
                emit.yield(.capabilities(caps))
                emit.yield(.link(.state, up: true, detail: "robot.subscribe \(config.stateHz) Hz"))
                for await note in link.notifications {
                    if Task.isCancelled { break }
                    guard note.method == "robot.state" else { continue }
                    let s = RobotStateSnapshot(note.params)
                    lastTargets = s.targets
                    emit.yield(.state(s))
                }
                await link.close()
                emit.yield(.link(.state, up: false, detail: "姿态流已结束，2 秒后重连"))
            } catch {
                emit.yield(.link(.state, up: false, detail: "\(error)"))
            }
            await retryDelay()
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled && !closed {
            do {
                let link = try await openLink(.poll, socket: config.robotdSocket)
                emit.yield(.link(.poll, up: true, detail: "robot.health / robot.busStatus"))
                var lastHealth = Date.distantPast
                while !Task.isCancelled && !closed {
                    if Date().timeIntervalSince(lastHealth) >= 1 {
                        let h = try await link.request("robot.health", nil, timeout: 3, requireAccepted: false)
                        emit.yield(.health(HealthReport(h)))
                        lastHealth = Date()
                    }
                    let b = try await link.request("robot.busStatus", nil, timeout: 3, requireAccepted: false)
                    emit.yield(.bus(BusStatusReport(b, targets: lastTargets)))
                    try await Task.sleep(nanoseconds: UInt64(min(busInterval, 1) * 1_000_000_000))
                }
                await link.close()
            } catch is CancellationError {
                return
            } catch {
                emit.yield(.link(.poll, up: false, detail: "\(error)"))
            }
            await retryDelay()
        }
    }

    private func tofLoop() async {
        while !Task.isCancelled && !closed {
            do {
                let link = try await openLink(.tof, socket: config.tofSocket)
                let sub = TofSubscription(try await link.request("tof.stream", nil, timeout: 5, requireAccepted: false))
                emit.yield(.tofSubscription(sub))
                guard sub.accepted else {
                    emit.yield(.link(.tof, up: false, detail: sub.unavailable ?? "tofd 未接受订阅"))
                    await link.close()
                    await retryDelay()
                    continue
                }
                emit.yield(.link(.tof, up: true, detail: sub.sensor ?? "tof.stream"))
                for await note in link.notifications {
                    if Task.isCancelled { break }
                    guard note.method == "tof.frame", let f = TofFrameData(note.params) else { continue }
                    emit.yield(.tof(f))
                }
                await link.close()
            } catch {
                emit.yield(.link(.tof, up: false, detail: "\(error)"))
            }
            if Task.isCancelled { return }
            await retryDelay()
        }
    }

    private func systemLoop() async {
        while !Task.isCancelled && !closed {
            do {
                let exec = try await ssh.openExec(RemoteCommands.systemInfo())
                emit.yield(.link(.system, up: true, detail: "只读 /proc、/sys、/run"))
                var framer = LineFramer()
                for try await chunk in exec.inbound {
                    if Task.isCancelled { break }
                    for line in try framer.append(chunk) where !line.isEmpty {
                        if let v = try? JSONValue.parse(line) { emit.yield(.system(SystemInfo(v))) }
                    }
                }
                let err = exec.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                exec.close()
                emit.yield(.link(.system, up: false, detail: err.isEmpty ? "系统信息通道结束" : String(err.suffix(300))))
            } catch {
                emit.yield(.link(.system, up: false, detail: "\(error)"))
            }
            await retryDelay()
        }
    }

    // MARK: 目录（技能、策略、手柄绑定）

    public func refreshCatalog() async {
        do {
            let c = try await controlLink()
            if let v = try? await c.request("robot.skills", nil, timeout: 4, requireAccepted: false) {
                emit.yield(.skills(SkillsReport(v)))
            }
            if let v = try? await c.request("robot.policies", nil, timeout: 4, requireAccepted: false) {
                emit.yield(.policies(PoliciesReport(v)))
            }
            if let v = try? await c.request("pad.bindings", nil, timeout: 4, requireAccepted: false) {
                emit.yield(.bindings(PadBindings.parse(v)))
            }
        } catch {
            emit.yield(.log("读取动作目录失败：\(error)"))
        }
    }

    // MARK: 控制

    /// 连续意图（通知）。失败只报告，不重发。
    public func sendIntents(_ calls: [(String, JSONValue)]) async throws {
        let c = try await controlLink()
        do { try await c.notify(batch: calls) } catch {
            control = nil
            throw error
        }
    }

    /// 离散请求（有回执）。
    @discardableResult
    public func request(_ method: String, _ params: JSONValue? = nil, timeout: Double = 4) async throws -> JSONValue {
        let c = try await controlLink()
        do {
            let r = try await c.request(method, params, timeout: timeout)
            emit.yield(.log("\(method) 已接受"))
            return r
        } catch {
            if case RPCError.disconnected = error { control = nil }
            emit.yield(.log("\(method) 失败：\(error)"))
            throw error
        }
    }

    /// 实体手柄 Start 的同款逻辑（remote_input.py）：已 HOME → `robot.enable {on:false, toggle:true}`
    /// 切换策略；未 HOME → `robot.init` 上力回 HOME。返回实际调用的方法名。
    public func startButton() async throws -> String {
        let bus = try await request("robot.busStatus", nil)
        if bus["homed"]?.bool == true {
            try await request("robot.enable", ["on": false, "toggle": true])
            return "robot.enable(toggle)"
        } else {
            try await request("robot.init", nil, timeout: 8)
            return "robot.init"
        }
    }

    /// 停止：清零连续意图 + `robot.stop`。控制链路不通时会尝试新开一条。
    public func emergencyStop() async -> Result<Void, Error> {
        // 控制链路上的连续意图先清零（覆盖"最后写入者"），再在专用链路上请求 robot.stop。
        if let c = control, await !c.isClosed { try? await c.notify(batch: PadMapper.stopNotifications) }
        do {
            await prepareStopLink()
            let s: RPCClient
            if let ready = stopLink { s = ready } else { s = try await controlLink() }
            try? await s.notify(batch: PadMapper.stopNotifications)
            _ = try await s.request("robot.stop", nil, timeout: 3)
            emit.yield(.log("STOP：已清零速度并收到 robot.stop 回执"))
            return .success(())
        } catch {
            stopLink = nil
            emit.yield(.log("STOP 未确认：\(error)。请用实体手柄 Select 卸力或直接断电。"))
            return .failure(error)
        }
    }

    // MARK: 关闭

    public func close() async {
        await shutdown(reason: "已断开")
    }

    private func shutdown(reason: String) async {
        guard !closed else { return }
        closed = true
        for (_, t) in tasks { t.cancel() }
        tasks.removeAll()
        if let c = control { await c.close() }
        if let s = stopLink { await s.close() }
        control = nil
        stopLink = nil
        ssh.close()
        emit.yield(.closed(reason))
        emit.finish()
    }
}
