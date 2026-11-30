@testable import DuckCore
import Foundation
import XCTest

final class MemoryChannel: ByteChannel, @unchecked Sendable {
    let inbound: AsyncThrowingStream<Data, Error>
    private let cont: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var sentData: [Data] = []
    var onSend: ((Data) -> Void)?

    init() {
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        inbound = AsyncThrowingStream { c = $0 }
        cont = c
    }
    func feed(_ s: String) { cont.yield(Data(s.utf8)) }
    func send(_ data: Data) async throws {
        lock.lock(); sentData.append(data); lock.unlock()
        onSend?(data)
    }
    func close() { cont.finish() }
    var sent: [JSONValue] {
        lock.lock(); defer { lock.unlock() }
        return sentData.flatMap { d in d.split(separator: 0x0A).compactMap { try? JSONValue.parse(Data($0)) } }
    }
}

final class JSONValueTests: XCTestCase {
    func testBoolAndNumberAreDistinct() throws {
        let v = try JSONValue.parse(Data(#"{"a":true,"b":1,"c":1.5,"d":null,"e":[1,"x"]}"#.utf8))
        XCTAssertEqual(v["a"], .bool(true))
        XCTAssertNil(v["a"]?.double, "布尔值不能当数字")
        XCTAssertEqual(v["b"]?.int, 1)
        XCTAssertNil(v["b"]?.bool)
        XCTAssertEqual(v["c"]?.double, 1.5)
        XCTAssertTrue(v["d"]!.isNull)
        XCTAssertNil(v["e"]?.vector(2), "含非数值的向量无效")
    }

    func testSerializeIsSingleLineAndRejectsNonFinite() throws {
        let d = try JSONValue.object(["x": .num(0.15), "n": 2, "s": "a\nb"]).serialized()
        XCTAssertFalse(d.contains(0x0A))
        XCTAssertThrowsError(try JSONValue.num(.nan).serialized())
    }
}

final class FramerTests: XCTestCase {
    func testSplitsAcrossChunks() throws {
        var f = LineFramer()
        XCTAssertEqual(try f.append(Data("{\"a\":".utf8)), [])
        let lines = try f.append(Data("1}\n{\"b\":2}\n{\"c\"".utf8))
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, [#"{"a":1}"#, #"{"b":2}"#])
        XCTAssertEqual(f.pendingBytes, 4)
    }

    func testRejectsOversizedLine() {
        var f = LineFramer(maxLine: 8)
        XCTAssertThrowsError(try f.append(Data("0123456789".utf8)))
    }
}

final class WireTests: XCTestCase {
    func testRequestAndNotificationShape() throws {
        let r = try JSONValue.parse(RPCWire.request(id: 7, method: "robot.health", params: nil).dropLast())
        XCTAssertEqual(r["jsonrpc"], "2.0")
        XCTAssertEqual(r["id"]?.int, 7)
        XCTAssertNil(r["params"])
        let n = try JSONValue.parse(RPCWire.notification(method: "robot.move", params: PadMapper.zeroMove).dropLast())
        XCTAssertNil(n["id"], "连续意图必须是无 id 的通知")
        XCTAssertEqual(n["params"]?["vx"]?.double, 0)
    }
}

final class RPCClientTests: XCTestCase {
    func testMatchesRepliesByIDAndForwardsNotifications() async throws {
        let ch = MemoryChannel()
        ch.onSend = { data in
            guard let req = try? JSONValue.parse(Data(data.dropLast())), let id = req["id"]?.int else { return }
            // 故意乱序：先推一条通知，再回执
            ch.feed(#"{"jsonrpc":"2.0","method":"robot.state","params":{"t":1}}"# + "\n")
            ch.feed(#"{"jsonrpc":"2.0","id":\#(id),"result":{"healthy":true}}"# + "\n")
        }
        let c = RPCClient(name: "t", channel: ch)
        await c.start()
        let r = try await c.request("robot.health", nil, requireAccepted: false)
        XCTAssertEqual(r["healthy"], .bool(true))
        var it = c.notifications.makeAsyncIterator()
        let n = await it.next()
        XCTAssertEqual(n?.method, "robot.state")
    }

    func testRefusedAndRemoteError() async throws {
        let ch = MemoryChannel()
        ch.onSend = { data in
            guard let req = try? JSONValue.parse(Data(data.dropLast())), let id = req["id"]?.int else { return }
            if req["method"] == "robot.do" {
                ch.feed(#"{"jsonrpc":"2.0","id":\#(id),"result":{"accepted":false,"reason":"busy"}}"# + "\n")
            } else {
                ch.feed(#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":-32601,"message":"nope"}}"# + "\n")
            }
        }
        let c = RPCClient(name: "t", channel: ch)
        await c.start()
        do { _ = try await c.request("robot.do", ["skill": "x"]); XCTFail() } catch let e as RPCError {
            XCTAssertEqual(e, .refused("busy"))
        }
        do { _ = try await c.request("robot.setMode", nil); XCTFail() } catch let e as RPCError {
            XCTAssertEqual(e, .remote(code: -32601, message: "nope"))
        }
    }

    func testTimeoutDoesNotResend() async throws {
        let ch = MemoryChannel()
        let c = RPCClient(name: "t", channel: ch)
        await c.start()
        do { _ = try await c.request("robot.stop", nil, timeout: 0.2); XCTFail() } catch let e as RPCError {
            XCTAssertEqual(e, .timeout("robot.stop"))
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(ch.sent.count, 1, "超时后不得自动重发")
    }

    func testDisconnectFailsPending() async throws {
        let ch = MemoryChannel()
        ch.onSend = { _ in ch.close() }
        let c = RPCClient(name: "t", channel: ch)
        await c.start()
        do { _ = try await c.request("robot.health", nil, timeout: 2); XCTFail() } catch let e as RPCError {
            if case .disconnected = e {} else { XCTFail("\(e)") }
        }
    }
}

final class GamepadTests: XCTestCase {
    func calls(_ f: PadFrame, _ m: PadMode, _ s: PadSettings = PadSettings(linearSpeed: 0.3, yawRate: 1.5, headScale: 2.5)) -> [String: JSONValue] {
        Dictionary(PadMapper.intents(for: f, mode: m, settings: s), uniquingKeysWith: { a, _ in a })
    }

    /// 与 remote_input.py 对照：vx=ly*0.3，vy=-lx*0.3，vyaw=-rx*1.5（y 向上为正）。
    func testDriveMatchesUpstreamSigns() {
        let c = calls(PadFrame(left: StickState(x: 0.5, y: 1), right: StickState(x: -1, y: 0)), .drive)
        XCTAssertEqual(c["robot.move"]?["vx"]?.double ?? .nan, 0.3, accuracy: 1e-9)
        XCTAssertEqual(c["robot.move"]?["vy"]?.double ?? .nan, -0.15, accuracy: 1e-9)
        XCTAssertEqual(c["robot.move"]?["vyaw"]?.double ?? .nan, 1.5, accuracy: 1e-9)
        XCTAssertNil(c["robot.head"])
    }

    func testDeadzoneAndClamp() {
        let c = calls(PadFrame(left: StickState(x: 0.05, y: 7)), .drive)
        XCTAssertEqual(c["robot.move"]?["vy"]?.double, 0)
        XCTAssertEqual(c["robot.move"]?["vx"]?.double ?? .nan, 0.3, accuracy: 1e-9, "超出 ±1 的输入被截断")
        XCTAssertFalse(PadFrame(left: StickState(x: 0.09, y: -0.09)).isActive)
    }

    func testHeadAndBodyZeroTheWalk() {
        let h = calls(PadFrame(left: StickState(x: 1, y: 0), right: StickState(x: 0, y: 1)), .head)
        XCTAssertEqual(h["robot.move"], PadMapper.zeroMove)
        XCTAssertEqual(h["robot.head"]?["head_yaw"]?.double, -2.5)
        XCTAssertEqual(h["robot.head"]?["neck_pitch"]?.double, 2.5)
        let b = calls(PadFrame(left: StickState(x: 0, y: -1)), .body)
        XCTAssertEqual(b["robot.move"], PadMapper.zeroMove)
        XCTAssertEqual(b["robot.pose"]?["z"]?.double ?? .nan, -0.025, accuracy: 1e-9)
        XCTAssertEqual(b["robot.pose"]?["active"], .bool(true))
    }

    func testSettingsAreBounded() {
        let s = PadSettings(linearSpeed: 5, yawRate: 9, headScale: 3, mouthPercent: 400)
        XCTAssertEqual(s.linearSpeed, 0.3)
        XCTAssertEqual(s.yawRate, 1.5)
        XCTAssertEqual(s.headScale, 1)
        XCTAssertEqual(s.mouthPercent, 100)
    }

    func testReleaseAndStopSequences() {
        XCTAssertEqual(PadMapper.releaseIntents(mode: .body).first?.0, "robot.pose")
        XCTAssertEqual(PadMapper.stopNotifications.first?.0, "robot.move")
        XCTAssertEqual(PadMapper.stopNotifications.first?.1, PadMapper.zeroMove)
    }
}

final class ModelTests: XCTestCase {
    func testBusStatusMotionMode() throws {
        let v = try JSONValue.parse(Data(#"""
        {"mode":"motion","phase":"control","homed":true,"native":{"torque_state_confirmed":true,
         "joints":[{"id":20,"joint":"left_hip_yaw","position_raw":3072,"position_rad":0.5,"temperature_c":40,"voltage_v":7.4,"current_ma":12}]}}
        """#.utf8))
        let b = BusStatusReport(v, targets: [0.25] + Array(repeating: nil, count: 14))
        XCTAssertEqual(b.homed, true)
        XCTAssertEqual(b.servos.count, 15)
        XCTAssertEqual(b.servos[0].encoderDeg, 90)
        XCTAssertEqual(b.servos[0].angleDeg ?? 0, 28.6478897, accuracy: 1e-5)
        XCTAssertEqual(b.servos[0].targetDeg ?? 0, 14.3239449, accuracy: 1e-5)
        XCTAssertFalse(b.servos[1].present)
        XCTAssertNil(b.servos[1].temperatureC, "缺失不当 0")
        XCTAssertTrue(b.csv().contains("20,left_hip_yaw,live"))
    }

    func testBusStatusCommissioningUsesLastSample() throws {
        let v = try JSONValue.parse(Data(#"{"mode":"commissioning","last_sample":{"servos":[{"id":30,"position_raw":2048,"current_ma":5}]}}"#.utf8))
        let b = BusStatusReport(v)
        let neck = b.servos.first { $0.id == 30 }!
        XCTAssertEqual(neck.encoderDeg, 0)
        XCTAssertNil(neck.currentMA, "标定模式不显示电流毫安（上游同样置空）")
    }

    func testTofValidity() throws {
        let v = try JSONValue.parse(Data(#"{"seq":3,"rows":2,"cols":2,"distance_mm":[100,0,300,400],"status":[5,5,9,6]}"#.utf8))
        let f = try XCTUnwrap(TofFrameData(v))
        XCTAssertEqual(f.distanceMM, [100, nil, 300, nil])
        XCTAssertEqual(f.nearestMM, 100)
        XCTAssertNil(TofFrameData(try JSONValue.parse(Data(#"{"rows":8,"cols":8,"distance_mm":[1]}"#.utf8))))
    }

    func testHealthAndState() throws {
        let h = HealthReport(try JSONValue.parse(Data(#"{"healthy":false,"reason":"bus","battery":{"volts":7.1,"percent":20},"imu":{"ready":true,"consecutive_stale_blocks":30}}"#.utf8)))
        XCTAssertEqual(h.healthy, false)
        XCTAssertEqual(h.batteryPercent, 20)
        XCTAssertEqual(h.imuFrozen, true)
        let s = RobotStateSnapshot(try JSONValue.parse(Data(#"{"policy":"walk","safety":{"fallen":false,"limp":false,"gravity":[0,0,-9.8]},"joints":[0.1,null]}"#.utf8)))
        XCTAssertEqual(s.rollPitchDeg?.roll ?? 99, 0, accuracy: 1e-9)
        XCTAssertEqual(s.joints.count, 2)
        XCTAssertNil(s.joints[1])
    }

    func testSystemInfoPadDetection() throws {
        let v = try JSONValue.parse(Data(#"{"hostname":"duck","gamepads":[{"name":"Microduck R17 Web Xbox","event":"event3","web":true}]}"#.utf8))
        XCTAssertFalse(SystemInfo(v).physicalPadConnected, "上游中控自己的虚拟手柄不算实体手柄")
    }
}

final class RemoteCommandTests: XCTestCase {
    func testShellQuoteRoundTripsThroughSh() throws {
        let tricky = #"a'b "c" $HOME `x` \n ;"#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf %s " + RemoteCommands.shellQuote(tricky)]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), tricky)
    }

    func testSocketPathValidation() {
        XCTAssertNoThrow(try RemoteCommands.bridge(socketPath: "/run/robotd.sock"))
        XCTAssertThrowsError(try RemoteCommands.bridge(socketPath: "relative.sock"))
        XCTAssertThrowsError(try RemoteCommands.bridge(socketPath: "/run/a:b"))
    }

    func testFingerprintMatchesSshKeygenFormat() {
        // ssh-keygen -lf 对同一公钥行给出的值（tools/e2e.sh 里对真实 sshd 再核对一次）。
        let line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
        XCTAssertEqual(HostKeyFingerprint.sha256(openSSH: line)?.hasPrefix("SHA256:"), true)
        XCTAssertNil(HostKeyFingerprint.sha256(openSSH: "garbage"))
    }

    func testDeviceKeyProducesOpenSSHLine() {
        let k = DeviceKey.generate()
        XCTAssertTrue(k.publicLine.hasPrefix("ssh-ed25519 "))
        XCTAssertEqual(k.raw.count, 32)
        XCTAssertEqual(DeviceKey.publicLine(raw: k.raw), k.publicLine)
    }
}
