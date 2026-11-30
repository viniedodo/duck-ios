import Foundation

// 字段名全部来自上游源码：
// - robotd 回执结构：Microduck-Native-Build-Source-V313/duck-ipc-proto/src/lib.rs
//   （HealthResult、RobotState、SkillsResult、PoliciesResult、PadBindingsResult、TofFrame…）
// - 舵机诊断字段：V315 中控 service_data.py 的 adapt_service()
// - 关节编号/名称/中文标签：V315 中控 telemetry.py 的 IDS/NAMES/LABELS

public enum Joints {
    public static let ids = [20, 21, 22, 23, 24, 30, 31, 32, 33, 34, 10, 11, 12, 13, 14]
    public static let names = ["left_hip_yaw", "left_hip_roll", "left_hip_pitch", "left_knee", "left_ankle",
                               "neck_pitch", "head_pitch", "head_yaw", "head_roll", "mouth",
                               "right_hip_yaw", "right_hip_roll", "right_hip_pitch", "right_knee", "right_ankle"]
    public static let labels = ["左髋旋转", "左髋侧摆", "左髋俯仰", "左膝", "左踝", "颈部俯仰", "头部俯仰",
                                "头部转向", "头部侧倾", "嘴巴", "右髋旋转", "右髋侧摆", "右髋俯仰", "右膝", "右踝"]
    public static func label(for name: String) -> String {
        if let i = names.firstIndex(of: name) { return labels[i] }
        return name
    }
}

public struct HealthReport: Equatable, Sendable {
    public var healthy: Bool?
    public var degraded: Bool
    public var reason: String?
    public var batteryVolts: Double?
    public var batteryPercent: Double?
    public var hottestMotor: String?
    public var motorMaxC: Double?
    public var motorMeanC: Double?
    public var cpuTempC: Double?
    public var cpuThrottled: Bool?
    public var loopTargetHz: Double?
    public var loopAchievedHz: Double?
    public var loopMissed: Int?
    public var busConsecutiveErrors: Int?
    public var busStartupFailures: Int?
    public var imuReady: Bool?
    public var imuFrozen: Bool?

    public init(_ v: JSONValue) {
        healthy = v["healthy"]?.bool
        degraded = v["degraded"]?.bool ?? false
        reason = v["reason"]?.string
        batteryVolts = v["battery"]?["volts"]?.double
        batteryPercent = v["battery"]?["percent"]?.double
        hottestMotor = v["motors"]?["hottest"]?.string
        motorMaxC = v["motors"]?["max_c"]?.double
        motorMeanC = v["motors"]?["mean_c"]?.double
        cpuTempC = v["cpu_temp_c"]?.double
        if let t = v["cpu_throttle"] {
            let level = t["level"]?.int ?? 0
            let khz = t["khz"]?.int ?? 0
            let maxKhz = t["max_khz"]?.int ?? 0
            cpuThrottled = level > 0 || (maxKhz > 0 && khz < maxKhz)
        }
        loopTargetHz = v["control_loop"]?["target_hz"]?.double
        loopAchievedHz = v["control_loop"]?["achieved_hz"]?.double
        loopMissed = v["control_loop"]?["missed"]?.int
        busConsecutiveErrors = v["bus"]?["consecutive_errors"]?.int
        busStartupFailures = v["bus"]?["startup_failures"]?.int
        imuReady = v["imu"]?["ready"]?.bool
        if let n = v["imu"]?["consecutive_stale_blocks"]?.int { imuFrozen = n >= 25 }  // ImuHealth::FROZEN_RUN
    }
}

public struct RobotStateSnapshot: Equatable, Sendable {
    public var t: Double?
    public var policy: String?
    public var fallen: Bool?
    public var limp: Bool?
    public var gravity: [Double]?
    public var gain: Int?
    public var loopHz: Double?
    public var loopMissed: Int?
    public var requested: [Double]?
    public var applied: [Double]?
    public var limitedBy: [String]
    public var head: [Double]?
    public var joints: [Double?]
    public var targets: [Double?]
    public var velocities: [Double?]
    public var currentsMA: [Double?]
    public var odomPosition: [Double]?
    public var odomYaw: Double?
    public var imuGyro: [Double]?
    public var imuQuat: [Double]?

    public init(_ v: JSONValue) {
        t = v["t"]?.double
        policy = v["policy"]?.string
        fallen = v["safety"]?["fallen"]?.bool
        limp = v["safety"]?["limp"]?.bool
        gravity = v["safety"]?["gravity"]?.vector(3)
        gain = v["safety"]?["gain"]?.int
        loopHz = v["loop"]?["hz"]?.double
        loopMissed = v["loop"]?["missed"]?.int
        requested = v["move"]?["requested"]?.vector(3)
        applied = v["move"]?["applied"]?.vector(3)
        limitedBy = v["move"]?["limited_by"]?.array?.compactMap { $0.string } ?? []
        head = v["head"]?.vector(4)
        joints = v["joints"]?.doubles ?? []
        targets = v["targets"]?.doubles ?? []
        velocities = v["velocities"]?.doubles ?? []
        currentsMA = v["currents_ma"]?.doubles ?? []
        odomPosition = v["odom"]?["position"]?.vector(3)
        odomYaw = v["odom"]?["yaw"]?.double
        imuGyro = v["imu"]?["gyro"]?.vector(3)
        imuQuat = v["imu"]?["quat"]?.vector(4)
    }

    /// 由重力向量求横滚/俯仰（度），公式同 service_data.py。全零视为无数据。
    public var rollPitchDeg: (roll: Double, pitch: Double)? {
        guard let g = gravity, g.contains(where: { $0 != 0 }) else { return nil }
        let roll = atan2(-g[1], -g[2]) * 180 / .pi
        let pitch = atan2(g[0], hypot(g[1], g[2])) * 180 / .pi
        return (roll, pitch)
    }
}

public struct SkillInfo: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var path: String?
    public var duration: Double?
    public var overridden: Bool
}

public struct SkillsReport: Equatable, Sendable {
    public var skills: [SkillInfo]
    public var builtIn: [String]
    public init(_ v: JSONValue) {
        skills = (v["skills"]?.array ?? []).compactMap { s in
            guard let name = s["name"]?.string, !name.isEmpty else { return nil }
            return SkillInfo(name: name, path: s["path"]?.string, duration: s["duration"]?.double,
                             overridden: s["overridden"]?.bool ?? false)
        }
        builtIn = (v["built_in"]?.array ?? []).compactMap { $0.string }
    }
    /// 可直接用 robot.do 触发的名字（自定义 + 内置，去重，保序）。
    public var allNames: [String] {
        var seen = Set<String>()
        return (skills.map(\.name) + builtIn).filter { seen.insert($0).inserted }
    }
}

public struct PolicySlotInfo: Equatable, Sendable, Identifiable {
    public var id: String { slot }
    public var slot: String
    public var path: String?
    public var origin: String?
    public var overridden: Bool
    public var error: String?
}

public struct PoliciesReport: Equatable, Sendable {
    public var mode: String?
    public var enabled: Bool?
    public var homed: Bool?
    public var sitting: Bool?
    public var changeError: String?
    public var slots: [PolicySlotInfo]
    public var skills: [String]
    public init(_ v: JSONValue) {
        mode = v["mode"]?.string
        enabled = v["enabled"]?.bool
        homed = v["homed"]?.bool
        sitting = v["sitting"]?.bool
        changeError = v["change_error"]?.string
        slots = (v["slots"]?.array ?? []).compactMap { s in
            guard let slot = s["slot"]?.string else { return nil }
            return PolicySlotInfo(slot: slot, path: s["path"]?.string, origin: s["origin"]?.string,
                                  overridden: s["overridden"]?.bool ?? false, error: s["error"]?.string)
        }
        skills = (v["skills"]?.array ?? []).compactMap { $0.string }
    }
}

public struct PadBindingInfo: Equatable, Sendable, Identifiable {
    public var id: String { button }
    public var button: String
    public var skill: String
    public var overridden: Bool
    public var error: String?
}

public enum PadBindings {
    public static func parse(_ v: JSONValue) -> [PadBindingInfo] {
        (v["bindings"]?.array ?? []).compactMap { b in
            guard let button = b["button"]?.string, let skill = b["skill"]?.string else { return nil }
            return PadBindingInfo(button: button, skill: skill, overridden: b["overridden"]?.bool ?? false,
                                  error: b["error"]?.string)
        }
    }
}

public struct TofFrameData: Equatable, Sendable {
    public var seq: Int
    public var rows: Int
    public var cols: Int
    /// 逐区距离（mm）。非正数或状态无效时为 nil —— 缺失绝不当 0。
    public var distanceMM: [Int?]
    public var status: [Int]

    public init?(_ v: JSONValue) {
        guard let rows = v["rows"]?.int, let cols = v["cols"]?.int, rows > 0, cols > 0,
              let d = v["distance_mm"]?.array, d.count == rows * cols else { return nil }
        self.seq = v["seq"]?.int ?? 0
        self.rows = rows
        self.cols = cols
        let st = (v["status"]?.array ?? []).map { $0.int ?? 255 }
        self.status = st
        self.distanceMM = d.enumerated().map { i, x in
            guard let mm = x.int, mm > 0 else { return nil }
            // 与上游 ai_tof.py 相同（"Match tof::Frame::zone"）：只有状态码 5/9 且距离为正才算有效测距。
            if i < st.count, st[i] != 5, st[i] != 9 { return nil }
            return mm
        }
    }

    public var validCount: Int { distanceMM.compactMap { $0 }.count }
    public var nearestMM: Int? { distanceMM.compactMap { $0 }.min() }
    public var farthestMM: Int? { distanceMM.compactMap { $0 }.max() }
}

public struct TofSubscription: Equatable, Sendable {
    public var accepted: Bool
    public var sensor: String?
    public var unavailable: String?
    public var rows: Int?
    public var cols: Int?
    public var hz: Int?
    public init(_ v: JSONValue) {
        accepted = v["accepted"]?.bool ?? false
        sensor = v["sensor"]?.string
        unavailable = v["unavailable"]?.string
        rows = v["rows"]?.int
        cols = v["cols"]?.int
        hz = v["hz"]?.int
    }
}

/// robot.busStatus 的一个舵机行。运动模式读 `native.joints[]`，标定/编号（commissioning）
/// 模式读 `last_sample.servos[]`，与 service_data.adapt_service 的取数路径一致。
public struct ServoRow: Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var label: String
    public var present: Bool
    public var positionRaw: Int?
    public var encoderDeg: Double?
    public var angleDeg: Double?
    public var targetDeg: Double?
    public var velocityRPM: Double?
    public var voltageV: Double?
    public var temperatureC: Double?
    public var currentMA: Double?
    public var currentRaw: Double?
    public var loadRaw: Double?
    public var calibrated: Bool?
    public var fresh: Bool?
    public var moving: Bool?
}

public struct BusStatusReport: Equatable, Sendable {
    public var mode: String?
    public var phase: String?
    public var homed: Bool?
    public var policyEnabled: Bool?
    public var torqueState: String?
    public var torqueConfirmed: Bool?
    public var sampleAgeMS: Double?
    public var freshSample: Bool?
    public var servos: [ServoRow]
    public var raw: JSONValue

    public var isCommissioning: Bool { mode == "commissioning" }

    public init(_ v: JSONValue, targets: [Double?] = []) {
        raw = v
        mode = v["mode"]?.string
        phase = v["phase"]?.string
        homed = v["homed"]?.bool
        policyEnabled = v["policy_enabled"]?.bool
        torqueState = v["torque_state"]?.string
        let commissioning = v["mode"]?.string == "commissioning"
        let diagnostic = v["native"] ?? v
        torqueConfirmed = diagnostic["torque_state_confirmed"]?.bool
        sampleAgeMS = diagnostic["sample_age_ms"]?.double
        freshSample = v["fresh_sample"]?.bool
        let source = commissioning ? (v["last_sample"]?["servos"]?.array ?? []) : (diagnostic["joints"]?.array ?? [])
        var byID: [Int: JSONValue] = [:]
        for r in source { if let id = r["id"]?.int { byID[id] = r } }
        servos = Joints.ids.enumerated().map { index, id in
            let name = Joints.names[index]
            let r = byID[id]
            let pos = r?["position_raw"]?.int
            let validPos = pos.map { (-32767...32767).contains($0) } ?? false
            var angle: Double? = nil
            if let rad = r?["position_rad"]?.double { angle = rad * 180 / .pi }
            var target: Double? = nil
            if !commissioning, index < targets.count, let t = targets[index] { target = t * 180 / .pi }
            return ServoRow(
                id: id, name: name, label: Joints.labels[index], present: r != nil,
                positionRaw: validPos ? pos : nil,
                encoderDeg: validPos ? Double(pos! - 2048) * 360 / 4096 : nil,
                angleDeg: commissioning ? nil : angle,
                targetDeg: target,
                velocityRPM: r?["velocity_rad_s"]?.double.map { $0 * 30 / .pi },
                voltageV: r?["voltage_v"]?.double ?? r?["volts"]?.double,
                temperatureC: r?["temperature_c"]?.double,
                currentMA: commissioning ? nil : r?["current_ma"]?.double,
                currentRaw: r?["current_raw"]?.double,
                loadRaw: r?["load_raw"]?.double,
                calibrated: r?["calibrated"]?.bool,
                fresh: r?["feedback_fresh"]?.bool,
                moving: r?["moving"]?.bool)
        }
    }

    /// CSV 列与上游 /api/servos.csv 对齐（缺少的列留空）。
    public func csv(timestamp: Date = Date()) -> String {
        let header = ["mode", "timestamp", "id", "joint", "status", "angle_deg", "target_deg", "error_deg", "current_ma",
                      "temperature_c", "voltage_v", "velocity_rpm", "position_raw", "load_raw", "current_raw"]
        let iso = ISO8601DateFormatter().string(from: timestamp)
        func f(_ d: Double?) -> String { d.map { String(format: "%.3f", $0) } ?? "" }
        var lines = [header.joined(separator: ",")]
        for s in servos {
            let status = !s.present ? "unavailable" : (s.fresh == false ? "stale" : "live")
            let err: Double? = (s.angleDeg != nil && s.targetDeg != nil) ? s.angleDeg! - s.targetDeg! : nil
            lines.append([mode ?? "", iso, String(s.id), s.name, status, f(s.angleDeg), f(s.targetDeg), f(err),
                          f(s.currentMA), f(s.temperatureC), f(s.voltageV), f(s.velocityRPM),
                          s.positionRaw.map(String.init) ?? "", f(s.loadRaw), f(s.currentRaw)].joined(separator: ","))
        }
        return "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
    }
}

public struct GamepadDevice: Equatable, Sendable {
    public var name: String
    public var event: String
    /// 上游 PC 中控自己创建的虚拟手柄（"Microduck R17 Web Xbox"），不算实体手柄。
    public var isConsoleWebpad: Bool
}

public struct SystemInfo: Equatable, Sendable {
    public var hostname: String?
    public var uptimeS: Double?
    public var memoryTotal: Double?
    public var memoryAvailable: Double?
    public var cpuPercent: Double?
    public var loadAverage: [Double]?
    public var cpuTempC: Double?
    public var identities: [String: String]
    public var cameraCapture: String?
    public var gamepads: [GamepadDevice]

    public init(_ v: JSONValue) {
        hostname = v["hostname"]?.string
        uptimeS = v["uptime_s"]?.double
        memoryTotal = v["memory_total"]?.double
        memoryAvailable = v["memory_available"]?.double
        cpuPercent = v["cpu_percent"]?.double
        loadAverage = v["load_average"]?.vector(3)
        cpuTempC = v["cpu_temp_c"]?.double
        var ids: [String: String] = [:]
        for (k, val) in v["identities"]?.object ?? [:] {
            let version = val["version"]?.string ?? val["daemon_version"]?.string ?? val["build"]?.string
            let rev = val["revision"]?.string ?? val["git"]?.string
            ids[k] = [version, rev].compactMap { $0 }.joined(separator: " · ")
            if ids[k]?.isEmpty == true { ids[k] = "运行中" }
        }
        identities = ids
        cameraCapture = v["camera_capture"]?["status"]?.string
        gamepads = (v["gamepads"]?.array ?? []).compactMap { g in
            guard let name = g["name"]?.string else { return nil }
            return GamepadDevice(name: name, event: g["event"]?.string ?? "", isConsoleWebpad: g["web"]?.bool ?? false)
        }
    }

    /// 是否有实体手柄接入。上游规则："实体手柄连接时网页输入自动禁用"。
    public var physicalPadConnected: Bool { gamepads.contains { !$0.isConsoleWebpad } }
}
