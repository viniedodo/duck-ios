import Foundation

/// 手柄连接修复（GameSir Nova 2 Lite）——逐条对应上游 V315：
/// - 板上事务：`gamepad_repair.py`（原样嵌入，见 `UpstreamScripts.gamepadRepair`），以 root 运行；
/// - 提权方式：`service_control.ServiceControl._manage`：
///   `sudo -S -p '' -- python3 -u -c WRAPPER_SOURCE python3 -u -c <脚本> <JSON>`（没有已知密码时用 `sudo -n`），
///   密码只经 stdin 帧（`manage_stdin.framed_input`）传入，从不出现在命令行或日志里；
/// - 进度：脚本在 stderr 输出 `{"pad_repair_progress": {phase,status,message,evidence?}}`，
///   结束时在 stdout 打印一行 JSON 回执。
public enum GamepadRepair {
    public enum Operation: String, Sendable, CaseIterable {
        /// 连接／修复：保留配对，按层恢复缺失的输入服务；已连接时直接返回。
        case repair
        /// 首次／重新配对：暂停实体输入、卸力，删除所选手柄旧配对，重新扫描配对。
        case pair
    }

    /// 上游 `MAC = r'(?:[0-9A-F]{2}:){5}[0-9A-F]{2}'`（网页先 trim + 转大写）。
    public static func normalizeAddress(_ raw: String) -> String? {
        let a = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if a.isEmpty { return "" }
        let parts = a.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { "0123456789ABCDEF".contains($0) } })
        else { return nil }
        return a
    }

    /// 上游 `manage_stdin.framed_input` 对密码的校验：1–256 字符、UTF-8 ≤ 1024 字节、不含 \r \n \0。
    public static func isValidSudoPassword(_ p: String) -> Bool {
        !p.isEmpty && p.count <= 256 && p.utf8.count <= 1024 && !p.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" || $0 == "\r\n" })
    }

    /// `framed_input("", password)`：业务输入为空串。
    public static func stdinFrame(password: String?) -> Data {
        var s = ""
        if let password { s += password + "\n" }
        s += UpstreamScripts.manageMagic + "0\n"
        return Data(s.utf8)
    }

    /// 远端命令行（由 sshd 交给登录 shell 执行）。不含任何凭据。
    public static func remoteCommand(address: String, operation: Operation, withPassword: Bool) -> String {
        let request = "{\"address\": \"\(address)\", \"operation\": \"\(operation.rawValue)\"}"
        let sudo = withPassword ? ["sudo", "-S", "-p", "", "--"] : ["sudo", "-n", "--"]
        let argv = sudo + ["python3", "-u", "-c", UpstreamScripts.manageWrapper,
                           "python3", "-u", "-c", UpstreamScripts.gamepadRepair, request]
        return argv.map(RemoteCommands.shellQuote).joined(separator: " ")
    }

    /// 网页 / service_control 中的阶段名称。
    public static let phaseNames: [String: String] = [
        "checking": "目标核对", "pause_input": "暂停输入", "forget": "删除目标旧配对", "adapter": "蓝牙适配器",
        "scanning": "发现手柄", "pairing": "配对与信任", "bluetooth": "蓝牙连接", "physical": "实体输入",
        "bridge": "Xbox 桥接", "padd": "padd 接入", "phone_pause": "暂停手机连接服务", "phone_restore": "恢复手机连接服务",
        "connect_failed": "蓝牙连接", "physical_unready": "实体输入", "bridge_unready": "Xbox 桥接", "padd_unready": "padd 接入",
        "adapter_failed": "蓝牙适配器", "scan_busy": "发现手柄", "scan_failed": "发现手柄", "not_found": "发现手柄",
        "missing_service": "目标核对", "wrong_device": "目标核对", "choose_device": "目标核对", "busy": "目标核对",
        "relax_unconfirmed": "停止并松开", "bridge_service": "恢复桥接服务", "padd_service": "恢复 padd 服务",
        "connection_changed": "结束核对", "relaxing": "停止并松开", "pair_required": "需要配对", "timeout": "时间上限",
    ]

    public struct Evidence: Equatable, Sendable {
        public var address: String?
        public var bluetoothConnected: Bool?
        public var physical: Bool?
        public var virtual: Bool?
        public var bridgeActive: Bool?
        public var paddActive: Bool?
        public var paddOpen: Bool?
        public init(_ v: JSONValue) {
            address = v["address"]?.string
            bluetoothConnected = v["bluetooth_connected"]?.bool
            physical = v["physical"]?.bool
            virtual = v["virtual"]?.bool
            bridgeActive = v["bridge_active"]?.bool
            paddActive = v["padd_active"]?.bool
            paddOpen = v["padd_open"]?.bool
        }
    }

    public struct Progress: Equatable, Sendable {
        public var phase: String
        public var status: String
        public var message: String
        public var evidence: Evidence?
        public var title: String { GamepadRepair.phaseNames[phase] ?? "操作结果" }
    }

    /// 解析一行 stderr。不是进度 JSON 时返回 nil（上游把它记为「手柄 / 详情」）。
    public static func parseProgress(_ line: String) -> Progress? {
        guard let v = try? JSONValue.parse(Data(line.utf8)), let d = v["pad_repair_progress"], d.object != nil else { return nil }
        return Progress(phase: String((d["phase"]?.string ?? "").prefix(80)),
                        status: d["status"]?.string ?? "waiting",
                        message: String((d["message"]?.string ?? "").prefix(2000)),
                        evidence: d["evidence"].flatMap { $0.object != nil ? Evidence($0) : nil })
    }

    public struct Receipt: Equatable, Sendable {
        public var status: String
        public var phase: String
        public var message: String
        public var warnings: [String]
        public var evidence: Evidence
        public var completed: Bool { status == "completed" }
    }

    /// 解析 stdout：上游 `json.loads(stdout.strip())`。
    public static func parseReceipt(_ stdout: String) -> Receipt? {
        let t = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = try? JSONValue.parse(Data(t.utf8)), v.object != nil else { return nil }
        return Receipt(status: v["status"]?.string ?? "error", phase: v["phase"]?.string ?? "failed",
                       message: v["message"]?.string ?? "手柄修复回执无效",
                       warnings: (v["warnings"]?.array ?? []).compactMap(\.string), evidence: Evidence(v))
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// sudo 需要密码（`password is required` / `a terminal is required`）。
        case passwordRequired
        /// 密码不正确（`incorrect password` / `sorry, try again`）。
        case passwordIncorrect
        case invalidPassword
        case invalidAddress
        case failed(String)
        case badReceipt(String)
        case timedOut

        public var description: String {
            switch self {
            case .passwordRequired: return "需要 Zero 的 sudo 密码，请输入后再操作一次"
            case .passwordIncorrect: return "Zero sudo 密码不正确；请重新输入"
            case .invalidPassword: return "Zero sudo 密码格式无效"
            case .invalidAddress: return "MAC 格式应为 AA:BB:CC:DD:EE:FF；只有一只手柄时可留空。"
            case .failed(let d): return "服务操作失败：" + (d.isEmpty ? "未返回原因" : d)
            case .badReceipt(let d): return "手柄修复回执无效" + (d.isEmpty ? "" : "：" + d)
            case .timedOut: return "服务操作等待超时；请查看实时状态，未自动重试"
            }
        }
    }

    /// 与上游 `_manage` 相同的退出码判断。
    public static func classify(exitCode: Int?, stdout: String, stderr: String, usedPassword: Bool) -> Failure? {
        guard let code = exitCode, code != 0 else { return nil }
        let out = (stderr + "\n" + stdout).lowercased()
        if out.contains("password is required") || out.contains("a terminal is required") { return .passwordRequired }
        if usedPassword && (out.contains("incorrect password") || out.contains("sorry, try again")) { return .passwordIncorrect }
        let s = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = s.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : s
        return .failed(String(detail.suffix(2400)))
    }

    /// 上游 `clean()`：在给人看的文本里隐藏密码、去掉 ANSI 转义。
    public static func redact(_ text: String, password: String?) -> String {
        var t = text
        if let password, !password.isEmpty { t = t.replacingOccurrences(of: password, with: "[已隐藏]") }
        return t.replacingOccurrences(of: "\u{1b}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
}
