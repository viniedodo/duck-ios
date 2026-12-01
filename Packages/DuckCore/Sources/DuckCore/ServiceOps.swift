import Foundation

/// 上游 `service_control.validate` 与管理类操作的确认文案、命令行（不含凭据）。
public enum ServiceOps {
    public static let jointIDs = Set(UpstreamRelease.jointIDs)

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case message(String)
        public var description: String { switch self { case .message(let s): return s } }
    }

    public struct Command: Equatable, Sendable {
        public var action: String
        public var target: String? = nil
        public var supported: Bool? = nil
        public var confirmed: Bool? = nil
        public var firmware: String? = nil
        public var model: String? = nil
        public var scale: Double? = nil
        public var mouthPercent: Double? = nil
        public var headRad: Double? = nil
        public var id: Int? = nil
        public var position: Int? = nil
        public var durationMs: Int? = nil
        public var unassembled: Bool? = nil
        public var angleDeg: Double? = nil
        public var direction: Int? = nil
        public var minDeg: Double? = nil
        public var maxDeg: Double? = nil
        public var mountWXYZ: [Double]? = nil
        public var address: String? = nil
        public var operation: String? = nil
        public var sudoPassword: String? = nil

        public init(action: String) { self.action = action }
    }

    private static let fields: [String: Set<String>] = [
        "chorale-prepare": ["action", "supported"],
        "chorale-start": ["action"],
        "chorale-stop": ["action"],
        "relax": ["action"],
        "reboot": ["action"],
        "shutdown": ["action"],
        "resume-connection": ["action"],
        "init": ["action", "supported"],
        "switch-mode": ["action", "target", "supported"],
        "reconnect-service": ["action", "supported"],
        "repair-gamepad": ["action", "supported", "address", "operation"],
        "enable-hotspot": ["action", "supported", "confirmed"],
        "upgrade-service": ["action", "supported", "firmware"],
        "set-action-scale": ["action", "model", "scale", "supported"],
        "set-pad-settings": ["action", "mouth_percent", "head_rad", "supported"],
        "move": ["action", "id", "position", "duration_ms"],
        "center": ["action", "unassembled", "duration_ms"],
        "capture": ["action", "id", "angle_deg", "direction", "min_deg", "max_deg"],
        "verify-imu": ["action", "confirmed", "mount_wxyz"],
        "forget-sudo-password": ["action"],
    ]

    private static let management: Set<String> = [
        "chorale-prepare", "repair-gamepad", "enable-hotspot", "set-pad-settings",
        "set-action-scale", "switch-mode", "reconnect-service", "upgrade-service", "reboot", "shutdown",
    ]

    private static func present(_ c: Command) -> Set<String> {
        var s: Set<String> = ["action"]
        if c.target != nil { s.insert("target") }
        if c.supported != nil { s.insert("supported") }
        if c.confirmed != nil { s.insert("confirmed") }
        if c.firmware != nil { s.insert("firmware") }
        if c.model != nil { s.insert("model") }
        if c.scale != nil { s.insert("scale") }
        if c.mouthPercent != nil { s.insert("mouth_percent") }
        if c.headRad != nil { s.insert("head_rad") }
        if c.id != nil { s.insert("id") }
        if c.position != nil { s.insert("position") }
        if c.durationMs != nil { s.insert("duration_ms") }
        if c.unassembled != nil { s.insert("unassembled") }
        if c.angleDeg != nil { s.insert("angle_deg") }
        if c.direction != nil { s.insert("direction") }
        if c.minDeg != nil { s.insert("min_deg") }
        if c.maxDeg != nil { s.insert("max_deg") }
        if c.mountWXYZ != nil { s.insert("mount_wxyz") }
        if c.address != nil { s.insert("address") }
        if c.operation != nil { s.insert("operation") }
        if c.sudoPassword != nil { s.insert("sudo_password") }
        return s
    }

    /// 与上游 `validate(command)` 相同的字段与范围检查。成功则返回去掉 sudo 密码后的命令（密码另经 stdin 帧传递）。
    public static func validate(_ command: Command) throws -> Command {
        guard let allowed = fields[command.action] else { throw ValidationError.message("指令或参数不受支持") }
        let have = present(command)
        let ok = have == allowed || (management.contains(command.action) && have == allowed.union(["sudo_password"]))
        guard ok else { throw ValidationError.message("指令或参数不受支持") }

        if let id = command.id, !jointIDs.contains(id) {
            throw ValidationError.message("只能控制官方 15 个关节 ID")
        }
        if let d = command.durationMs { try numeric(d, 500, 10000, integer: true) }

        let needsSupported = ["chorale-prepare", "init", "switch-mode", "set-pad-settings", "set-action-scale",
                              "reconnect-service", "upgrade-service", "repair-gamepad", "enable-hotspot"]
        if needsSupported.contains(command.action) && command.supported != true {
            throw ValidationError.message("请先确认服务操作")
        }
        if command.action == "enable-hotspot" && command.confirmed != true {
            throw ValidationError.message("请先确认清除已保存的 Wi-Fi 并重新配网")
        }
        if command.action == "repair-gamepad" {
            if let a = command.address, !a.isEmpty, GamepadRepair.normalizeAddress(a) != a {
                throw ValidationError.message("手柄 MAC 格式无效")
            }
            if command.operation != "repair" && command.operation != "pair" {
                throw ValidationError.message("手柄操作无效")
            }
        }
        if command.action == "switch-mode" && command.target != "commissioning" && command.target != "motion" {
            throw ValidationError.message("模式只能选择标定或运动")
        }
        if command.action == "upgrade-service" {
            guard let fw = command.firmware,
                  fw == "bundled" || (fw.count == 64 && fw.allSatisfy(\.isHexDigit)) else {
                throw ValidationError.message("固件选择无效，请重新校验本地包")
            }
        }
        if command.action == "set-action-scale" {
            guard let model = command.model,
                  model == "official" || (model.count == 32 && model.allSatisfy(\.isHexDigit)) else {
                throw ValidationError.message("模型标识无效，请刷新列表")
            }
            guard let scale = command.scale else { throw ValidationError.message("指令或参数不受支持") }
            try numeric(scale, 0.1, 1.0)
            // 与上游 `round(n/100, 2)` 一致：0.10…1.00 步长 0.01。
            let hundredths = (scale * 100).rounded()
            if abs(scale * 100 - hundredths) > 1e-9 || hundredths < 10 || hundredths > 100 {
                throw ValidationError.message("请选择 0.10 到 1.00 的缩放值，步长 0.01")
            }
        }
        if command.action == "set-pad-settings" {
            guard let mouth = command.mouthPercent else { throw ValidationError.message("指令或参数不受支持") }
            try numeric(mouth, 0, 100)
            guard let head = command.headRad, [0.5, 1.0, 2.5].contains(head) else {
                throw ValidationError.message("头部幅度选项无效")
            }
        }
        if let pw = command.sudoPassword, !ManageStdin.isValidSudoPassword(pw) {
            throw ValidationError.message("Zero sudo 密码格式无效")
        }
        if command.action == "move", let p = command.position { try numeric(p, 0, 4095, integer: true) }
        if command.action == "center" && command.unassembled != true {
            throw ValidationError.message("请先勾选确认全部舵机可安全回到 2048")
        }
        if command.action == "capture" {
            for v in [command.angleDeg, command.minDeg, command.maxDeg] {
                guard let v else { throw ValidationError.message("指令或参数不受支持") }
                try numeric(v, -360, 360)
            }
            guard let dir = command.direction, dir == -1 || dir == 1 else {
                throw ValidationError.message("方向必须为 +1 或 -1")
            }
            let a = command.angleDeg!, lo = command.minDeg!, hi = command.maxDeg!
            if !(lo <= a && a <= hi) || lo >= hi {
                throw ValidationError.message("已知角度必须在实际关节限位之内")
            }
        }
        if command.action == "verify-imu" {
            if command.confirmed != true { throw ValidationError.message("请先核对机身安装方向") }
            guard let q = command.mountWXYZ, q.count == 4 else {
                throw ValidationError.message("安装四元数需要 w、x、y、z 四个值")
            }
            for v in q { try numeric(v, -1, 1) }
            if abs(q.reduce(0) { $0 + $1 * $1 } - 1) > 1e-6 {
                throw ValidationError.message("安装四元数必须为单位长度")
            }
        }
        return command
    }

    private static func numeric(_ value: Int, _ lo: Int, _ hi: Int, integer: Bool) throws {
        _ = integer
        if value < lo || value > hi { throw ValidationError.message("指令或参数不受支持") }
    }

    private static func numeric(_ value: Double, _ lo: Double, _ hi: Double) throws {
        guard value.isFinite, value >= lo, value <= hi else {
            throw ValidationError.message("指令或参数不受支持")
        }
    }

    /// `robot.busCommand` 的 params（标定页的 move / center / capture / verify-imu）。
    public static func busCommandParams(_ c: Command) throws -> JSONValue {
        let v = try validate(c)
        var o: [String: JSONValue] = ["action": .string(v.action)]
        if let id = v.id { o["id"] = .number(Double(id)) }
        if let p = v.position { o["position"] = .number(Double(p)) }
        if let d = v.durationMs { o["duration_ms"] = .number(Double(d)) }
        if let u = v.unassembled { o["unassembled"] = .bool(u) }
        if let a = v.angleDeg { o["angle_deg"] = .number(a) }
        if let d = v.direction { o["direction"] = .number(Double(d)) }
        if let m = v.minDeg { o["min_deg"] = .number(m) }
        if let x = v.maxDeg { o["max_deg"] = .number(x) }
        if let q = v.mountWXYZ { o["mount_wxyz"] = .array(q.map { .number($0) }) }
        if let conf = v.confirmed { o["confirmed"] = .bool(conf) }
        return .object(o)
    }

    public static func rpcMethod(_ action: String) -> String {
        switch action {
        case "chorale-start", "chorale-stop": return "robot.chorale"
        case "relax": return "robot.relax"
        case "shutdown": return "robot.shutdown"
        case "init": return "robot.init"
        default: return "robot.busCommand"
        }
    }

    // MARK: 确认文案（中控原文 + 一行风险）

    public static let hotspotHelp = "连接热点 Microduck-kissqy（密码 12345678），在浏览器打开 http://10.42.0.1:8088，重新配置 Wi-Fi。配网时需设置 Zero 登录密码；联网后查找鸭子的新 IP，在中控填写新 IP 和该密码后重新连接。"

    public static let hotspotConfirmTitle = "清除 Wi-Fi 并开启热点"
    public static let hotspotConfirmBody = """
    请先停止动作并放稳机器人。

    开启热点会清除已保存的 Wi‑Fi 连接信息（保留配网热点），并断开当前网络和中控连接，需要重新联网。

    \(hotspotHelp)

    确认清除 Wi-Fi 连接信息并开启热点？
    """
    public static let hotspotRisk = "开错热点会让手机立刻断线；请先记下当前 IP，并确认周围没有人正靠这个 Wi-Fi 连鸭子。"

    public static let firmwareNote = "每次安装均恢复随包模型及动作配置，并清理非随包旧模型；保留本机标定。安装后不自动回 HOME 或启动策略。"
    public static let firmwareExtraWarning = "刷写失败可能导致鸭子无法开机。请使用与本版中控（V315 / \(UpstreamRelease.serviceBuild)）配套、SHA-256 相符的官方 ZIP；过程中不要断电。本 App 不会自动试刷。"
    public static let firmwareConfirmTitle = "升级所选固件"
    public static let firmwareConfirmBody = """
    \(firmwareNote)

    \(firmwareExtraWarning)

    请先停止动作并放稳、支撑机身。确认升级所选固件？
    """

    public static let scaleConfirmTitle = "应用动作缩放"
    public static let scaleConfirmBody = "应用动作缩放，释放扭矩并重启固件。请支撑机身，完成后重新 HOME。"
    public static let scaleRisk = "此操作会重启 robotd；请先托住鸭子。"

    public static let switchToCommissioningTitle = "切换到标定模式"
    public static let switchToCommissioningBody = "放稳并支撑机身，确认所有关节编号齐全，再切换到标定模式。"
    public static let switchToMotionTitle = "切换到运动模式"
    public static let switchToMotionBody = "标定完整有效后切换到运动模式，等待实际服务状态确认。先手动回 HOME，再启用保持或动作。"
    public static let switchModeRisk = "切换模式会重启 robotd 并短时卸力；请先托住鸭子。"

    public static let reconnectConfirmTitle = "重启固件"
    public static let reconnectConfirmBody = "将重启 robotd。请支撑机身，完成后核对该鸭子仍可连接。"
    public static let reconnectRisk = "重启失败时服务可能暂时不可用；不会自动重试。"

    public static let choralePrepareTitle = "首次启用 / 检查合唱"
    public static let choralePrepareBody = "首次启用会重启 robotd；请先让鸭子坐稳并点击“停止并松开”，确认扭矩 OFF。"
    public static let choralePrepareRisk = "此操作会改配置并重启 robotd；需要板上已安装官方蓝牙合唱通道（btd）。"

    public static let centerAllTitle = "全部顺序回到 2048？"
    public static let centerAllBody = "全部 15 颗舵机将顺序回到编码器 2048。这不是已保存的标定零位，已装配部件可能发生干涉。请确认空间充足并支撑机身。"
    public static let centerAllRisk = "已组装的关节可能互相碰撞；请先用手托住并留出空间。"

    public static let captureRisk = "保存标定会写入该关节的零位、方向与限位；请确认当前角度与正方向无误。"
    public static let verifyImuRisk = "保存错误的 IMU 安装方向会影响平衡与行走。"

    public static let installNote = "固件安装脚本在 Zero 上执行 `service.sh reset-models`，与网页中控相同。"

    // MARK: 远端命令（argv 无密钥）

    public static func switchModeCommand(target: String, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.modeSwitchObserver, target],
            withPassword: withPassword
        )
    }

    public static func choralePrepareCommand(socket: String, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.choraleSetup, socket],
            withPassword: withPassword
        )
    }

    public static func hotspotCommand(withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.hotspotControl, UpstreamScripts.hotspotScriptGzipBase64],
            withPassword: withPassword
        )
    }

    public static func diagnosticCommand(withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-u", "-c", UpstreamScripts.startupDiagnostic],
            withPassword: withPassword
        )
    }

    public static func manageHelperCommand(args: [String], withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["/bin/bash", "/opt/robot/feetech-ft5-r5/service.sh"] + args,
            withPassword: withPassword
        )
    }

    public static let actionLabels: [String: String] = [
        "chorale-prepare": "启用合唱", "chorale-start": "开始合唱", "chorale-stop": "停止合唱",
        "switch-mode": "服务模式切换", "upgrade-service": "固件安装", "reconnect-service": "重启固件",
        "set-action-scale": "动作缩放", "set-pad-settings": "手柄幅度设置", "init": "回 HOME",
        "repair-gamepad": "手柄连接修复", "enable-hotspot": "开启热点", "relax": "停止并松开",
        "reboot": "重启 Zero", "shutdown": "关闭 Zero", "move": "关节移动", "center": "整组居中",
        "capture": "关节标定", "verify-imu": "IMU 方向保存",
    ]
}
