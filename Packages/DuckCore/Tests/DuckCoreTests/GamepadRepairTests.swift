import Crypto
@testable import DuckCore
import Foundation
import XCTest

final class GamepadRepairTests: XCTestCase {
    private func sha(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 嵌入的上游脚本与 V315 原文件逐字节一致（V315 gamepad_repair.py sha256 1624a587…792d）。
    func testEmbeddedUpstreamScriptsAreVerbatim() {
        XCTAssertEqual(sha(UpstreamScripts.gamepadRepair), "1624a5870086d2c859e75402b19921c3056f3418cea288fe76ca30488290792d")
        XCTAssertEqual(sha(UpstreamScripts.gamepadRepair), UpstreamScripts.gamepadRepairSHA256)
        XCTAssertEqual(sha(UpstreamScripts.manageWrapper), UpstreamScripts.manageWrapperSHA256)
        XCTAssertTrue(UpstreamScripts.gamepadRepair.hasPrefix("\"\"\"One explicit GameSir recovery transaction"))
        XCTAssertTrue(UpstreamScripts.gamepadRepair.hasSuffix("print(json.dumps(result, ensure_ascii=False), flush=True)\n"))
    }

    func testAddressNormalization() {
        XCTAssertEqual(GamepadRepair.normalizeAddress(""), "")
        XCTAssertEqual(GamepadRepair.normalizeAddress("  "), "")
        XCTAssertEqual(GamepadRepair.normalizeAddress(" 53:81:7f:20:ae:ab "), "53:81:7F:20:AE:AB")
        XCTAssertNil(GamepadRepair.normalizeAddress("53:81:7F:20:AE"))
        XCTAssertNil(GamepadRepair.normalizeAddress("53-81-7F-20-AE-AB"))
        XCTAssertNil(GamepadRepair.normalizeAddress("53:81:7F:20:AE:AG"))
        XCTAssertNil(GamepadRepair.normalizeAddress("53:81:7F:20:AE:AB'; reboot"))
    }

    func testPasswordValidationMatchesFramedInput() {
        XCTAssertTrue(GamepadRepair.isValidSudoPassword("radxa"))
        XCTAssertFalse(GamepadRepair.isValidSudoPassword(""))
        XCTAssertFalse(GamepadRepair.isValidSudoPassword("a\nb"))
        XCTAssertFalse(GamepadRepair.isValidSudoPassword("a\rb"))
        XCTAssertFalse(GamepadRepair.isValidSudoPassword("a\0b"))
        XCTAssertFalse(GamepadRepair.isValidSudoPassword(String(repeating: "x", count: 257)))
        XCTAssertTrue(GamepadRepair.isValidSudoPassword(String(repeating: "x", count: 256)))
    }

    func testStdinFrameMatchesUpstream() {
        // framed_input("", "pw") == "pw\n" + MAGIC + "0\n"
        XCTAssertEqual(GamepadRepair.stdinFrame(password: "pw"), Data("pw\n\u{0}MICRODUCK-MANAGE-STDIN-V1\u{0}0\n".utf8))
        XCTAssertEqual(GamepadRepair.stdinFrame(password: nil), Data("\u{0}MICRODUCK-MANAGE-STDIN-V1\u{0}0\n".utf8))
    }

    /// 让真实的 /bin/sh 解析命令行：argv 必须与上游 _manage 拼出的完全一致，且不含密码。
    func testRemoteCommandArgvAndNoSecret() throws {
        let cmd = GamepadRepair.remoteCommand(address: "53:81:7F:20:AE:AB", operation: .pair, withPassword: true)
        XCTAssertFalse(cmd.contains("hunter2"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 用 eval 让 sh 按 sshd 的方式解析整条命令，再逐个打印参数。
        p.arguments = ["-c", "show() { for a in \"$@\"; do printf '%s\\0' \"$a\"; done; }; eval \"show $CMD\""]
        p.environment = ["CMD": cmd, "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var parts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.last == "" { parts.removeLast() }
        XCTAssertEqual(parts, ["sudo", "-S", "-p", "", "--", "python3", "-u", "-c", UpstreamScripts.manageWrapper,
                               "python3", "-u", "-c", UpstreamScripts.gamepadRepair,
                               "{\"address\": \"53:81:7F:20:AE:AB\", \"operation\": \"pair\"}"])
        let n = GamepadRepair.remoteCommand(address: "", operation: .repair, withPassword: false)
        XCTAssertTrue(n.hasPrefix("'sudo' '-n' '--' 'python3'"))
        XCTAssertTrue(n.hasSuffix("'{\"address\": \"\", \"operation\": \"repair\"}'"))
    }

    /// 用上游原样的 WRAPPER_SOURCE 验证认证帧：sudo 没吃掉的密码行会被丢弃，业务 stdin 为空。
    func testFrameAcceptedByUpstreamWrapper() throws {
        for pw in ["s3cret pw", nil] as [String?] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", "-u", "-c", UpstreamScripts.manageWrapper,
                           "python3", "-c", "import sys; d=sys.stdin.read(); print('EMPTY' if d=='' else 'LEAK:'+repr(d))"]
            let inp = Pipe(), out = Pipe()
            p.standardInput = inp
            p.standardOutput = out
            try p.run()
            inp.fileHandleForWriting.write(GamepadRepair.stdinFrame(password: pw))
            try inp.fileHandleForWriting.close()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), "EMPTY")
        }
    }

    func testProgressParsing() {
        let line = #"{"pad_repair_progress": {"phase": "relaxing", "status": "waiting", "message": "先停止运动并卸力；完成后不会自动 HOME。"}}"#
        let p = GamepadRepair.parseProgress(line)
        XCTAssertEqual(p?.phase, "relaxing")
        XCTAssertEqual(p?.status, "waiting")
        XCTAssertEqual(p?.title, "停止并松开")
        let e = #"{"pad_repair_progress": {"phase": "padd", "status": "failed", "message": "x", "evidence": {"address": "53:81:7F:20:AE:AB", "bluetooth_connected": true, "physical": true, "virtual": true, "bridge_active": true, "padd_active": true, "padd_open": false}}}"#
        let q = GamepadRepair.parseProgress(e)
        XCTAssertEqual(q?.title, "padd 接入")
        XCTAssertEqual(q?.evidence?.paddOpen, false)
        XCTAssertEqual(q?.evidence?.bluetoothConnected, true)
        XCTAssertNil(GamepadRepair.parseProgress("Traceback (most recent call last):"))
        XCTAssertNil(GamepadRepair.parseProgress(#"{"other": 1}"#))
        XCTAssertEqual(GamepadRepair.parseProgress(#"{"pad_repair_progress": {"phase": "zzz"}}"#)?.title, "操作结果")
    }

    func testReceiptParsing() {
        let ok = #"{"status": "completed", "operation": "repair", "address": "53:81:7F:20:AE:AB", "message": "手柄连接正常；未停止服务、卸力或改动配对。", "warnings": [], "phase": "ready", "physical": true, "virtual": true, "bridge_active": true, "padd_active": true, "padd_open": true, "bluetooth_connected": true}"#
        let r = GamepadRepair.parseReceipt(ok + "\n")
        XCTAssertEqual(r?.completed, true)
        XCTAssertEqual(r?.phase, "ready")
        XCTAssertEqual(r?.evidence.paddOpen, true)
        let bad = #"{"status": "error", "phase": "missing_service", "message": "未安装服务：padd.service"}"#
        XCTAssertEqual(GamepadRepair.parseReceipt(bad)?.completed, false)
        XCTAssertEqual(GamepadRepair.parseReceipt(bad)?.phase, "missing_service")
        XCTAssertNil(GamepadRepair.parseReceipt("not json"))
        XCTAssertNil(GamepadRepair.parseReceipt(""))
    }

    func testSudoFailureClassification() {
        XCTAssertNil(GamepadRepair.classify(exitCode: 0, stdout: "{}", stderr: "", usedPassword: false))
        XCTAssertEqual(GamepadRepair.classify(exitCode: 1, stdout: "", stderr: "sudo: a password is required", usedPassword: false), .passwordRequired)
        XCTAssertEqual(GamepadRepair.classify(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required to read the password", usedPassword: false), .passwordRequired)
        XCTAssertEqual(GamepadRepair.classify(exitCode: 1, stdout: "", stderr: "Sorry, try again.\nsudo: 1 incorrect password attempt", usedPassword: true), .passwordIncorrect)
        XCTAssertEqual(GamepadRepair.classify(exitCode: 125, stdout: "", stderr: "管理输入帧无效或无法执行，命令未重发", usedPassword: true), .failed("管理输入帧无效或无法执行，命令未重发"))
    }

    func testRedaction() {
        XCTAssertEqual(GamepadRepair.redact("pw=hunter2 \u{1b}[31mred\u{1b}[0m", password: "hunter2"), "pw=[已隐藏] red")
        XCTAssertEqual(GamepadRepair.redact("abc", password: nil), "abc")
    }
}
