import Foundation

/// 上游 `diagnostic-export.js` 的精简诊断包（`microduck-console-diagnostic/v1`）。
/// 导出前去掉 password / secret / token / credential / private_key，以及 log / stdout / stderr / source。
public enum DiagnosticExport {
    public static let schema = "microduck-console-diagnostic/v1"
    private static let servoFields = [
        "id", "status", "position_raw", "angle_deg", "target_deg", "speed_raw",
        "current_raw", "temperature_c", "voltage_v", "torque_enabled", "hardware_error",
    ]

    public static func clean(_ value: JSONValue) -> JSONValue {
        switch value {
        case .array(let a): return .array(a.map(clean))
        case .object(let o):
            var out: [String: JSONValue] = [:]
            for (k, v) in o {
                let lower = k.lowercased()
                if lower.contains("password") || lower.contains("secret") || lower.contains("token")
                    || lower.contains("credential") || lower.contains("private_key") { continue }
                if k == "log" || k == "stdout" || k == "stderr" || k == "source" { continue }
                out[k] = clean(v)
            }
            return .object(out)
        default: return value
        }
    }

    private static func pick(_ value: JSONValue?, _ keys: [String]) -> JSONValue {
        guard let o = value?.object else { return .object([:]) }
        var out: [String: JSONValue] = [:]
        for k in keys { if let v = o[k] { out[k] = v } }
        return .object(out)
    }

    public static func faults(_ frame: JSONValue) -> JSONValue {
        let b = frame["bus"] ?? .object([:])
        let n = b["native"] ?? .object([:])
        let channelsSrc = frame["channels"]?.object ?? [:]
        var channels: [String: JSONValue] = [:]
        for (k, v) in channelsSrc {
            if v["status"]?.string == "error" || v["status"]?.string == "stale" || v["error"] != nil {
                channels[k] = pick(v, ["status", "error"])
            }
        }
        let servos = (frame["servos"]?.array ?? []).filter {
            $0["hardware_error"] != nil && $0["hardware_error"] != .null
                || $0["status"]?.string == "error" || $0["status"]?.string == "stale"
        }.map { pick($0, ["id", "status", "hardware_error"]) }
        return .object([
            "channels": .object(channels),
            "last_cycle_error": b["last_cycle_error"] ?? .null,
            "last_enable_refusal": b["last_enable_refusal"] ?? .null,
            "last_failure": b["last_failure"] ?? .null,
            "communication": pick(n["telemetry"], ["last_error", "last_failure"]),
            "stale_joint_ids": n["stale_joint_ids"] ?? .array([]),
            "held_joint_ids": n["held_joint_ids"] ?? .array([]),
            "imu": pick(frame["imu"], ["status", "reason"]),
            "servos": .array(servos),
        ])
    }

    public static func sample(_ f: JSONValue) -> JSONValue {
        let b = f["bus"] ?? .object([:])
        let n = b["native"] ?? .object([:])
        let servos = (f["servos"]?.array ?? []).map { s -> JSONValue in
            .array(servoFields.map { s[$0] ?? .null })
        }
        return .object([
            "at": f["at"] ?? .null,
            "service_sample_fresh": f["service_sample_fresh"] ?? .null,
            "state": pick(f["state"], ["policy", "move", "head", "safety", "loop", "odom"]),
            "bus": pick(b, ["cycle", "phase", "mode", "policy_enabled", "homed", "torque_off_pending",
                            "active_action_scale", "active_target_filters", "voltage_scale_mult", "scale_use",
                            "fresh_sample", "read_recovery"]),
            "hardware": .object([
                "imu_ready": n["imu_ready"] ?? .null,
                "imu_sequence": n["imu_sequence"] ?? .null,
                "stale_joint_ids": n["stale_joint_ids"] ?? .null,
                "held_joint_ids": n["held_joint_ids"] ?? .null,
                "torque_state_confirmed": n["torque_state_confirmed"] ?? .null,
                "communication": pick(n["telemetry"], ["session", "total_reads", "failed_reads", "complete_but_late"]),
            ]),
            "health": f["health"] ?? .null,
            "imu": f["imu"] ?? .null,
            "servos": .array(servos),
            "tof": pick(f["tof"], ["seq", "at_us", "subscription"]),
        ])
    }

    /// 从 recording v1（或仅当前快照）生成诊断 JSON。
    public static func report(recording: JSONValue? = nil, current: JSONValue? = nil,
                              startup: JSONValue? = nil) throws -> Data {
        let frames = recording?["frames"]?.array ?? []
        let last = current ?? frames.last ?? .object([:])
        var selected = Set<Int>()
        var events: [JSONValue] = []
        var previous: String?
        var next = -Double.infinity
        func addContext(_ i: Int) {
            let lo = max(0, i - 10)
            let hi = min(frames.count - 1, i + 10)
            if hi >= lo { for j in lo...hi { selected.insert(j) } }
        }
        for (i, f) in frames.enumerated() {
            let at = f["at"]?.double ?? 0
            if at >= next { selected.insert(i); next = at + 1 }
            let fault = faults(f)
            let key = (try? fault.serialized()).map { String(data: $0, encoding: .utf8) ?? "" } ?? ""
            if key != previous {
                var ev = fault.object ?? [:]
                ev["at"] = .number(at)
                events.append(.object(ev))
                if previous != nil { addContext(i) }
                previous = key
            }
        }
        if !frames.isEmpty { selected.insert(frames.count - 1) }
        let samples = selected.sorted().map { sample(frames[$0]) }
        let commands = (recording?["service_commands"]?.array ?? []).map {
            pick($0, ["at", "recorded_at", "action", "status", "command", "phase", "message", "error", "result",
                      "install_progress", "transfer_progress"])
        }
        var currentObj = sample(last).object ?? [:]
        currentObj["faults"] = faults(last)
        if let startup { currentObj["startup"] = clean(startup) }
        currentObj["system"] = last["system"] ?? .null
        let root = JSONValue.object([
            "schema": .string(schema),
            "version": last["version"] ?? .string(UpstreamRelease.consoleVersion),
            "baseline": recording?["baseline"] ?? .string(Recording.baseline),
            "created_at": recording?["created_at"] ?? .number(Date().timeIntervalSince1970),
            "mode": recording?["mode"] ?? .string("live"),
            "capture": .object([
                "source_frames": .number(Double(frames.count)),
                "saved_samples": .number(Double(selected.count)),
                "normal_interval_seconds": .number(1),
                "fault_context_seconds": .number(1),
                "note": .string("用于排障；正常运行约每秒一份摘要，状态变化和操作前后保留原采样。完整动作回放从录制与回放单独导出。"),
            ]),
            "servo_columns": .array(servoFields.map { .string($0) }),
            "events": .array(events),
            "samples": .array(samples),
            "current": .object(currentObj),
            "service_commands": .array(commands),
            "last_failure": recording?["last_failure"] ?? .null,
        ])
        return try clean(root).serialized()
    }
}
