import Foundation

/// 上游 `wifi_client.validate_request` + 发到 Zero 的 `wifi_manager.execute` 载荷。
/// Wi-Fi 密码只出现在 stdin JSON 里，从不进入 argv 或日志。
public enum WifiManage {
    public enum Action: String, Sendable {
        case status, scan, connect, forget, job
    }

    public struct Request: Equatable, Sendable {
        public var action: Action
        public var ssid: String?
        public var uuid: String?
        public var password: String?
        public var requestID: String?
        public var jobID: String?

        public init(action: Action, ssid: String? = nil, uuid: String? = nil, password: String? = nil,
                    requestID: String? = nil, jobID: String? = nil) {
            self.action = action
            self.ssid = ssid
            self.uuid = uuid
            self.password = password
            self.requestID = requestID
            self.jobID = jobID
        }
    }

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case message(String)
        public var description: String {
            switch self { case .message(let s): return s }
        }
    }

    /// 16–64 位 `[A-Za-z0-9_-]`，与网页中控刷新后生成的 request_id 相同规则。
    public static func makeRequestID() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return String((0..<24).map { _ in alphabet.randomElement()! })
    }

    public static func isValidSSID(_ ssid: String) -> Bool {
        let n = ssid.utf8.count
        return (1...32).contains(n) && !ssid.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
    }

    public static func isValidWifiPassword(_ password: String) -> Bool {
        password.count <= 256 && !password.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
    }

    public static func isValidRequestID(_ id: String) -> Bool {
        (16...64).contains(id.count) && id.unicodeScalars.allSatisfy { c in
            CharacterSet.alphanumerics.contains(c) || c == "_" || c == "-"
        }
    }

    public static func isValidJobID(_ id: String) -> Bool {
        (16...80).contains(id.count) && id.unicodeScalars.allSatisfy { c in
            CharacterSet.alphanumerics.contains(c) || c == "_" || c == "-"
        }
    }

    public static func isValidUUID(_ uuid: String) -> Bool {
        let p = uuid.split(separator: "-", omittingEmptySubsequences: false)
        let lens = [8, 4, 4, 4, 12]
        guard p.count == 5 else { return false }
        return zip(p, lens).allSatisfy { part, n in part.count == n && part.allSatisfy { $0.isHexDigit } }
    }

    /// 网页客户端校验（含 request_id）。成功后可再取 `zeroPayload` 发到板上脚本。
    public static func validate(_ r: Request) throws -> Request {
        switch r.action {
        case .status, .scan:
            guard r.ssid == nil, r.uuid == nil, r.password == nil, r.requestID == nil, r.jobID == nil else {
                throw ValidationError.message("Wi-Fi 操作或参数无效")
            }
        case .connect:
            guard let ssid = r.ssid, let uuid = r.uuid, let password = r.password, let rid = r.requestID, r.jobID == nil else {
                throw ValidationError.message("Wi-Fi 操作或参数无效")
            }
            guard isValidSSID(ssid) else {
                throw ValidationError.message("Wi-Fi 名称须为 1–32 字节，且不能含换行或空字符")
            }
            guard isValidWifiPassword(password) else {
                throw ValidationError.message("Wi-Fi 密码格式无效")
            }
            guard isValidRequestID(rid) else {
                throw ValidationError.message("Wi-Fi 操作请求标识无效，请刷新页面")
            }
            if !uuid.isEmpty && !isValidUUID(uuid) {
                throw ValidationError.message("已保存 Wi-Fi 的标识无效，请重新扫描")
            }
        case .forget:
            guard let uuid = r.uuid, let rid = r.requestID, r.ssid == nil, r.password == nil, r.jobID == nil else {
                throw ValidationError.message("Wi-Fi 操作或参数无效")
            }
            guard isValidRequestID(rid) else {
                throw ValidationError.message("Wi-Fi 操作请求标识无效，请刷新页面")
            }
            guard !uuid.isEmpty, isValidUUID(uuid) else {
                throw ValidationError.message("已保存 Wi-Fi 的标识无效，请重新扫描")
            }
        case .job:
            guard let jid = r.jobID, r.ssid == nil, r.uuid == nil, r.password == nil, r.requestID == nil else {
                throw ValidationError.message("Wi-Fi 操作或参数无效")
            }
            guard isValidJobID(jid) else {
                throw ValidationError.message("Wi-Fi 连接任务标识无效")
            }
        }
        return r
    }

    /// 发给 `wifi_manager.py` 的 JSON（已去掉 request_id）。
    public static func zeroPayload(_ r: Request) throws -> String {
        let v = try validate(r)
        var obj: [String: JSONValue] = ["action": .string(v.action.rawValue)]
        switch v.action {
        case .status, .scan: break
        case .connect:
            obj["ssid"] = .string(v.ssid!)
            obj["uuid"] = .string(v.uuid!)
            obj["password"] = .string(v.password!)
        case .forget:
            obj["uuid"] = .string(v.uuid!)
        case .job:
            obj["job_id"] = .string(v.jobID!)
        }
        guard let line = ManageStdin.jsonLine(obj) else { throw ValidationError.message("Wi-Fi 请求格式无效") }
        return line + "\n"
    }

    /// 确认 argv 不含 Wi-Fi 密码或 sudo 密码。
    public static func remoteCommand(withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.wifiManager],
            withPassword: withPassword
        )
    }

    public struct Network: Equatable, Sendable {
        public var ssid: String
        public var uuid: String
        public var signal: Int?
        public var security: String
        public var saved: Bool
        public var connected: Bool
        public var canForget: Bool
        public var inRange: Bool
    }

    public struct Status: Equatable, Sendable {
        public var accepted: Bool
        public var interface: String?
        public var activeUUID: String?
        public var connectedSSID: String?
        public var savedNetworkCount: Int?
        public var networks: [Network]
        public var message: String?
        public var error: String?
        public var jobID: String?
        public var raw: JSONValue
    }

    public static func parseReceipt(_ stdout: String) -> Status? {
        guard let v = ManageStdin.lastJSONObject(stdout) else { return nil }
        let nets = (v["networks"]?.array ?? []).compactMap { n -> Network? in
            guard let ssid = n["ssid"]?.string else { return nil }
            return Network(
                ssid: ssid,
                uuid: n["uuid"]?.string ?? "",
                signal: n["signal"]?.int,
                security: n["security"]?.string ?? "",
                saved: n["saved"]?.bool ?? false,
                connected: n["connected"]?.bool ?? false,
                canForget: n["can_forget"]?.bool ?? false,
                inRange: n["in_range"]?.bool ?? false
            )
        }
        return Status(
            accepted: v["accepted"]?.bool ?? false,
            interface: v["interface"]?.string,
            activeUUID: v["active_uuid"]?.string,
            connectedSSID: v["connected_ssid"]?.string,
            savedNetworkCount: v["saved_network_count"]?.int,
            networks: nets,
            message: v["message"]?.string,
            error: v["error"]?.string,
            jobID: v["job_id"]?.string,
            raw: v
        )
    }

    /// 连接 / 忘记 / 开热点前给用户看的风险说明（中控原文 + 一行补充）。
    public static let connectRisk = "若地址变化，请填写新 IP 重连。改错网络可能导致手机暂时连不上鸭子，请先记下当前地址。"
    public static let forgetRisk = "取消保存后，这只鸭子不会再自动连这个 Wi-Fi。"
}
