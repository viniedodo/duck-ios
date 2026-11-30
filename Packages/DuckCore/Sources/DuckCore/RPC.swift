import Foundation

/// 一条双向字节通道：SSH exec 桥、或测试用的内存管道。
/// `inbound` 只能有一个消费者。
public protocol ByteChannel: AnyObject, Sendable {
    var inbound: AsyncThrowingStream<Data, Error> { get }
    func send(_ data: Data) async throws
    func close()
}

public struct RPCNotification: Sendable, Equatable {
    public let method: String
    public let params: JSONValue
}

public enum RPCError: Error, Equatable, CustomStringConvertible {
    /// robotd 返回了 JSON-RPC error 对象。
    case remote(code: Int, message: String)
    /// 结果里 `accepted: false`，robotd 拒绝了这次意图（附原因）。
    case refused(String)
    case timeout(String)
    case disconnected(String)
    case badResponse(String)

    public var description: String {
        switch self {
        case .remote(let code, let message): return "robotd 错误 \(code)：\(message)"
        case .refused(let reason): return "robotd 拒绝：\(reason)"
        case .timeout(let method): return "\(method) 回执超时；未重发"
        case .disconnected(let why): return "连接已断开：\(why)"
        case .badResponse(let why): return "回执无效：\(why)"
        }
    }
}

/// JSON-RPC 2.0 消息编码，一行一条，与上游 agent.py / remote_input.py 的写法一致：
/// `{"jsonrpc":"2.0","id":N,"method":M,"params":{...}}\n`；连续意图（move/head/pose/mouth）不带 id。
public enum RPCWire {
    public static func request(id: Int, method: String, params: JSONValue?) throws -> Data {
        var o: [String: JSONValue] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { o["params"] = params }
        var d = try JSONValue.object(o).serialized()
        d.append(0x0A)
        return d
    }

    public static func notification(method: String, params: JSONValue?) throws -> Data {
        var o: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { o["params"] = params }
        var d = try JSONValue.object(o).serialized()
        d.append(0x0A)
        return d
    }

    public enum Incoming: Equatable {
        case response(id: Int, result: JSONValue?, error: JSONValue?)
        case notification(RPCNotification)
        case other
    }

    public static func decode(line: Data) throws -> Incoming {
        let v = try JSONValue.parse(line)
        guard case .object(let o) = v else { throw RPCError.badResponse("IPC 消息必须是对象") }
        if let id = o["id"]?.int {
            return .response(id: id, result: o["result"], error: o["error"])
        }
        if let m = o["method"]?.string {
            return .notification(RPCNotification(method: m, params: o["params"] ?? .null))
        }
        return .other
    }
}

/// 一条 robotd/tofd 连接上的 JSON-RPC 客户端。请求按 id 匹配回执；失败绝不自动重发
///（上游中控的原则："动作不会自动重发"）。
public actor RPCClient {
    public nonisolated let name: String
    private let channel: ByteChannel
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var pendingMethod: [Int: String] = [:]
    private var closedReason: String?
    private var reader: Task<Void, Never>?
    private let noteContinuation: AsyncStream<RPCNotification>.Continuation
    public nonisolated let notifications: AsyncStream<RPCNotification>

    public init(name: String, channel: ByteChannel) {
        self.name = name
        self.channel = channel
        var cont: AsyncStream<RPCNotification>.Continuation!
        self.notifications = AsyncStream(bufferingPolicy: .bufferingNewest(64)) { cont = $0 }
        self.noteContinuation = cont
    }

    public func start() {
        guard reader == nil else { return }
        let channel = self.channel
        reader = Task { [weak self] in
            var framer = LineFramer()
            do {
                for try await chunk in channel.inbound {
                    let lines = try framer.append(chunk)
                    for line in lines where !line.isEmpty {
                        await self?.handle(line: line)
                    }
                }
                await self?.finish("对端关闭")
            } catch {
                await self?.finish(String(describing: error))
            }
        }
    }

    public var isClosed: Bool { closedReason != nil }

    private func handle(line: Data) {
        let incoming: RPCWire.Incoming
        do { incoming = try RPCWire.decode(line: line) } catch {
            finish("收到无效 JSON 行")
            return
        }
        switch incoming {
        case .response(let id, let result, let error):
            guard let cont = pending.removeValue(forKey: id) else { return }
            pendingMethod.removeValue(forKey: id)
            if let error, !error.isNull {
                let code = error["code"]?.int ?? 0
                let message = error["message"]?.string ?? String(describing: error)
                cont.resume(throwing: RPCError.remote(code: code, message: message))
            } else {
                cont.resume(returning: result ?? .null)
            }
        case .notification(let n):
            noteContinuation.yield(n)
        case .other:
            break
        }
    }

    private func finish(_ reason: String) {
        guard closedReason == nil else { return }
        closedReason = reason
        for (_, cont) in pending { cont.resume(throwing: RPCError.disconnected(reason)) }
        pending.removeAll()
        pendingMethod.removeAll()
        noteContinuation.finish()
        channel.close()
    }

    public func close() {
        reader?.cancel()
        finish("本机关闭")
    }

    /// 发送一个请求并等回执。`requireAccepted` 为真时，`{"accepted":false,"reason":…}` 抛出 `.refused`，
    /// 与上游 remote_input.py `Robot.request` 的判定相同。
    public func request(_ method: String, _ params: JSONValue? = nil,
                        timeout: Double = 3.0, requireAccepted: Bool = true) async throws -> JSONValue {
        if let closedReason { throw RPCError.disconnected(closedReason) }
        nextID += 1
        let id = nextID
        let data = try RPCWire.request(id: id, method: method, params: params)
        let result: JSONValue = try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            pendingMethod[id] = method
            Task {
                do { try await channel.send(data) } catch { self.fail(id: id, error: RPCError.disconnected(String(describing: error))) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.fail(id: id, error: RPCError.timeout(method))
            }
        }
        if requireAccepted, result["accepted"]?.bool == false {
            throw RPCError.refused(result["reason"]?.string ?? "\(method) 未被接受")
        }
        return result
    }

    private func fail(id: Int, error: Error) {
        guard let cont = pending.removeValue(forKey: id) else { return }
        pendingMethod.removeValue(forKey: id)
        cont.resume(throwing: error)
    }

    /// 连续意图：通知，无 id、无回执（robotd 对 move/head/pose/mouth 的约定）。
    public func notify(_ method: String, _ params: JSONValue? = nil) async throws {
        if let closedReason { throw RPCError.disconnected(closedReason) }
        try await channel.send(try RPCWire.notification(method: method, params: params))
    }

    /// 一次写入多条通知，保持顺序（上游 `Robot.notify(calls)` 也是拼成一次 sendall）。
    public func notify(batch calls: [(String, JSONValue)]) async throws {
        if let closedReason { throw RPCError.disconnected(closedReason) }
        guard !calls.isEmpty else { return }
        var d = Data()
        for (m, p) in calls { d.append(try RPCWire.notification(method: m, params: p)) }
        try await channel.send(d)
    }
}
