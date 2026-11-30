import Foundation

extension DuckSession {
    /// 在本次 SSH 会话上执行一次手柄修复事务（上游「执行一次，不自动重试或重启 Zero」）。
    ///
    /// - password: nil 时与上游未保存密码时一样用 `sudo -n`；需要密码会抛 `.passwordRequired`。
    /// - 超时：上游带进度的管理操作上限 240 s，再加 15 s 通道余量。超时只停止等待，
    ///   **不关闭远端进程**——板上脚本自带 120 s 事务上限，并在 finally 中恢复它暂停过的服务。
    public func runGamepadRepair(address rawAddress: String, operation: GamepadRepair.Operation, password: String?,
                                 timeout: Double = 255,
                                 onProgress: @escaping @Sendable (GamepadRepair.Progress) -> Void,
                                 onDetail: @escaping @Sendable (String) -> Void) async throws -> GamepadRepair.Receipt {
        guard let address = GamepadRepair.normalizeAddress(rawAddress) else { throw GamepadRepair.Failure.invalidAddress }
        if let password, !GamepadRepair.isValidSudoPassword(password) { throw GamepadRepair.Failure.invalidPassword }
        let command = GamepadRepair.remoteCommand(address: address, operation: operation, withPassword: password != nil)
        let exec: ExecChannel
        do {
            exec = try await ssh.openExec(command)
        } catch DuckSSHError.execRejected {
            throw GamepadRepair.Failure.failed("Zero 拒绝执行手柄修复命令")
        }
        emitLog("手柄修复：已提交「\(operation == .pair ? "首次／重新配对" : "连接／修复")」\(address.isEmpty ? "（自动识别手柄）" : address)")

        // stderr：逐行解析进度；非进度行作为详情（已隐藏密码）。
        let stderrTask = Task<String, Never> {
            var buffer = Data()
            var all = Data()
            for await chunk in exec.stderrStream {
                buffer.append(chunk)
                all.append(chunk)
                if all.count > 65536 { all = all.suffix(65536) }
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    if let p = GamepadRepair.parseProgress(line) {
                        var q = p
                        q.message = GamepadRepair.redact(p.message, password: password)
                        onProgress(q)
                    } else {
                        let t = GamepadRepair.redact(line, password: password).trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty { onDetail(t) }
                    }
                }
            }
            return String(decoding: all, as: UTF8.self)
        }
        let stdoutTask = Task<String, Never> {
            var all = Data()
            do { for try await chunk in exec.inbound { all.append(chunk); if all.count > 1_048_576 { break } } } catch {}
            return String(decoding: all, as: UTF8.self)
        }
        let finished = Task<(Int?, String, String), Never> {
            let out = await stdoutTask.value
            let err = await stderrTask.value
            let code = await exec.waitClosed()
            return (code, out, err)
        }

        do {
            try await exec.send(GamepadRepair.stdinFrame(password: password))
            try await exec.sendEOF()
        } catch {
            exec.close()
            throw GamepadRepair.Failure.failed("无法把认证帧写入远端：\(error)")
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
        guard let (code, out, err) = result else {
            emitLog("手柄修复：等待超时（未关闭远端事务，未重发）")
            throw GamepadRepair.Failure.timedOut
        }
        if let failure = GamepadRepair.classify(exitCode: code, stdout: GamepadRepair.redact(out, password: password),
                                                stderr: GamepadRepair.redact(err, password: password),
                                                usedPassword: password != nil) {
            emitLog("手柄修复：\(failure)")
            throw failure
        }
        guard let receipt = GamepadRepair.parseReceipt(out) else {
            throw GamepadRepair.Failure.badReceipt(String(GamepadRepair.redact(out, password: password).suffix(300)))
        }
        emitLog("手柄修复：\(receipt.completed ? "完成" : "未完成")；\(receipt.message)")
        return receipt
    }

    func emitLog(_ text: String) { emit.yield(.log(text)) }
}
