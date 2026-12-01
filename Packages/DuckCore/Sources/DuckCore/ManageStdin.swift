import Foundation

/// 上游 `manage_stdin.framed_input` 与 `ServiceTransport._manage` 的提权命令行。
/// 密码只出现在 stdin 帧里，从不进入 argv 或日志。
public enum ManageStdin {
    public static let maxInputBytes = 512 * 1024
    public static let maxPasswordChars = 256
    public static let maxAuthBytes = 1024

    public static func isValidSudoPassword(_ p: String) -> Bool {
        !p.isEmpty && p.count <= maxPasswordChars && p.utf8.count <= maxAuthBytes
            && !p.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
    }

    public enum FrameError: Error, Equatable, CustomStringConvertible {
        case invalidPassword
        case inputTooLarge
        public var description: String {
            switch self {
            case .invalidPassword: return "Zero sudo 密码格式无效"
            case .inputTooLarge: return "管理输入超出允许大小"
            }
        }
    }

    /// `framed_input(data, password)`。`password == nil` 时不加密码行（对应 `sudo -n`）。
    public static func framedInput(payload: String, password: String?) throws -> Data {
        if let password, !isValidSudoPassword(password) { throw FrameError.invalidPassword }
        let size = payload.utf8.count
        if size > maxInputBytes { throw FrameError.inputTooLarge }
        var s = ""
        if let password { s += password + "\n" }
        s += UpstreamScripts.manageMagic + "\(size)\n" + payload
        return Data(s.utf8)
    }

    /// 空业务载荷的认证帧（手柄修复等只把参数放在 argv 里的命令）。
    public static func emptyFrame(password: String?) throws -> Data {
        try framedInput(payload: "", password: password)
    }

    /// 远端命令行：`sudo -S/-n -- python3 -u -c WRAPPER <inner...>`。`inner` 不得含凭据。
    public static func privilegedCommand(inner: [String], withPassword: Bool,
                                         wrapper: String = UpstreamScripts.manageWrapper) -> String {
        let sudo = withPassword ? ["sudo", "-S", "-p", "", "--"] : ["sudo", "-n", "--"]
        let argv = sudo + ["python3", "-u", "-c", wrapper] + inner
        return argv.map(RemoteCommands.shellQuote).joined(separator: " ")
    }

    /// 默认包装器超时：上游 `_manage` 无进度 120 s、有进度 240 s，再加 15 s 通道余量。
    public static let defaultTimeout: Double = 135
    public static let progressTimeout: Double = 255

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case passwordRequired
        case passwordIncorrect
        case invalidPassword
        case failed(String)
        case badReceipt(String)
        case timedOut
        case rejected

        public var description: String {
            switch self {
            case .passwordRequired: return "需要 Zero 的 sudo 密码，请输入后再操作一次"
            case .passwordIncorrect: return "Zero sudo 密码不正确；请重新输入"
            case .invalidPassword: return "Zero sudo 密码格式无效"
            case .failed(let d): return "服务操作失败：" + (d.isEmpty ? "未返回原因" : d)
            case .badReceipt(let d): return "回执无效" + (d.isEmpty ? "" : "：" + d)
            case .timedOut: return "服务操作等待超时；请查看实时状态，未自动重试"
            case .rejected: return "Zero 拒绝执行管理命令"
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
    public static func redact(_ text: String, secrets: [String] = []) -> String {
        var t = text
        for secret in secrets where !secret.isEmpty {
            t = t.replacingOccurrences(of: secret, with: "[已隐藏]")
        }
        return t.replacingOccurrences(of: "\u{1b}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }

    public static func redact(_ text: String, password: String?) -> String {
        redact(text, secrets: password.map { [$0] } ?? [])
    }

    /// 紧凑、键排序的 JSON 文本（用于 stdin 业务载荷）。失败时返回 nil。
    public static func jsonLine(_ object: [String: JSONValue]) -> String? {
        (try? JSONValue.object(object).serialized()).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// 取 stdout 中最后一行能解析的 JSON 对象（上游 `json.loads(stdout.strip())` 的宽松版，忽略前置日志行）。
    public static func lastJSONObject(_ stdout: String) -> JSONValue? {
        let t = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = try? JSONValue.parse(Data(t.utf8)), v.object != nil { return v }
        for line in t.split(whereSeparator: { $0.isNewline }).reversed() {
            let s = line.trimmingCharacters(in: .whitespaces)
            if let v = try? JSONValue.parse(Data(s.utf8)), v.object != nil { return v }
        }
        return nil
    }
}

