import Foundation
import Crypto

/// 舵机编号 / 板卡测试 / 维护组件准备。协议逐条对应 V315
/// `workspace_control` + `maintenance_control` + `maintenance_components`。
/// 板上 worker 已在 `/opt/robot/feetech-ft5-r5/`（或组件目录）；App 不改写 EEPROM 逻辑，
/// 只把与中控相同的 JSON 请求经 sudo 包装器交给已安装的 worker。
public enum Maintenance {
    public static let defaultWorker = "/opt/robot/feetech-ft5-r5/maintenance_worker.py"
    public static let componentRoot = "/opt/robot/feetech-ft5-r5/maintenance-components/"
    public static let actions: Set<String> = [
        "begin", "status", "scan", "scan-stop", "write", "center-calibrate", "verify-chain",
        "imu-start", "imu-stop", "mic-start", "mic-stop", "duck-play", "duck-stop", "end",
    ]
    public static let numberingIDs = Set(UpstreamRelease.jointIDs)

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case message(String)
        public var description: String { switch self { case .message(let s): return s } }
    }

    public struct Request: Equatable, Sendable {
        public var action: String
        public var mode: String? = nil
        public var sudoPassword: String? = nil
        public var oldID: Int? = nil
        public var newID: Int? = nil
        public var servoID: Int? = nil
        public var swap: Bool? = nil
        public var singleServoConfirmed: Bool? = nil
        public var uniqueID1Confirmed: Bool? = nil
        public var selectedServoConfirmed: Bool? = nil
        public var centerConfirmed: Bool? = nil
        public var token: String? = nil
        public init(action: String) { self.action = action }
    }

    /// 上游 `MaintenanceController.handle` 的字段与确认检查。
    public static func validate(_ payload: Request) throws -> Request {
        guard actions.contains(payload.action) else { throw ValidationError.message("不支持的维护操作") }
        var allowed: Set<String> = ["action", "sudo_password"]
        if payload.action == "begin" { allowed.insert("mode") }
        if payload.action == "write" {
            allowed.formUnion(["old_id", "new_id", "single_servo_confirmed", "unique_id1_confirmed",
                               "selected_servo_confirmed", "swap"])
        }
        if payload.action == "center-calibrate" {
            allowed.formUnion(["servo_id", "single_servo_confirmed", "selected_servo_confirmed", "center_confirmed"])
        }
        var have: Set<String> = ["action"]
        if payload.mode != nil { have.insert("mode") }
        if payload.sudoPassword != nil { have.insert("sudo_password") }
        if payload.oldID != nil { have.insert("old_id") }
        if payload.newID != nil { have.insert("new_id") }
        if payload.servoID != nil { have.insert("servo_id") }
        if payload.swap != nil { have.insert("swap") }
        if payload.singleServoConfirmed != nil { have.insert("single_servo_confirmed") }
        if payload.uniqueID1Confirmed != nil { have.insert("unique_id1_confirmed") }
        if payload.selectedServoConfirmed != nil { have.insert("selected_servo_confirmed") }
        if payload.centerConfirmed != nil { have.insert("center_confirmed") }
        // token is added by the controller, not by the client payload
        if !have.isSubset(of: allowed) { throw ValidationError.message("维护请求包含不支持的参数") }

        if let pw = payload.sudoPassword, !ManageStdin.isValidSudoPassword(pw) {
            throw ValidationError.message("ZERO sudo 密码格式无效")
        }
        if payload.action == "begin" && payload.mode != "numbering" && payload.mode != "hardware-test" {
            throw ValidationError.message("维护模式无效")
        }
        if payload.action == "write" {
            guard let old = payload.oldID, (0..<254).contains(old), old != 200,
                  let new = payload.newID, numberingIDs.contains(new) else {
                throw ValidationError.message("请输入有效原 ID，并选择本机 15 个目标关节 ID")
            }
            var confirmations: [String] = []
            if payload.singleServoConfirmed == true { confirmations.append("single_servo_confirmed") }
            if payload.uniqueID1Confirmed == true { confirmations.append("unique_id1_confirmed") }
            if payload.selectedServoConfirmed == true { confirmations.append("selected_servo_confirmed") }
            // 上游：出现在 payload 里的确认键必须恰好一个，且值为 true。
            var present: [String] = []
            if payload.singleServoConfirmed != nil { present.append("single") }
            if payload.uniqueID1Confirmed != nil { present.append("unique") }
            if payload.selectedServoConfirmed != nil { present.append("selected") }
            if present.count != 1 || confirmations.count != 1 {
                throw ValidationError.message("编号连接确认方式必须且只能选择一种，并确认所选舵机")
            }
            if payload.uniqueID1Confirmed != nil {
                if old != 1 || payload.uniqueID1Confirmed != true {
                    throw ValidationError.message("请确认总线上只有一颗物理 ID 1 待编号舵机")
                }
            }
            if payload.swap != nil {
                if payload.swap != true || confirmations != ["selected_servo_confirmed"] || old == new {
                    throw ValidationError.message("互换编号需要明确选择另一颗已编号舵机")
                }
            }
        }
        if payload.action == "center-calibrate" {
            guard let ident = payload.servoID, (0..<254).contains(ident), ident != 200 else {
                throw ValidationError.message("请输入有效舵机 ID，IMU 200 不能进行中位校准")
            }
            var present: [String] = []
            if payload.singleServoConfirmed != nil { present.append("single") }
            if payload.selectedServoConfirmed != nil { present.append("selected") }
            if present.count != 1 || (payload.singleServoConfirmed != true && payload.selectedServoConfirmed != true) {
                throw ValidationError.message("请单独确认所选舵机；新旧中位确认方式不能混用")
            }
            if payload.centerConfirmed != true {
                throw ValidationError.message("请先确认将当前位置设为 2048 中位")
            }
        }
        return payload
    }

    /// 发给 worker 的 JSON 行（不含 sudo 密码；含会话 token）。
    public static func workerPayload(_ payload: Request, token: String?) throws -> String {
        let v = try validate(payload)
        var o: [String: JSONValue] = ["action": .string(v.action)]
        if let m = v.mode { o["mode"] = .string(m) }
        if let x = v.oldID { o["old_id"] = .number(Double(x)) }
        if let x = v.newID { o["new_id"] = .number(Double(x)) }
        if let x = v.servoID { o["servo_id"] = .number(Double(x)) }
        if let x = v.swap { o["swap"] = .bool(x) }
        if let x = v.singleServoConfirmed { o["single_servo_confirmed"] = .bool(x) }
        if let x = v.uniqueID1Confirmed { o["unique_id1_confirmed"] = .bool(x) }
        if let x = v.selectedServoConfirmed { o["selected_servo_confirmed"] = .bool(x) }
        if let x = v.centerConfirmed { o["center_confirmed"] = .bool(x) }
        if let t = token, !t.isEmpty { o["token"] = .string(t) }
        guard let line = ManageStdin.jsonLine(o) else { throw ValidationError.message("维护请求格式无效") }
        return line + "\n"
    }

    public static func isValidWorkerPath(_ path: String, componentID: String) -> Bool {
        guard componentID.count == 64, componentID.allSatisfy(\.isHexDigit) else { return false }
        return path == defaultWorker || path == componentRoot + componentID + "/maintenance_worker.py"
    }

    public static func isValidComponentID(_ id: String) -> Bool {
        id.count == 64 && id.allSatisfy(\.isHexDigit)
    }

    /// 与上游 `WORKER_PROBE` 相同：只判断文件是否存在、是否含 `def client_stream(`，不 import worker。
    public static func probeSource(workerPath: String = defaultWorker) -> String {
        "import json\nfrom pathlib import Path\n" +
        "try:\n    installed=Path(" + pythonRepr(workerPath) + ").is_file()\n" +
        "except OSError:\n    installed=None\n" +
        "stream=False\nif installed:\n    try:stream=b'def client_stream(' in Path(" + pythonRepr(workerPath) + ").read_bytes()\n    except OSError:pass\n" +
        "print(json.dumps({'maintenance_installed':installed,'maintenance_stream':stream}))\n"
    }

    public static func probeCommand(workerPath: String = defaultWorker) -> String {
        // 上游预检不提权（privileged=False）。
        ["python3", "-c", probeSource(workerPath: workerPath)].map(RemoteCommands.shellQuote).joined(separator: " ")
    }

    public static func workerCommand(path: String, numbering: Bool, withPassword: Bool) -> String {
        let inner: [String]
        if numbering {
            inner = ["python3", "-u", "-c", UpstreamScripts.positionCall, path]
        } else {
            inner = ["python3", "-u", path]
        }
        return ManageStdin.privilegedCommand(inner: inner, withPassword: withPassword)
    }

    public static func streamCommand(path: String, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", path, "--client-stream"],
            withPassword: withPassword,
            wrapper: UpstreamScripts.streamWrapper
        )
    }

    public static func benchCommand(withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.benchRemote],
            withPassword: withPassword
        )
    }

    /// 构建 inspect / stop / prepare 请求。prepare 把随包四个文件的 base64 放进 stdin，不进 argv。
    public static func benchPayload(action: String, stopConfirmed: Bool = false, token: String? = nil) throws -> String {
        var o: [String: JSONValue] = ["action": .string(action)]
        if action == "inspect" || action == "prepare" {
            var hashes: [String: JSONValue] = [:]
            var files: [String: JSONValue] = [:]
            for f in MaintenanceBundle.files {
                hashes[f.name] = .object(["size": .number(Double(f.size)), "sha256": .string(f.sha256)])
                files[f.name] = .string(f.base64.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            o["component_id"] = .string(MaintenanceBundle.componentID)
            o["hashes"] = .object(hashes)
            if action == "prepare" { o["files"] = .object(files) }
        }
        if let token { o["token"] = .string(token) }
        if action == "stop" { o["stop_confirmed"] = .bool(stopConfirmed) }
        guard let line = ManageStdin.jsonLine(o) else { throw ValidationError.message("维护管理请求格式无效") }
        let encoded = line + "\n"
        if encoded.utf8.count > 256 * 1024 { throw ValidationError.message("维护管理请求超过长度限制") }
        return encoded
    }

    public static func pythonRepr(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    // MARK: 进入维护（workspace preflight / enter）

    public static let missingMessage = "维护测试组件尚未准备，请点击舵机编号或 IMU/HAT/HUB 测试，检查并准备所需组件"

    public static let stopConfirmTitle = "停止总线并进入"
    public static let stopConfirmBody = "机器人总线仍在运行，确认后停止并进入。进入编号或板卡测试会停止 robotd 并卸力，请先托住鸭子。"
    public static let stopRisk = "robotd 将停止，关节会失去力；请用手托住机身。完成后需再切换回运动模式。"

    public static let prepareNote = "首次进入将准备本版维护测试组件，不替换机器人控制固件"
    public static let enterRisk = "进入维护会停止运动服务；编号和中位校准会写舵机 EEPROM，写错 ID 需要重新编号。"

    public static let centerCalibrateTitle = "中位校准"
    public static let centerCalibrateBody = "把所选舵机当前位置设为 2048。对应关节需重新标定。请确认只选中了要校准的那一颗舵机。"
    public static let writeRisk = "保存编号会改舵机 ID；选错或总线冲突时请先核对扫描列表。写入不会自动重发。"

    public static func isValidPreflightID(_ id: String) -> Bool {
        id.count == 32 && id.allSatisfy(\.isHexDigit)
    }

    public static func makePreflightID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes = Array(SHA256.hash(data: Data((0..<16).map { _ in UInt8.random(in: 0...255) })).prefix(16))
        // 上游 `secrets.token_hex(16)`：16 字节随机 → 32 位 hex。不必用 SHA；这里用系统随机再保险。
        var rnd = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { rnd[i] = UInt8.random(in: 0...255) }
        _ = bytes
        return rnd.map { String(format: "%02x", $0) }.joined()
    }
}
