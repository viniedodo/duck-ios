import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH

/// SSH 登录方式。上游 PC 中控用 OpenSSH（密码经 askpass 或免密公钥）；
/// 这里用 SwiftNIO SSH 原生实现同样两种方式。
public enum SSHAuth: Sendable {
    case password(String)
    /// 本机生成的 Ed25519 私钥（32 字节原始种子，存 Keychain）。
    case ed25519(rawRepresentation: Data)
}

public enum DuckSSHError: Error, CustomStringConvertible, Equatable {
    /// 主机公钥尚未被用户确认。附 SHA256 指纹与 OpenSSH 格式公钥，交给界面提示用户核对。
    case unknownHostKey(fingerprint: String, openSSH: String)
    /// 已保存的指纹与本次不同 —— 可能换了卡/重装系统，也可能是中间人。拒绝连接。
    case hostKeyMismatch(expected: String, got: String)
    case authMethodUnavailable(String)
    case authenticationFailed
    case channelFailed(String)
    case execRejected(String)
    case closed

    public var description: String {
        switch self {
        case .unknownHostKey(let fp, _): return "首次连接这台设备，请核对主机指纹 \(fp)"
        case .hostKeyMismatch(let e, let g): return "主机指纹与已保存记录不一致（已保存 \(e)，本次 \(g)）。已拒绝连接；如确认重装过系统，请在设置里清除该主机记录。"
        case .authMethodUnavailable(let m): return "Zero 的 SSH 不接受此登录方式：\(m)"
        case .authenticationFailed: return "SSH 登录失败，请检查用户名、密码或公钥"
        case .channelFailed(let why): return "SSH 通道建立失败：\(why)"
        case .execRejected(let cmd): return "Zero 拒绝执行远端命令：\(cmd)"
        case .closed: return "SSH 连接已关闭"
        }
    }
}

public enum HostKeyFingerprint {
    /// 与 `ssh-keygen -lf` 相同的 `SHA256:<base64 无填充>` 指纹。
    public static func sha256(openSSH line: String) -> String? {
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = SHA256.hash(data: blob)
        var b64 = Data(digest).base64EncodedString()
        while b64.hasSuffix("=") { b64.removeLast() }
        return "SHA256:" + b64
    }
}

public struct HostKeyPolicy: Sendable {
    /// 已保存的指纹（nil = 从未确认过）。
    public var pinned: String?
    /// 用户刚刚在界面上确认的指纹（只对这一次连接有效，连接成功后由调用方保存）。
    public var acceptOnce: String?
    public init(pinned: String?, acceptOnce: String? = nil) {
        self.pinned = pinned
        self.acceptOnce = acceptOnce
    }
}

final class PinnedHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let policy: HostKeyPolicy
    let observed = NIOLockedValueBox<(String, String)?>(nil)

    init(policy: HostKeyPolicy) { self.policy = policy }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        guard let fp = HostKeyFingerprint.sha256(openSSH: line) else {
            validationCompletePromise.fail(DuckSSHError.channelFailed("无法解析主机公钥"))
            return
        }
        observed.withLockedValue { $0 = (fp, line) }
        if let pinned = policy.pinned {
            if pinned == fp { validationCompletePromise.succeed(()) }
            else { validationCompletePromise.fail(DuckSSHError.hostKeyMismatch(expected: pinned, got: fp)) }
            return
        }
        if policy.acceptOnce == fp {
            validationCompletePromise.succeed(())
        } else {
            validationCompletePromise.fail(DuckSSHError.unknownHostKey(fingerprint: fp, openSSH: line))
        }
    }
}

final class SingleOfferAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let username: String
    let auth: SSHAuth
    private let offered = NIOLockedValueBox(false)

    init(username: String, auth: SSHAuth) {
        self.username = username
        self.auth = auth
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        // 只提交一次；被拒绝后不再重试（避免触发 fail2ban 之类的封锁）。
        if offered.withLockedValue({ let was = $0; $0 = true; return was }) {
            nextChallengePromise.fail(DuckSSHError.authenticationFailed)
            return
        }
        switch auth {
        case .password(let pw):
            guard availableMethods.contains(.password) else {
                nextChallengePromise.fail(DuckSSHError.authMethodUnavailable("密码（Zero 可能只开了公钥登录，可改用本机密钥）"))
                return
            }
            nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .password(.init(password: pw))))
        case .ed25519(let raw):
            guard availableMethods.contains(.publicKey) else {
                nextChallengePromise.fail(DuckSSHError.authMethodUnavailable("公钥"))
                return
            }
            do {
                let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
                nextChallengePromise.succeed(.init(username: username, serviceName: "",
                                                   offer: .privateKey(.init(privateKey: NIOSSHPrivateKey(ed25519Key: key)))))
            } catch {
                nextChallengePromise.fail(DuckSSHError.authMethodUnavailable("本机密钥损坏"))
            }
        }
    }
}

/// 生成本机 Ed25519 登录密钥。返回（私钥原始字节，OpenSSH 公钥行）。
public enum DeviceKey {
    public static func generate(comment: String = "duck-console-ios") -> (raw: Data, publicLine: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation, publicLine(raw: key.rawRepresentation, comment: comment) ?? "")
    }

    public static func publicLine(raw: Data, comment: String = "duck-console-ios") -> String? {
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { return nil }
        let pub = NIOSSHPrivateKey(ed25519Key: key).publicKey
        return String(openSSHPublicKey: pub) + " " + comment
    }
}

private final class ErrorCloseHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    let onError: @Sendable (Error) -> Void
    init(onError: @escaping @Sendable (Error) -> Void) { self.onError = onError }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(error)
        context.close(promise: nil)
    }
}

/// 一条到 Zero 的 SSH 连接；其上可以开多个 exec 通道（每个桥接一个 Unix socket）。
public final class DuckSSHConnection: @unchecked Sendable {
    public let host: String
    public let port: Int
    private let group: MultiThreadedEventLoopGroup
    private let channel: Channel
    /// 本次连接实际看到的主机指纹（连接成功后由调用方保存）。
    public let hostFingerprint: String
    private let lastError = NIOLockedValueBox<Error?>(nil)

    private init(host: String, port: Int, group: MultiThreadedEventLoopGroup, channel: Channel, fingerprint: String) {
        self.host = host
        self.port = port
        self.group = group
        self.channel = channel
        self.hostFingerprint = fingerprint
    }

    public var isActive: Bool { channel.isActive }

    public var closeFuture: EventLoopFuture<Void> { channel.closeFuture }

    public static func connect(host: String, port: Int = 22, username: String, auth: SSHAuth,
                               hostKey: HostKeyPolicy, timeoutSeconds: Int64 = 8) async throws -> DuckSSHConnection {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let hostDelegate = PinnedHostKeyDelegate(policy: hostKey)
        let authDelegate = SingleOfferAuthDelegate(username: username, auth: auth)
        let errorBox = NIOLockedValueBox<Error?>(nil)
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(timeoutSeconds))
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let sync = channel.pipeline.syncOperations
                    try sync.addHandler(NIOSSHHandler(role: .client(.init(userAuthDelegate: authDelegate,
                                                                            serverAuthDelegate: hostDelegate)),
                                                      allocator: channel.allocator,
                                                      inboundChildChannelInitializer: nil))
                    try sync.addHandler(ErrorCloseHandler { error in errorBox.withLockedValue { if $0 == nil { $0 = error } } })
                }
            }
        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: host, port: port).get()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        // 在第一个 exec 通道建立之前，NIOSSH 已完成密钥交换和认证；这里用一个空会话探测，
        // 以便把主机指纹/认证失败作为明确错误返回，而不是在后续通道上才暴露。
        let conn = DuckSSHConnection(host: host, port: port, group: group, channel: channel, fingerprint: "")
        do {
            let probe = try await conn.openExec("true", probe: true)
            probe.close()
        } catch {
            let underlying = errorBox.withLockedValue { $0 }
            try? await channel.close()
            try? await group.shutdownGracefully()
            throw underlying ?? error
        }
        let fp = hostDelegate.observed.withLockedValue { $0?.0 } ?? ""
        return DuckSSHConnection(host: host, port: port, group: group, channel: channel, fingerprint: fp)
    }

    /// 在 Zero 上执行一条命令，返回双向字节通道（stdin ↔ stdout）。
    public func openExec(_ command: String, probe: Bool = false) async throws -> ExecChannel {
        let exec = ExecChannel(command: command)
        let parent = channel
        let promise = parent.eventLoop.makePromise(of: Channel.self)
        parent.eventLoop.execute {
            do {
                let ssh = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(promise) { child, type in
                    guard type == .session else {
                        return child.eventLoop.makeFailedFuture(DuckSSHError.channelFailed("通道类型不符"))
                    }
                    return child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(ExecHandler(owner: exec))
                    }
                }
            } catch {
                promise.fail(error)
            }
        }
        let child = try await promise.futureResult.get()
        exec.attach(child)
        try await exec.waitStarted()
        return exec
    }

    public func close() {
        channel.close(promise: nil)
        let group = self.group
        Task.detached { try? await group.shutdownGracefully() }
    }
}

/// exec 通道：stdout 作为 `inbound`，`send` 写 stdin。stderr 只保留最后 4 KiB 用于诊断。
public final class ExecChannel: ByteChannel, @unchecked Sendable {
    public let command: String
    public let inbound: AsyncThrowingStream<Data, Error>
    let continuation: AsyncThrowingStream<Data, Error>.Continuation
    /// 远端 stderr 的原始字节流（缓冲；通道结束时结束）。
    public let stderrStream: AsyncStream<Data>
    let stderrContinuation: AsyncStream<Data>.Continuation
    private let state = NIOLockedValueBox(State())

    struct State {
        var channel: Channel?
        var started: CheckedContinuation<Void, Error>?
        var startResult: Result<Void, Error>?
        var stderr = Data()
        var exitStatus: Int?
        var finished = false
    }

    init(command: String) {
        self.command = command
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        self.inbound = AsyncThrowingStream(bufferingPolicy: .unbounded) { c = $0 }
        self.continuation = c
        var e: AsyncStream<Data>.Continuation!
        self.stderrStream = AsyncStream(bufferingPolicy: .unbounded) { e = $0 }
        self.stderrContinuation = e
    }

    func attach(_ channel: Channel) {
        state.withLockedValue { $0.channel = channel }
    }

    public var stderrText: String {
        String(decoding: state.withLockedValue { $0.stderr }, as: UTF8.self)
    }

    public var exitStatus: Int? { state.withLockedValue { $0.exitStatus } }

    func waitStarted() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let ready: Result<Void, Error>? = state.withLockedValue { s in
                if let r = s.startResult { return r }
                s.started = cont
                return nil
            }
            if let ready { cont.resume(with: ready) }
        }
    }

    func markStarted(_ result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = state.withLockedValue { s in
            guard s.startResult == nil else { return nil }
            s.startResult = result
            let c = s.started
            s.started = nil
            return c
        }
        cont?.resume(with: result)
    }

    func received(stdout: ByteBuffer) {
        continuation.yield(Data(stdout.readableBytesView))
    }

    func received(stderr: ByteBuffer) {
        stderrContinuation.yield(Data(stderr.readableBytesView))
        state.withLockedValue { s in
            s.stderr.append(contentsOf: stderr.readableBytesView)
            if s.stderr.count > 4096 { s.stderr = s.stderr.suffix(4096) }
        }
    }

    func exited(_ status: Int) {
        state.withLockedValue { $0.exitStatus = status }
    }

    func finished(error: Error?) {
        let first = state.withLockedValue { s -> Bool in
            let was = s.finished
            s.finished = true
            return !was
        }
        guard first else { return }
        markStarted(.failure(error ?? DuckSSHError.closed))
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }

    /// 通道完全关闭（stderr 结束、退出码已到或不会再到）。
    func channelClosed() {
        stderrContinuation.finish()
    }

    /// 发送 EOF（关闭本端 stdin 方向），远端读到 EOF。
    public func sendEOF() async throws {
        guard let ch = state.withLockedValue({ $0.channel }), ch.isActive else { throw DuckSSHError.closed }
        try await ch.close(mode: .output).get()
    }

    /// 等待通道关闭，返回远端退出码（远端未报告时为 nil）。
    public func waitClosed() async -> Int? {
        if let ch = state.withLockedValue({ $0.channel }) { try? await ch.closeFuture.get() }
        return exitStatus
    }

    public func send(_ data: Data) async throws {
        guard let ch = state.withLockedValue({ $0.channel }), ch.isActive else { throw DuckSSHError.closed }
        var buf = ch.allocator.buffer(capacity: data.count)
        buf.writeBytes(data)
        try await ch.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buf))).get()
    }

    public func close() {
        let ch = state.withLockedValue { $0.channel }
        ch?.close(promise: nil)
        finished(error: nil)
        if ch == nil { channelClosed() }
    }
}

final class ExecHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    let owner: ExecChannel

    init(owner: ExecChannel) { self.owner = owner }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { [owner] error in
            owner.finished(error: error)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        let request = SSHChannelRequestEvent.ExecRequest(command: owner.command, wantReply: true)
        context.triggerUserOutboundEvent(request).whenFailure { [owner] error in
            owner.markStarted(.failure(error))
        }
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            owner.markStarted(.success(()))
        case is ChannelFailureEvent:
            owner.markStarted(.failure(DuckSSHError.execRejected(owner.command)))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            owner.exited(status.exitStatus)
        case ChannelEvent.inputClosed:
            owner.finished(error: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let bytes) = message.data else { return }
        switch message.type {
        case .channel: owner.received(stdout: bytes)
        case .stdErr: owner.received(stderr: bytes)
        default: break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        owner.finished(error: nil)
        owner.channelClosed()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        owner.finished(error: error)
        context.close(promise: nil)
    }
}
