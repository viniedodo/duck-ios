import Foundation
import NIOConcurrencyHelpers

/// 一次 SSH 管理调用的结果（stdout / stderr 已按需隐藏密码）。
public struct ManageResult: Sendable {
    public var exitCode: Int?
    public var stdout: String
    public var stderr: String
    public var json: JSONValue? { ManageStdin.lastJSONObject(stdout) }
}

extension DuckSession {
    /// 上游 `_manage`：`sudo -S/-n -- python3 -u -c WRAPPER <inner>`，业务输入经 framed_input。
    /// 超时只停止等待，不关闭远端进程（与手柄修复相同）。
    public func runPrivileged(inner: [String], payload: String = "", password: String?,
                              wrapper: String = UpstreamScripts.manageWrapper,
                              timeout: Double = ManageStdin.defaultTimeout,
                              secrets: [String] = [],
                              onOutput: (@Sendable (String) -> Void)? = nil) async throws -> ManageResult {
        if let password, !ManageStdin.isValidSudoPassword(password) { throw ManageStdin.Failure.invalidPassword }
        let hidden = secrets + (password.map { [$0] } ?? [])
        let command = ManageStdin.privilegedCommand(inner: inner, withPassword: password != nil, wrapper: wrapper)
        return try await runExec(command: command, stdin: try ManageStdin.framedInput(payload: payload, password: password),
                                 timeout: timeout, secrets: hidden, usedPassword: password != nil, onOutput: onOutput)
    }

    /// 不提权的 SSH 命令（固件上传 / 解压）。stdin 为原始字节，不套包装器。
    public func runUnprivileged(argv: [String], stdin: Data = Data(),
                                timeout: Double = ManageStdin.defaultTimeout,
                                secrets: [String] = [],
                                onOutput: (@Sendable (String) -> Void)? = nil) async throws -> ManageResult {
        let command = argv.map(RemoteCommands.shellQuote).joined(separator: " ")
        return try await runExec(command: command, stdin: stdin, timeout: timeout, secrets: secrets,
                                 usedPassword: false, classifySudo: false, onOutput: onOutput)
    }

    func runExec(command: String, stdin: Data, timeout: Double, secrets: [String],
                 usedPassword: Bool, classifySudo: Bool = true,
                 onOutput: (@Sendable (String) -> Void)?) async throws -> ManageResult {
        let exec: ExecChannel
        do { exec = try await ssh.openExec(command) } catch DuckSSHError.execRejected { throw ManageStdin.Failure.rejected }
        let stderrTask = Task<String, Never> {
            var buffer = Data()
            var all = Data()
            for await chunk in exec.stderrStream {
                buffer.append(chunk)
                all.append(chunk)
                if all.count > 1_048_576 { all = all.suffix(1_048_576) }
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    let t = ManageStdin.redact(line, secrets: secrets).trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { onOutput?(t) }
                }
            }
            return String(decoding: all, as: UTF8.self)
        }
        let stdoutTask = Task<String, Never> {
            var all = Data()
            var buffer = Data()
            do {
                for try await chunk in exec.inbound {
                    all.append(chunk)
                    buffer.append(chunk)
                    if all.count > 4_194_304 { break }
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                        buffer.removeSubrange(buffer.startIndex...nl)
                        let t = ManageStdin.redact(line, secrets: secrets).trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty { onOutput?(t) }
                    }
                }
            } catch {}
            return String(decoding: all, as: UTF8.self)
        }
        let finished = Task<(Int?, String, String), Never> {
            let out = await stdoutTask.value
            let err = await stderrTask.value
            let code = await exec.waitClosed()
            return (code, out, err)
        }
        do {
            var offset = 0
            let chunk = 65536
            while offset < stdin.count {
                let end = min(offset + chunk, stdin.count)
                try await exec.send(stdin.subdata(in: offset..<end))
                offset = end
            }
            try await exec.sendEOF()
        } catch {
            exec.close()
            throw ManageStdin.Failure.failed("无法写入远端 stdin：\(error)")
        }
        let result: (Int?, String, String)? = await withTaskGroup(of: (Int?, String, String)?.self) { group in
            group.addTask { await finished.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let (code, out, err) = result else { throw ManageStdin.Failure.timedOut }
        let cleanOut = ManageStdin.redact(out, secrets: secrets)
        let cleanErr = ManageStdin.redact(err, secrets: secrets)
        if classifySudo, let failure = ManageStdin.classify(exitCode: code, stdout: cleanOut, stderr: cleanErr, usedPassword: usedPassword) {
            throw failure
        }
        if !classifySudo, let code, code != 0 {
            let detail = cleanErr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ManageStdin.Failure.failed(detail.isEmpty ? String(cleanOut.suffix(2400)) : String(detail.suffix(2400)))
        }
        return ManageResult(exitCode: code, stdout: cleanOut, stderr: cleanErr)
    }

    // MARK: Wi-Fi

    public func runWifi(_ request: WifiManage.Request, password: String?) async throws -> WifiManage.Status {
        let payload = try WifiManage.zeroPayload(request)
        let secrets = [password, request.password].compactMap { $0 }
        let result = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.wifiManager],
                                             payload: payload, password: password, secrets: secrets, onOutput: { _ in })
        guard let status = WifiManage.parseReceipt(result.stdout) else {
            throw ManageStdin.Failure.badReceipt("Wi-Fi 操作没有返回有效回执，请检查 SSH 连接")
        }
        if !status.accepted {
            throw ManageStdin.Failure.failed(status.error ?? status.message ?? "Wi-Fi 操作未完成")
        }
        return status
    }

    // MARK: 热点 / 合唱 / 模式 / 诊断 / service.sh

    public func runHotspot(password: String?) async throws -> JSONValue {
        let r = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.hotspotControl,
                                                UpstreamScripts.hotspotScriptGzipBase64],
                                        password: password, timeout: ManageStdin.progressTimeout)
        guard let v = r.json, v["accepted"]?.bool == true, v["queued"]?.bool == true else {
            throw ManageStdin.Failure.badReceipt("未确认热点切换任务已调度；请先检查实际热点状态，未自动重试")
        }
        return v
    }

    public func runChoralePrepare(password: String?, socket: String = "/run/robotd.sock") async throws -> JSONValue {
        let r = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.choraleSetup, socket],
                                        password: password, timeout: ManageStdin.progressTimeout)
        guard let v = r.json, v["accepted"]?.bool == true else {
            throw ManageStdin.Failure.badReceipt(r.stdout.isEmpty ? r.stderr : r.stdout)
        }
        return v
    }

    public func runSwitchMode(target: String, password: String?,
                              onOutput: (@Sendable (String) -> Void)? = nil) async throws -> JSONValue {
        let box = NIOLockedValueBox<JSONValue?>(nil)
        let r = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.modeSwitchObserver, target],
                                        password: password, timeout: 135, onOutput: { line in
            if let v = try? JSONValue.parse(Data(line.utf8)), let ans = v["mode_switch_result"], ans.object != nil {
                box.withLockedValue { $0 = ans }
            }
            onOutput?(line)
        })
        var receipt = box.withLockedValue { $0 }
        if receipt == nil { receipt = r.json?["mode_switch_result"] ?? r.json }
        guard let v = receipt, v["mode"]?.string == target, v["service_running"]?.bool == true,
              let pid = v["pid"]?.int, pid > 0, v["startup_pending"]?.bool != nil else {
            throw ManageStdin.Failure.badReceipt("服务模式回执无效，请检查实际状态；未自动重试")
        }
        return v
    }

    public func runStartupDiagnostic(password: String?) async throws -> JSONValue {
        let r = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.startupDiagnostic],
                                        password: password)
        guard let v = r.json, v["diagnostic"] != nil else {
            throw ManageStdin.Failure.badReceipt("启动诊断没有返回有效 JSON")
        }
        return v
    }

    public func runServiceHelper(args: [String], password: String?) async throws -> ManageResult {
        try await runPrivileged(inner: ["/bin/bash", "/opt/robot/feetech-ft5-r5/service.sh"] + args,
                                password: password, timeout: ManageStdin.progressTimeout)
    }

    // MARK: 维护组件与 worker

    public func runBench(action: String, password: String?, stopConfirmed: Bool = false,
                         token: String? = nil) async throws -> JSONValue {
        let payload = try Maintenance.benchPayload(action: action, stopConfirmed: stopConfirmed, token: token)
        let r = try await runPrivileged(inner: ["python3", "-u", "-c", UpstreamScripts.benchRemote],
                                        payload: payload, password: password, timeout: 90)
        guard let v = r.json else { throw ManageStdin.Failure.badReceipt("维护管理回执无效") }
        if let err = v["error"]?.string, !err.isEmpty { throw ManageStdin.Failure.failed(err) }
        return v
    }

    public func runMaintenanceWorker(_ request: Maintenance.Request, token: String?, password: String?,
                                     workerPath: String) async throws -> JSONValue {
        let numbering = request.action == "begin" && request.mode == "numbering"
            || ["scan", "scan-stop", "write", "center-calibrate", "verify-chain", "status", "end"].contains(request.action)
            && request.mode != "hardware-test"
        // 上游：只要当前缓存 mode==numbering 或 begin+numbering 就走 POSITION_CALL_SOURCE。
        let usePosition = request.mode == "numbering" || numbering
        let payload = try Maintenance.workerPayload(request, token: token)
        let inner: [String] = usePosition
            ? ["python3", "-u", "-c", UpstreamScripts.positionCall, workerPath]
            : ["python3", "-u", workerPath]
        let r = try await runPrivileged(inner: inner, payload: payload, password: password, timeout: 90)
        guard let v = r.json else { throw ManageStdin.Failure.badReceipt("维护回执不是有效对象") }
        if let err = v["error"]?.string, !err.isEmpty { throw ManageStdin.Failure.failed(err) }
        return v
    }

    public func runWorkerProbe(path: String = Maintenance.defaultWorker) async throws -> (installed: Bool, stream: Bool) {
        let r = try await runUnprivileged(argv: ["python3", "-c", Maintenance.probeSource(workerPath: path)], stdin: Data())
        guard let v = r.json, let installed = v["maintenance_installed"]?.bool else {
            throw ManageStdin.Failure.badReceipt("无法确认 ZERO 维护模块状态，请检查 SSH 连接")
        }
        return (installed, v["maintenance_stream"]?.bool == true)
    }

    // MARK: 固件升级（与 ServiceTransport.upgrade 的远程路径逐步对应）

    public func runFirmwareUpgrade(archive: Data, password: String?,
                                   onProgress: @escaping @Sendable (_ step: String, _ status: String, _ detail: String) -> Void) async throws -> JSONValue {
        // 1. mktemp（不提权）
        onProgress("创建暂存目录", "开始", "在 Zero 创建本次安装的独立随机目录")
        let mk = try await runUnprivileged(argv: ["mktemp", "-d", "/tmp/microduck-upgrade-XXXXXXXXXXXX"])
        let directory = mk.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FirmwarePackage.isValidStagingDirectory(directory) else {
            onProgress("创建暂存目录", "失败", "无法建立服务更新暂存目录：Zero 返回的路径无效")
            throw ManageStdin.Failure.badReceipt("无法建立服务更新暂存目录：Zero 返回的路径无效")
        }
        onProgress("创建暂存目录", "成功", "在 Zero 创建本次安装的独立随机目录")
        defer {
            Task { try? await self.runPrivileged(inner: ["/bin/rm", "-rf", "--", directory], password: password, timeout: 60) }
        }
        let remote = directory + "/package.tar.gz"
        guard FirmwarePackage.isValidStagingArchive(remote) else {
            throw ManageStdin.Failure.failed("暂存路径无效")
        }
        // 2. 上传（不提权，原始字节，接收端脚本与上游一字不差）
        onProgress("上传固件", "开始", "正在向 Zero 传输固件")
        let up = try await runUnprivileged(
            argv: ["python3", "-c", FirmwarePackage.uploadReceiver, remote, String(archive.count)],
            stdin: archive,
            timeout: 135
        )
        guard let reply = up.json, reply["bytes"]?.int == archive.count,
              reply["sha256"]?.string == FirmwarePackage.sha256Hex(archive) else {
            onProgress("校验上传", "失败", "暂存文件校验不一致")
            throw ManageStdin.Failure.failed("固件传输或上传校验失败：暂存文件校验不一致")
        }
        onProgress("上传固件", "成功", "Zero 已完整写入固件文件")
        onProgress("校验上传", "成功", "Zero 文件字节数与本机 SHA256 一致")
        // 3. 解压（不提权）
        onProgress("解压固件", "开始", "在 Zero 解压已通过上传校验的固件包")
        _ = try await runUnprivileged(argv: ["tar", "-xzf", remote, "-C", directory])
        onProgress("解压固件", "成功", "固件包已解压")
        // 4. 安装（提权，service.sh reset-models）
        onProgress("执行安装脚本", "开始", "在 Zero 执行 service.sh reset-models")
        let inst = try await runPrivileged(
            inner: ["/bin/bash", directory + "/Microduck-Robotd-FT6-R17/service.sh", "reset-models"],
            password: password,
            timeout: 255,
            onOutput: { line in
                if let ev = FirmwarePackage.parseInstallLine(line) {
                    onProgress(ev.step, ev.status, ev.detail)
                }
            }
        )
        guard let answer = inst.json, answer["upgrade_installed"]?.bool == true else {
            onProgress("执行安装脚本", "失败", "固件安装未返回成功回执；未重新连接 robotd 数据通道")
            throw ManageStdin.Failure.badReceipt("固件安装未返回成功回执；未重新连接 robotd 数据通道")
        }
        onProgress("执行安装脚本", "成功", "安装脚本返回成功回执")
        return answer
    }
}
