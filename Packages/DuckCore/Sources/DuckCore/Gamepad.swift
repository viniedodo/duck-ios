import Foundation

/// 触屏手柄 → robotd 意图的映射。语义逐项对照 V315 中控 remote_input.py `Input.command`：
/// - 行走模式：左摇杆平移，右摇杆横向转向 → `robot.move {vx, vy, vyaw}`
/// - 头部模式：`robot.move` 归零 + `robot.head {neck_pitch, head_pitch, head_yaw, head_roll}`
/// - 身体模式：`robot.move` 归零 + `robot.pose {z, pitch, roll, active:true}`
/// - 扳机：`robot.mouth {open}`
/// 摇杆坐标约定：x 向右为正，y 向上为正（上游浏览器坐标 y 向下，已在那边取反）。
public enum PadMode: String, CaseIterable, Sendable {
    case drive, head, body

    public var label: String {
        switch self {
        case .drive: return "行走"
        case .head: return "头部"
        case .body: return "身体姿态"
        }
    }
}

public struct StickState: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }
    public static let zero = StickState()
}

public struct PadSettings: Equatable, Sendable {
    /// 满偏行走速度（m/s）。上游 LINEAR_SPEED = 0.3；本 App 默认 0.15，上限 0.3。
    public var linearSpeed: Double
    /// 满偏转向角速度（rad/s）。上游固定 1.5。
    public var yawRate: Double
    /// 头部幅度。上游只接受 0.5 / 1 / 2.5（`head_rad`）。
    public var headScale: Double
    /// 嘴巴幅度百分比 0…100（上游 `mouth_percent`）。
    public var mouthPercent: Double

    public static let allowedHeadScales: [Double] = [0.5, 1, 2.5]
    public static let maxLinearSpeed = 0.3
    public static let maxYawRate = 1.5

    public init(linearSpeed: Double = 0.15, yawRate: Double = 1.0, headScale: Double = 1, mouthPercent: Double = 100) {
        self.linearSpeed = min(max(linearSpeed, 0), PadSettings.maxLinearSpeed)
        self.yawRate = min(max(yawRate, 0), PadSettings.maxYawRate)
        self.headScale = PadSettings.allowedHeadScales.contains(headScale) ? headScale : 1
        self.mouthPercent = min(max(mouthPercent, 0), 100)
    }
}

public struct PadFrame: Equatable, Sendable {
    public var left: StickState
    public var right: StickState
    /// 0…1，对应上游 max(lt, rt)。
    public var mouth: Double
    public init(left: StickState = .zero, right: StickState = .zero, mouth: Double = 0) {
        self.left = left
        self.right = right
        self.mouth = mouth
    }
    public static let idle = PadFrame()

    public var isActive: Bool {
        PadMapper.dead(left.x) != 0 || PadMapper.dead(left.y) != 0 || PadMapper.dead(right.x) != 0
            || PadMapper.dead(right.y) != 0 || mouth > 0
    }
}

public enum PadMapper {
    /// 上游死区 0.1。
    public static func dead(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        let c = min(max(v, -1), 1)
        return abs(c) < 0.1 ? 0 : c
    }

    public static let zeroMove: JSONValue = ["vx": 0, "vy": 0, "vyaw": 0]

    /// 一帧对应的连续意图（按发送顺序）。
    public static func intents(for frame: PadFrame, mode: PadMode, settings: PadSettings) -> [(String, JSONValue)] {
        let lx = dead(frame.left.x), ly = dead(frame.left.y)
        let rx = dead(frame.right.x), ry = dead(frame.right.y)
        var calls: [(String, JSONValue)] = []
        switch mode {
        case .drive:
            calls.append(("robot.move", ["vx": .num(ly * settings.linearSpeed),
                                         "vy": .num(-lx * settings.linearSpeed),
                                         "vyaw": .num(-rx * settings.yawRate)]))
        case .head:
            let h = settings.headScale
            calls.append(("robot.move", zeroMove))
            calls.append(("robot.head", ["neck_pitch": .num(ry * h), "head_pitch": .num(-ly * h),
                                         "head_yaw": .num(-lx * h), "head_roll": .num(rx * h)]))
        case .body:
            calls.append(("robot.move", zeroMove))
            calls.append(("robot.pose", ["z": .num(ly * (ly >= 0 ? 0.010 : 0.025)),
                                         "pitch": .num(ry * 0.2618), "roll": .num(rx * 0.2618),
                                         "active": true]))
        }
        let mouth = min(max(frame.mouth.isFinite ? frame.mouth : 0, 0), 1)
        calls.append(("robot.mouth", ["open": .num(mouth * settings.mouthPercent / 100)]))
        return calls
    }

    /// 松手 / 离开页面 / 切到后台时清除本端的连续意图（上游 `Input.release`）。
    public static func releaseIntents(mode: PadMode) -> [(String, JSONValue)] {
        var calls: [(String, JSONValue)] = []
        if mode == .body { calls.append(("robot.pose", ["active": false])) }
        calls.append(("robot.move", zeroMove))
        calls.append(("robot.mouth", ["open": 0]))
        return calls
    }

    /// 停止按钮的完整序列：先把连续意图清零（通知），再请求 `robot.stop`（有回执）。
    /// 注意 robot.stop 在 robotd 里的定义是"停止移动、速度归零，不是卸力"，也不是物理急停。
    public static let stopNotifications: [(String, JSONValue)] = [
        ("robot.move", zeroMove),
        ("robot.pose", ["active": false]),
        ("robot.mouth", ["open": 0]),
    ]
}
