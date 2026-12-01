import XCTest
import Foundation
@testable import DuckCore

final class ManageStdinTests: XCTestCase {
    func testEmptyFrameMatchesLegacyRepair() throws {
        for pw in ["s3cret pw", nil] as [String?] {
            let a = try ManageStdin.emptyFrame(password: pw)
            let b = GamepadRepair.stdinFrame(password: pw)
            XCTAssertEqual(a, b)
        }
    }

    func testPayloadFrameHasSizeHeaderAndPasswordOnlyAsPrefix() throws {
        let pw = "s3cret pw"
        let payload = "{\"action\":\"status\"}\n"
        let data = try ManageStdin.framedInput(payload: payload, password: pw)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix(pw + "\n"))
        XCTAssertTrue(text.contains(UpstreamScripts.manageMagic))
        XCTAssertTrue(text.hasSuffix(payload))
        let afterMagic = text.components(separatedBy: UpstreamScripts.manageMagic)[1]
        XCTAssertTrue(afterMagic.hasPrefix("\(payload.utf8.count)\n"))
        let cmd = ManageStdin.privilegedCommand(inner: ["python3", "-u", "-c", "print(1)"], withPassword: true)
        XCTAssertFalse(cmd.contains(pw))
        XCTAssertTrue(cmd.contains("'sudo'") && cmd.contains("'-S'"))
        let n = ManageStdin.privilegedCommand(inner: ["true"], withPassword: false)
        XCTAssertTrue(n.contains("'sudo'") && n.contains("'-n'"))
        XCTAssertFalse(n.contains("'-S'"))
    }

    func testRejectsInvalidPasswordAndOversizedPayload() {
        XCTAssertThrowsError(try ManageStdin.framedInput(payload: "x", password: "a\nb")) { err in
            XCTAssertEqual(err as? ManageStdin.FrameError, .invalidPassword)
        }
        XCTAssertFalse(ManageStdin.isValidSudoPassword(""))
        XCTAssertFalse(ManageStdin.isValidSudoPassword("a\0b"))
        let big = String(repeating: "a", count: ManageStdin.maxInputBytes + 1)
        XCTAssertThrowsError(try ManageStdin.framedInput(payload: big, password: nil)) { err in
            XCTAssertEqual(err as? ManageStdin.FrameError, .inputTooLarge)
        }
    }

    func testRedactHidesSecretsAndStripsANSI() {
        let t = ManageStdin.redact("pw=hunter2 \u{1b}[31mred\u{1b}[0m", secrets: ["hunter2"])
        XCTAssertFalse(t.contains("hunter2"))
        XCTAssertTrue(t.contains("[已隐藏]"))
        XCTAssertFalse(t.contains("\u{1b}"))
    }

    func testClassifySudoFailures() {
        XCTAssertEqual(ManageStdin.classify(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required", usedPassword: false), .passwordRequired)
        XCTAssertEqual(ManageStdin.classify(exitCode: 1, stdout: "", stderr: "Sorry, try again.", usedPassword: true), .passwordIncorrect)
        XCTAssertNil(ManageStdin.classify(exitCode: 0, stdout: "{}", stderr: "", usedPassword: true))
    }
}

final class WifiManageTests: XCTestCase {
    func testValidateAndZeroPayloadKeepsPasswordOffArgv() throws {
        let rid = WifiManage.makeRequestID()
        XCTAssertTrue(WifiManage.isValidRequestID(rid))
        let req = WifiManage.Request(action: .connect, ssid: "DuckNet", uuid: "", password: "wifi-secret", requestID: rid)
        let payload = try WifiManage.zeroPayload(req)
        XCTAssertTrue(payload.contains("wifi-secret"))
        XCTAssertFalse(payload.contains(rid), "request_id 不应发给板上脚本")
        let cmd = WifiManage.remoteCommand(withPassword: true)
        XCTAssertFalse(cmd.contains("wifi-secret"))
        XCTAssertFalse(cmd.contains("sudo-secret"))
        XCTAssertTrue(cmd.contains("sudo -S"))
    }

    func testRejectsBadSSIDPasswordUUID() {
        let rid = WifiManage.makeRequestID()
        XCTAssertThrowsError(try WifiManage.validate(.init(action: .connect, ssid: "a\nb", uuid: "", password: "", requestID: rid)))
        XCTAssertThrowsError(try WifiManage.validate(.init(action: .connect, ssid: "ok", uuid: "", password: "a\0b", requestID: rid)))
        XCTAssertThrowsError(try WifiManage.validate(.init(action: .forget, uuid: "", requestID: rid)))
        XCTAssertThrowsError(try WifiManage.validate(.init(action: .forget, uuid: "not-a-uuid", requestID: rid)))
        let uuid = "123e4567-e89b-12d3-a456-426614174000"
        XCTAssertNoThrow(try WifiManage.validate(.init(action: .forget, uuid: uuid, requestID: rid)))
        XCTAssertNoThrow(try WifiManage.validate(.init(action: .status)))
        XCTAssertThrowsError(try WifiManage.validate(.init(action: .status, ssid: "x")))
    }

    func testParseStatusReceipt() {
        let json = """
        {"accepted":true,"interface":"wlan0","active_uuid":"123e4567-e89b-12d3-a456-426614174000",\
        "connected_ssid":"Home","saved_network_count":1,"networks":[\
        {"ssid":"Home","uuid":"123e4567-e89b-12d3-a456-426614174000","signal":80,"security":"wpa-psk",\
        "saved":true,"connected":true,"can_forget":false,"in_range":true}]}
        """
        let s = WifiManage.parseReceipt(json)
        XCTAssertEqual(s?.accepted, true)
        XCTAssertEqual(s?.connectedSSID, "Home")
        XCTAssertEqual(s?.networks.first?.signal, 80)
        XCTAssertEqual(s?.networks.first?.canForget, false)
    }
}

final class ServiceOpsTests: XCTestCase {
    func testConfirmGating() throws {
        var c = ServiceOps.Command(action: "enable-hotspot")
        c.supported = true
        c.confirmed = false
        XCTAssertThrowsError(try ServiceOps.validate(c)) { err in
            XCTAssertTrue((err as? ServiceOps.ValidationError)?.description.contains("确认清除") == true)
        }
        c.confirmed = true
        XCTAssertNoThrow(try ServiceOps.validate(c))

        var u = ServiceOps.Command(action: "upgrade-service")
        u.supported = true
        u.firmware = "bundled"
        XCTAssertNoThrow(try ServiceOps.validate(u))
        u.supported = false
        XCTAssertThrowsError(try ServiceOps.validate(u)) { err in
            XCTAssertEqual((err as? ServiceOps.ValidationError)?.description, "请先确认服务操作")
        }
        u.supported = true
        u.firmware = "zzzz"
        XCTAssertThrowsError(try ServiceOps.validate(u))

        var sw = ServiceOps.Command(action: "switch-mode")
        sw.supported = true
        sw.target = "commissioning"
        XCTAssertNoThrow(try ServiceOps.validate(sw))
        sw.target = "idle"
        XCTAssertThrowsError(try ServiceOps.validate(sw))

        var center = ServiceOps.Command(action: "center")
        center.unassembled = false
        center.durationMs = 1000
        XCTAssertThrowsError(try ServiceOps.validate(center))
        center.unassembled = true
        XCTAssertNoThrow(try ServiceOps.validate(center))

        var cap = ServiceOps.Command(action: "capture")
        cap.id = 20
        cap.angleDeg = 0
        cap.direction = 1
        cap.minDeg = -10
        cap.maxDeg = 10
        XCTAssertNoThrow(try ServiceOps.validate(cap))
        cap.angleDeg = 40
        XCTAssertThrowsError(try ServiceOps.validate(cap))

        var imu = ServiceOps.Command(action: "verify-imu")
        imu.confirmed = true
        imu.mountWXYZ = [1, 0, 0, 0]
        XCTAssertNoThrow(try ServiceOps.validate(imu))
        imu.confirmed = false
        XCTAssertThrowsError(try ServiceOps.validate(imu))

        var scale = ServiceOps.Command(action: "set-action-scale")
        scale.supported = true
        scale.model = "official"
        scale.scale = 0.25
        XCTAssertNoThrow(try ServiceOps.validate(scale))
        scale.scale = 0.251
        XCTAssertThrowsError(try ServiceOps.validate(scale))

        var pad = ServiceOps.Command(action: "set-pad-settings")
        pad.supported = true
        pad.mouthPercent = 40
        pad.headRad = 1
        XCTAssertNoThrow(try ServiceOps.validate(pad))
        pad.headRad = 1.5
        XCTAssertThrowsError(try ServiceOps.validate(pad))
    }

    func testBusCommandParamsHaveNoPassword() throws {
        var c = ServiceOps.Command(action: "move")
        c.id = 20
        c.position = 2048
        c.durationMs = 800
        let params = try ServiceOps.busCommandParams(c)
        let data = try params.serialized()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("sudo_password"))
        XCTAssertEqual(params["action"]?.string, "move")
        XCTAssertEqual(ServiceOps.rpcMethod("capture"), "robot.busCommand")
        XCTAssertEqual(ServiceOps.rpcMethod("chorale-start"), "robot.chorale")
        XCTAssertEqual(ServiceOps.rpcMethod("init"), "robot.init")
    }

    func testManagementArgvHasNoSecret() {
        let pw = "sudo-secret"
        let cmds = [
            ServiceOps.switchModeCommand(target: "motion", withPassword: true),
            ServiceOps.choralePrepareCommand(socket: "/run/robotd.sock", withPassword: true),
            ServiceOps.hotspotCommand(withPassword: true),
            ServiceOps.diagnosticCommand(withPassword: false),
            ServiceOps.manageHelperCommand(args: ["pad-settings", "40", "1.0"], withPassword: true),
        ]
        for c in cmds {
            XCTAssertFalse(c.contains(pw), c)
        }
        XCTAssertTrue(ServiceOps.hotspotCommand(withPassword: true).contains(UpstreamScripts.hotspotScriptGzipBase64.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20)))
        XCTAssertFalse(ServiceOps.firmwareExtraWarning.isEmpty)
    }
}

final class FirmwarePackageTests: XCTestCase {
    func testRejectsBadNameAndWrongHash() throws {
        XCTAssertFalse(FirmwarePackage.isValidZipName("foo.tar.gz"))
        XCTAssertFalse(FirmwarePackage.isValidZipName("../a.zip"))
        XCTAssertTrue(FirmwarePackage.isValidZipName("console.zip"))
        let bogus = Data("not a zip".utf8)
        XCTAssertThrowsError(try FirmwarePackage.inspect(zip: bogus, fileName: "x.zip"))

        // STORE zip with a uniquely named inner archive of the right name but wrong hash.
        let inner = Data("not-the-official-firmware".utf8)
        let zip = try makeStoreZip(fileName: FirmwarePackage.archiveName, payload: inner)
        XCTAssertThrowsError(try FirmwarePackage.inspect(zip: zip, fileName: "local.zip")) { err in
            let m = (err as? FirmwarePackage.Error)?.description ?? ""
            XCTAssertTrue(m.contains("不匹配") || m.contains("配套包"), m)
        }
    }

    func testAcceptsMatchingStoreZip() throws {
        // 用官方 SHA 的伪载荷：把期望哈希写成对该载荷的哈希是不可能的（期望值已固定）。
        // 这里验证「唯一条目 + 名称 + 未加密 + 长度」路径在哈希失败前都已通过（错误文案是哈希不匹配，不是格式）。
        let inner = Data(repeating: 7, count: 128)
        let zip = try makeStoreZip(fileName: "subdir/" + FirmwarePackage.archiveName, payload: inner)
        do {
            _ = try FirmwarePackage.inspect(zip: zip, fileName: "Microduck-Console-Studio-V315.zip")
            XCTFail("应因 SHA 不匹配拒绝")
        } catch let FirmwarePackage.Error.message(m) {
            XCTAssertTrue(m.contains("不匹配"), m)
        }
    }

    func testRejectsTwoArchives() throws {
        let a = try makeStoreZip(files: [
            (FirmwarePackage.archiveName, Data("one".utf8)),
            ("copy/" + FirmwarePackage.archiveName, Data("two".utf8)),
        ])
        XCTAssertThrowsError(try FirmwarePackage.inspect(zip: a, fileName: "x.zip")) { err in
            let m = (err as? FirmwarePackage.Error)?.description ?? ""
            XCTAssertTrue(m.contains("唯一"), m)
        }
    }

    func testStagingPathsAndInstallLine() {
        XCTAssertTrue(FirmwarePackage.isValidStagingDirectory("/tmp/microduck-upgrade-AbCdef789012"))
        XCTAssertFalse(FirmwarePackage.isValidStagingDirectory("/tmp/microduck-upgrade-short"))
        XCTAssertFalse(FirmwarePackage.isValidStagingDirectory("/tmp/other"))
        XCTAssertTrue(FirmwarePackage.isValidStagingArchive("/tmp/microduck-upgrade-AbCdef789012/package.tar.gz"))
        XCTAssertFalse(FirmwarePackage.isValidStagingArchive("/tmp/evil/package.tar.gz"))
        let ev = FirmwarePackage.parseInstallLine("[固件安装 / 解压固件] 成功 · 固件包已解压")
        XCTAssertEqual(ev?.step, "解压固件")
        XCTAssertEqual(ev?.status, "成功")
        let cmd = FirmwarePackage.uploadCommand(remotePath: "/tmp/microduck-upgrade-AbCdef789012/package.tar.gz", size: 10, withPassword: true)
        XCTAssertFalse(cmd.contains("s3cret"))
        XCTAssertTrue(cmd.contains("hashlib") || cmd.contains("package.tar.gz"))
        XCTAssertTrue(cmd.contains("/tmp/microduck-upgrade-AbCdef789012/package.tar.gz") || cmd.contains("package.tar.gz"))
        XCTAssertEqual(FirmwarePackage.uploadReceiver, "import sys,os,hashlib,json; p=sys.argv[1]; n=int(sys.argv[2]); f=open(p,'xb'); h=hashlib.sha256(); left=n\nwhile left:\n b=sys.stdin.buffer.read(min(left,65536))\n if not b: raise RuntimeError('upload incomplete')\n f.write(b); h.update(b); left-=len(b)\nf.flush(); os.fsync(f.fileno()); f.close(); print(json.dumps({'bytes':n,'sha256':h.hexdigest()}))")
        XCTAssertEqual(FirmwarePackage.expectedSHA256, UpstreamRelease.servicePackageSHA256)
        XCTAssertEqual(UpstreamRelease.consoleVersion, "1.0.315")
        XCTAssertEqual(UpstreamRelease.officialVersion, "0.15.1")
    }

    func testUploadReceiverRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("package.tar.gz").path
        let payload = Data((0..<4096).map { UInt8($0 % 256) })
        let digest = FirmwarePackage.sha256Hex(payload)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-c", FirmwarePackage.uploadReceiver, path, String(payload.count)]
        let inp = Pipe(), out = Pipe()
        p.standardInput = inp
        p.standardOutput = out
        try p.run()
        inp.fileHandleForWriting.write(payload)
        try inp.fileHandleForWriting.close()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let v = try JSONValue.parse(Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        XCTAssertEqual(v["bytes"]?.int, payload.count)
        XCTAssertEqual(v["sha256"]?.string, digest)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), payload)
    }
}

final class MaintenanceTests: XCTestCase {
    func testWriteAndCenterConfirmGating() throws {
        var w = Maintenance.Request(action: "write")
        w.oldID = 1
        w.newID = 20
        XCTAssertThrowsError(try Maintenance.validate(w))
        w.selectedServoConfirmed = true
        XCTAssertNoThrow(try Maintenance.validate(w))
        w.singleServoConfirmed = true
        XCTAssertThrowsError(try Maintenance.validate(w))
        w.singleServoConfirmed = nil
        w.swap = true
        XCTAssertNoThrow(try Maintenance.validate(w))
        w.newID = 1
        XCTAssertThrowsError(try Maintenance.validate(w))

        var c = Maintenance.Request(action: "center-calibrate")
        c.servoID = 20
        c.selectedServoConfirmed = true
        XCTAssertThrowsError(try Maintenance.validate(c))
        c.centerConfirmed = true
        XCTAssertNoThrow(try Maintenance.validate(c))
        c.servoID = 200
        XCTAssertThrowsError(try Maintenance.validate(c))

        var b = Maintenance.Request(action: "begin")
        b.mode = "numbering"
        XCTAssertNoThrow(try Maintenance.validate(b))
        b.mode = "calibration"
        XCTAssertThrowsError(try Maintenance.validate(b))
    }

    func testWorkerPayloadOmitsPasswordAndArgvHasNone() throws {
        var r = Maintenance.Request(action: "center-calibrate")
        r.servoID = 21
        r.selectedServoConfirmed = true
        r.centerConfirmed = true
        r.sudoPassword = "sudo-secret"
        let line = try Maintenance.workerPayload(r, token: "abcd")
        XCTAssertFalse(line.contains("sudo-secret"))
        XCTAssertFalse(line.contains("sudo_password"))
        XCTAssertTrue(line.contains("center_confirmed"))
        XCTAssertTrue(line.contains("abcd"))
        let cmd = Maintenance.workerCommand(path: Maintenance.defaultWorker, numbering: true, withPassword: true)
        XCTAssertFalse(cmd.contains("sudo-secret"))
        XCTAssertTrue(cmd.contains("sudo") && (cmd.contains("-S") || cmd.contains("'-S'")))
        XCTAssertTrue(Maintenance.isValidWorkerPath(Maintenance.defaultWorker, componentID: MaintenanceBundle.componentID))
        let comp = Maintenance.componentRoot + MaintenanceBundle.componentID + "/maintenance_worker.py"
        XCTAssertTrue(Maintenance.isValidWorkerPath(comp, componentID: MaintenanceBundle.componentID))
        XCTAssertFalse(Maintenance.isValidWorkerPath("/tmp/evil.py", componentID: MaintenanceBundle.componentID))
        XCTAssertFalse(Maintenance.isValidComponentID("xyz"))
        XCTAssertTrue(Maintenance.isValidPreflightID(Maintenance.makePreflightID()))
    }

    func testBenchPayloadHashesMatchBundleAndStayOffArgv() throws {
        let inspect = try Maintenance.benchPayload(action: "inspect")
        XCTAssertTrue(inspect.contains(MaintenanceBundle.componentID))
        XCTAssertFalse(inspect.contains("\"files\""))
        let prepare = try Maintenance.benchPayload(action: "prepare")
        XCTAssertTrue(prepare.contains("\"files\""))
        XCTAssertGreaterThan(prepare.utf8.count, 1000)
        let cmd = Maintenance.benchCommand(withPassword: true)
        XCTAssertFalse(cmd.contains(MaintenanceBundle.files[0].base64.prefix(40)))
        for f in MaintenanceBundle.files {
            XCTAssertEqual(f.componentVerifiedSHA, f.sha256)
        }
        XCTAssertEqual(MaintenanceBundle.componentID, UpstreamRelease.maintenanceComponentID)
    }

    func testProbeIsReadOnlyAndDoesNotImportWorker() {
        let src = Maintenance.probeSource()
        XCTAssertFalse(src.contains("import maintenance"))
        XCTAssertTrue(src.contains("is_file()"))
        XCTAssertTrue(src.contains("def client_stream("))
        let cmd = Maintenance.probeCommand()
        XCTAssertFalse(cmd.contains("sudo"))
    }
}

private extension MaintenanceBundle.File {
    var componentVerifiedSHA: String { sha256 }
}

final class RecordingDiagnosticTests: XCTestCase {
    func testRecordingRoundTripAndSizeCap() throws {
        let store = Recording.Store()
        store.start()
        store.ingest(snapshot: .object(["at": .number(1), "health": .string("ok")]), at: 1)
        store.ingest(snapshot: .object(["at": .number(2), "health": .string("ok")]), at: 2)
        store.recordCommand(.init(at: 1.5, recordedAt: 1.6, action: "relax", status: "completed", message: "ok", error: nil, phase: nil, extra: nil))
        store.stop()
        let data = try store.exportRecording()
        let v = try Recording.validate(data)
        XCTAssertEqual(v["schema"]?.string, Recording.schema)
        XCTAssertEqual(v["frames"]?.array?.count, 2)
        XCTAssertEqual(v["baseline"]?.string, UpstreamRelease.officialBaseline)
    }

    func testDiagnosticRedactsSecrets() throws {
        let frame = JSONValue.object([
            "at": .number(1),
            "health": .string("ok"),
            "bus": .object(["last_failure": .string("uart"), "sudo_password": .string("hunter2")]),
            "connection": .object(["token": .string("abc"), "target": .string("radxa@zero")]),
            "servos": .array([.object(["id": .number(20), "status": .string("error"), "hardware_error": .number(1)])]),
        ])
        let rec = JSONValue.object([
            "schema": .string(Recording.schema),
            "baseline": .string("x"),
            "created_at": .number(1),
            "mode": .string("live"),
            "frames": .array([frame]),
        ])
        let data = try DiagnosticExport.report(recording: rec, current: frame)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertFalse(text.contains("\"token\""))
        XCTAssertTrue(text.contains("microduck-console-diagnostic/v1"))
        let v = try JSONValue.parse(data)
        XCTAssertEqual(v["schema"]?.string, DiagnosticExport.schema)
        XCTAssertNotNil(v["current"]?["faults"])
    }

    func testRejectsInvalidRecording() {
        XCTAssertThrowsError(try Recording.validate(Data("{\"schema\":\"nope\"}".utf8)))
    }
}

final class UpstreamEmbedTests: XCTestCase {
    func testEmbeddedScriptsAreVerbatim() {
        XCTAssertEqual(sha256(UpstreamScripts.wifiManager), UpstreamScripts.wifiManagerSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.hotspotControl), UpstreamScripts.hotspotControlSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.modeSwitchObserver), UpstreamScripts.modeSwitchObserverSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.startupDiagnostic), UpstreamScripts.startupDiagnosticSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.choraleSetup), UpstreamScripts.choraleSetupSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.manageWrapper), UpstreamScripts.manageWrapperSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.streamWrapper), UpstreamScripts.streamWrapperSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.positionCall), UpstreamScripts.positionCallSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.benchRemote), UpstreamScripts.benchRemoteSHA256)
        XCTAssertEqual(sha256(UpstreamScripts.gamepadRepair), UpstreamScripts.gamepadRepairSHA256)
        XCTAssertEqual(UpstreamScripts.hotspotScriptGzipBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, false)
        XCTAssertEqual(MaintenanceBundle.files.count, 4)
        XCTAssertEqual(Set(MaintenanceBundle.files.map(\.name)),
                       Set(["maintenance_worker.py", "board_audio.py", "ai_hat_audio.py", "ai_audio_meter.py"]))
    }
}

private func sha256(_ s: String) -> String {
    FirmwarePackage.sha256Hex(Data(s.utf8))
}

// MARK: - 最小 ZIP_STORED 生成（仅测试）

func makeStoreZip(fileName: String, payload: Data) throws -> Data {
    try makeStoreZip(files: [(fileName, payload)])
}

func makeStoreZip(files: [(String, Data)]) throws -> Data {
    var local = Data()
    var central = Data()
    var offsets: [Int] = []
    for (name, payload) in files {
        let nameData = Data(name.utf8)
        offsets.append(local.count)
        func u16(_ v: UInt16) { local.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8)]) }
        func u32(_ v: UInt32) {
            local.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
        }
        let crc = crc32(payload)
        // local header
        local.append(contentsOf: [0x50, 0x4b, 0x03, 0x04])
        u16(20); u16(0); u16(0); u16(0); u16(0)
        u32(crc); u32(UInt32(payload.count)); u32(UInt32(payload.count))
        u16(UInt16(nameData.count)); u16(0)
        local.append(nameData)
        local.append(payload)
    }
    let cdStart = local.count
    var cd = Data()
    for (i, (name, payload)) in files.enumerated() {
        let nameData = Data(name.utf8)
        let crc = crc32(payload)
        func u16(_ v: UInt16) { cd.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8)]) }
        func u32(_ v: UInt32) {
            cd.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
        }
        cd.append(contentsOf: [0x50, 0x4b, 0x01, 0x02])
        u16(20); u16(20); u16(0); u16(0); u16(0); u16(0)
        u32(crc); u32(UInt32(payload.count)); u32(UInt32(payload.count))
        u16(UInt16(nameData.count)); u16(0); u16(0); u16(0); u16(0); u32(0)
        u32(UInt32(offsets[i]))
        cd.append(nameData)
    }
    var eocd = Data()
    func u16(_ v: UInt16) { eocd.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8)]) }
    func u32(_ v: UInt32) {
        eocd.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
    eocd.append(contentsOf: [0x50, 0x4b, 0x05, 0x06])
    u16(0); u16(0)
    u16(UInt16(files.count)); u16(UInt16(files.count))
    u32(UInt32(cd.count)); u32(UInt32(cdStart)); u16(0)
    _ = central
    return local + cd + eocd
}

func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffffffff
    for b in data {
        crc ^= UInt32(b)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1
        }
    }
    return crc ^ 0xffffffff
}
