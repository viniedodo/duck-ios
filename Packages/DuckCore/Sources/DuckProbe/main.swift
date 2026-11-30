import DuckCore
import Foundation

// 命令行探针：用与 App 相同的 DuckCore 代码连接一台主机，做只读检查；
// 加 --exercise 时额外发送一帧行走意图并立即 STOP（只应对测试替身使用）。
// 用法：duck-probe --host H [--port 22] --user U --password P [--accept SHA256:…]
//                  [--keyfile F] [--genkey F] [--robotd /run/robotd.sock] [--tof /run/tofd/tof.sock] [--seconds 4] [--exercise]

var args = [String: String]()
var flags = Set<String>()
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    guard a.hasPrefix("--") else { continue }
    let key = String(a.dropFirst(2))
    if ["exercise"].contains(key) { flags.insert(key); continue }
    args[key] = it.next() ?? ""
}

func out(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }

guard args["genkey"] != nil || (args["host"] != nil && args["user"] != nil) else {
    out("missing --host/--user")
    exit(2)
}
if args["genkey"] != nil {
    // --genkey PATH：生成测试用 Ed25519 私钥（base64 原始字节）写到 PATH，并打印公钥行。
    let k = DeviceKey.generate()
    try! k.raw.base64EncodedString().write(toFile: args["genkey"]!, atomically: true, encoding: .utf8)
    out(k.publicLine)
    exit(0)
}
let auth: SSHAuth
if let kf = args["keyfile"], let b64 = try? String(contentsOfFile: kf, encoding: .utf8),
   let raw = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines)) {
    auth = .ed25519(rawRepresentation: raw)
} else {
    auth = .password(args["password"] ?? "")
}
let host = args["host"] ?? "", user = args["user"] ?? ""
let config = ConnectionConfig(host: host, port: Int(args["port"] ?? "22") ?? 22, username: user, auth: auth,
                              hostKey: HostKeyPolicy(pinned: args["pin"], acceptOnce: args["accept"]),
                              robotdSocket: args["robotd"] ?? RemoteCommands.robotdSocket,
                              tofSocket: args["tof"] ?? RemoteCommands.tofdSocket)
let seconds = Double(args["seconds"] ?? "4") ?? 4

// --repair repair|pair [--mac AA:..] [--sudo-file F]：只跑一次手柄修复事务（只应对测试主机使用）。
if let op = args["repair"] {
    let sem = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task {
        defer { sem.signal() }
        do {
            let session = try await DuckSession.connect(config)
            let pw = args["sudo-file"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .newlines)
            do {
                let r = try await session.runGamepadRepair(
                    address: args["mac"] ?? "", operation: GamepadRepair.Operation(rawValue: op) ?? .repair, password: pw,
                    onProgress: { p in out("PROGRESS \(p.phase) \(p.status) \(p.title) · \(p.message)") },
                    onDetail: { d in out("DETAIL \(d)") })
                out("RECEIPT status=\(r.status) phase=\(r.phase) message=\(r.message)")
            } catch let f as GamepadRepair.Failure {
                out("REPAIR_FAILURE \(f)")
                code = 4
            }
            await session.close()
        } catch {
            out("CONNECT_ERROR \(error)")
            code = 3
        }
    }
    sem.wait()
    exit(code)
}

let done = DispatchSemaphore(value: 0)
var exitCode: Int32 = 0
Task {
    defer { done.signal() }
    let session: DuckSession
    do {
        session = try await DuckSession.connect(config)
    } catch {
        out("CONNECT_ERROR \(error)")
        exitCode = 3
        return
    }
    out("CONNECTED fingerprint=\(session.hostFingerprint)")
    await session.startStreams()
    await session.setTof(enabled: true)
    await session.setBusInterval(0.25)
    await session.refreshCatalog()
    var counts = [String: Int]()
    let collector = Task {
        for await e in session.events {
            switch e {
            case .health(let h): counts["health", default: 0] += 1; if counts["health"] == 1 { out("HEALTH healthy=\(h.healthy.map(String.init) ?? "nil") battery=\(h.batteryPercent ?? -1)") }
            case .state(let s): counts["state", default: 0] += 1; if counts["state"] == 1 { out("STATE policy=\(s.policy ?? "nil") rollpitch=\(String(describing: s.rollPitchDeg))") }
            case .bus(let b): counts["bus", default: 0] += 1; if counts["bus"] == 1 { out("BUS mode=\(b.mode ?? "nil") homed=\(String(describing: b.homed)) servos=\(b.servos.filter(\.present).count)/15 first=\(b.servos[0].label) temp=\(b.servos[0].temperatureC ?? -1)") }
            case .tof(let f): counts["tof", default: 0] += 1; if counts["tof"] == 1 { out("TOF \(f.rows)x\(f.cols) valid=\(f.validCount) near=\(f.nearestMM ?? -1)") }
            case .system(let s): counts["system", default: 0] += 1; if counts["system"] == 1 { out("SYSTEM host=\(s.hostname ?? "nil") pads=\(s.gamepads.count) uptime=\(s.uptimeS ?? -1)") }
            case .skills(let k): out("SKILLS \(k.allNames)")
            case .policies(let p): out("POLICIES mode=\(p.mode ?? "nil") slots=\(p.slots.map(\.slot))")
            case .bindings(let b): out("BINDINGS \(b.map { "\($0.button)=\($0.skill)" })")
            case .capabilities(let c): out("CAPS accepted=\(c["accepted"]?.bool ?? false)")
            case .link(let n, let up, let d): if !up { out("LINK_DOWN \(n.rawValue): \(d)") }
            case .log(let l): out("LOG \(l)")
            case .tofSubscription(let s): out("TOFSUB accepted=\(s.accepted) sensor=\(s.sensor ?? "nil")")
            case .closed(let r): out("CLOSED \(r)")
            }
        }
    }
    if flags.contains("exercise") {
        try? await Task.sleep(nanoseconds: 800_000_000)
        let frame = PadFrame(left: StickState(x: 0, y: 1))
        do {
            try await session.sendIntents(PadMapper.intents(for: frame, mode: .drive, settings: PadSettings()))
            out("INTENT sent drive vx=\(PadSettings().linearSpeed)")
            let which = try await session.startButton()
            out("START \(which)")
            do { try await session.request("robot.do", ["skill": "refuse_me"]) } catch { out("REFUSED \(error)") }
        } catch { out("INTENT_ERROR \(error)"); exitCode = 4 }
        switch await session.emergencyStop() {
        case .success: out("STOP ok")
        case .failure(let e): out("STOP failed \(e)"); exitCode = 5
        }
    }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    await session.close()
    _ = await collector.value
    out("COUNTS \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
}
done.wait()
exit(exitCode)
