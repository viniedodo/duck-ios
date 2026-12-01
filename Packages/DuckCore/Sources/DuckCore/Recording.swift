import Foundation

/// 在手机上记录与回放 `robot.state` / 总线 / ToF 快照，格式兼容上游
/// `microduck-console-recording/v1`（console.py 把 PC 内存里 10 Hz、最多 1200 帧的 history 导出）。
/// 板上不另存这份记录；这是中控侧的等价实现。
public enum Recording {
    public static let schema = "microduck-console-recording/v1"
    public static let diagnosticSchema = "microduck-console-diagnostic/v1"
    public static let maxFrames = 1200
    public static let maxBytes = 64 * 1024 * 1024
    public static let baseline = UpstreamRelease.officialBaseline

    public struct Frame: Equatable, Sendable {
        public var at: Double
        public var snapshot: JSONValue
        public init(at: Double, snapshot: JSONValue) {
            self.at = at
            self.snapshot = snapshot
        }
    }

    public struct Command: Equatable, Sendable {
        public var at: Double
        public var recordedAt: Double
        public var action: String
        public var status: String?
        public var message: String?
        public var error: String?
        public var phase: String?
        public var extra: JSONValue?
    }

    public final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [Frame] = []
        private var commands: [Command] = []
        public private(set) var recording = false
        public var startedAt: Double?

        public init() {}

        public func start() {
            lock.withLock {
                frames.removeAll(keepingCapacity: true)
                commands.removeAll(keepingCapacity: true)
                recording = true
                startedAt = Date().timeIntervalSince1970
            }
        }

        public func stop() {
            lock.withLock { recording = false }
        }

        public func ingest(snapshot: JSONValue, at: Double = Date().timeIntervalSince1970) {
            lock.withLock {
                guard recording else { return }
                frames.append(Frame(at: at, snapshot: snapshot))
                if frames.count > Recording.maxFrames { frames.removeFirst(frames.count - Recording.maxFrames) }
            }
        }

        public func recordCommand(_ c: Command) {
            lock.withLock {
                commands.append(c)
                if commands.count > 150 { commands.removeFirst(commands.count - 150) }
            }
        }

        public func exportRecording(mode: String = "live") throws -> Data {
            let (fs, cs, created) = lock.withLock { (frames, commands, startedAt ?? Date().timeIntervalSince1970) }
            var frameValues: [JSONValue] = []
            for f in fs {
                if var o = f.snapshot.object {
                    if o["at"] == nil { o["at"] = .number(f.at) }
                    frameValues.append(.object(o))
                } else {
                    frameValues.append(.object(["at": .number(f.at), "snapshot": f.snapshot]))
                }
            }
            if frameValues.isEmpty {
                frameValues = [.object(["at": .number(created)])]
            }
            let cmds: [JSONValue] = cs.map { c in
                var o: [String: JSONValue] = [
                    "at": .number(c.at),
                    "recorded_at": .number(c.recordedAt),
                    "action": .string(c.action),
                ]
                if let s = c.status { o["status"] = .string(s) }
                if let m = c.message { o["message"] = .string(m) }
                if let e = c.error { o["error"] = .string(e) }
                if let p = c.phase { o["phase"] = .string(p) }
                return .object(o)
            }
            let root = JSONValue.object([
                "schema": .string(Recording.schema),
                "baseline": .string(Recording.baseline),
                "mode": .string(mode),
                "created_at": .number(created),
                "frames": .array(frameValues),
                "service_commands": .array(cmds),
            ])
            let data = try root.serialized()
            if data.count > Recording.maxBytes { throw ExportError.tooLarge }
            return data
        }

        public func frameCount() -> Int { lock.withLock { frames.count } }
        public func allFrames() -> [Frame] { lock.withLock { frames } }
        public func allCommands() -> [Command] { lock.withLock { commands } }
    }

    public enum ExportError: Error, Equatable { case tooLarge, invalidRecording }

    /// 上游 `validateRecording`：schema 必须是 recording v1，帧数有上限，时间顺序不能乱。
    public static func validate(_ data: Data) throws -> JSONValue {
        if data.count > maxBytes { throw ExportError.tooLarge }
        guard let v = try? JSONValue.parse(data), v["schema"]?.string == schema else {
            throw ExportError.invalidRecording
        }
        guard let frames = v["frames"]?.array, frames.count <= maxFrames else {
            throw ExportError.invalidRecording
        }
        var previous = -Double.infinity
        for f in frames {
            let at = f["at"]?.double ?? previous
            if at < previous { throw ExportError.invalidRecording }
            previous = at
        }
        return v
    }
}
