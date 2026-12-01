import DuckCore
import Foundation
import SwiftUI

extension AppModel {
    enum FeatureJob: String {
        case wifi, hotspot, firmware, maintenance, switchMode, chorale, scale, pad, diagnostic, reconnect, stopService
    }

    func recordLiveFrame() {
        recorder.ingest(snapshot: liveSnapshot())
    }

    func startRecording() {
        recorder.start()
        recordingOn = true
        log("开始录制运动 / 状态流（最多 1200 帧，存在本机）")
    }

    func stopRecording() {
        recorder.stop()
        recordingOn = false
        log("停止录制，共 \(recorder.frameCount()) 帧")
    }

    func liveSnapshot() -> JSONValue {
        var o: [String: JSONValue] = ["at": .number(Date().timeIntervalSince1970), "version": .string(UpstreamRelease.consoleVersion)]
        if let h = health {
            o["health"] = .object([
                "healthy": h.healthy.map { .bool($0) } ?? .null,
                "reason": h.reason.map { .string($0) } ?? .null,
                "battery_volts": h.batteryVolts.map { .number($0) } ?? .null,
            ])
        }
        if let s = state {
            var st: [String: JSONValue] = [:]
            if let p = s.policy { st["policy"] = .string(p) }
            if let g = s.gravity { st["gravity"] = .array(g.map { .number($0) }) }
            if let q = s.imuQuat { st["imu"] = .object(["quat": .array(q.map { .number($0) })]) }
            o["state"] = .object(st)
            if let rp = s.rollPitchDeg {
                o["imu"] = .object(["roll_deg": .number(rp.roll), "pitch_deg": .number(rp.pitch)])
            }
        }
        if let b = bus {
            o["bus"] = .object([
                "mode": b.mode.map { .string($0) } ?? .null,
                "phase": b.phase.map { .string($0) } ?? .null,
            ])
        }
        if let t = tof {
            o["tof"] = .object(["seq": .number(Double(t.seq))])
        }
        return .object(o)
    }

    func exportRecordingData() -> Data? {
        try? recorder.exportRecording(mode: "live")
    }

    func exportDiagnosticData(startup: JSONValue? = nil) -> Data? {
        let rec = (try? recorder.exportRecording()).flatMap { try? JSONValue.parse($0) }
        return try? DiagnosticExport.report(recording: rec, current: liveSnapshot(), startup: startup)
    }

    func resolvedAndCheckSudo(entered: String?) -> String? {
        let typed = entered.flatMap { $0.isEmpty ? nil : $0 }
        if let typed, !ManageStdin.isValidSudoPassword(typed) {
            featureMessage = "Zero sudo 密码格式无效"
            return nil
        }
        return resolvedSudoPassword(entered: entered)
    }

    private func beginJob(_ job: FeatureJob) -> DuckSession? {
        guard let s = session, isConnected else {
            featureMessage = "请先连接 Zero"
            return nil
        }
        guard !featureBusy, !repair.running else {
            featureMessage = "已有操作正在执行，请等待回执"
            return nil
        }
        releasePad()
        featureBusy = true
        featureMessage = nil
        return s
    }

    private func endJob() {
        featureBusy = false
    }

    private func handleManageError(_ error: Error, typed: String?) {
        if let f = error as? ManageStdin.Failure {
            switch f {
            case .passwordRequired, .passwordIncorrect:
                if case .passwordIncorrect = f {
                    sudoPassword = nil
                    Keychain.delete(account: settings.sudoAccount)
                }
                featureMessage = f.description
            default:
                featureMessage = f.description
            }
        } else {
            featureMessage = String(describing: error)
        }
        log(featureMessage ?? "")
    }

    // MARK: Wi-Fi


    func loadWifi(enteredPassword: String?, scan: Bool) {
        guard let s = beginJob(.wifi) else { return }
        let typed = enteredPassword.flatMap { $0.isEmpty ? nil : $0 }
        let password = resolvedAndCheckSudo(entered: enteredPassword)
        wifiBusy = true
        Task {
            defer { self.endJob(); self.wifiBusy = false }
            do {
                let st = try await s.runWifi(.init(action: scan ? .scan : .status), password: password)
                if let typed { self.rememberSudo(typed) }
                self.wifiStatus = st
                self.log(scan ? "已扫描 Wi-Fi，\(st.networks.count) 个网络" : "已读取当前 Wi-Fi：\(st.connectedSSID ?? "未连接")")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func connectWifi(ssid: String, uuid: String, wifiPassword: String, enteredSudo: String?) {
        guard let s = beginJob(.wifi) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        let req = WifiManage.Request(action: .connect, ssid: ssid, uuid: uuid, password: wifiPassword,
                                     requestID: WifiManage.makeRequestID())
        wifiBusy = true
        Task {
            defer { self.endJob(); self.wifiBusy = false }
            do {
                let st = try await s.runWifi(req, password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.wifiStatus = st
                self.featureMessage = st.message ?? "已提交连接；若地址变化，请填写新 IP 重连。"
                self.log("Wi-Fi 连接请求已提交：\(ssid)")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func forgetWifi(uuid: String, enteredSudo: String?) {
        guard let s = beginJob(.wifi) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        wifiBusy = true
        Task {
            defer { self.endJob(); self.wifiBusy = false }
            do {
                let st = try await s.runWifi(.init(action: .forget, uuid: uuid, requestID: WifiManage.makeRequestID()), password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.wifiStatus = st
                self.featureMessage = st.message ?? "已取消保存所选 Wi-Fi"
                self.log("已请求取消保存 Wi-Fi")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func enableHotspot(enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认清除已保存的 Wi-Fi 并重新配网"; return }
        var cmd = ServiceOps.Command(action: "enable-hotspot")
        cmd.supported = true
        cmd.confirmed = true
        if (try? ServiceOps.validate(cmd)) == nil { featureMessage = "请先确认服务操作"; return }
        guard let s = beginJob(.hotspot) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob() }
            do {
                _ = try await s.runHotspot(password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = "热点切换任务已调度。网络将断开；请按说明连接 Microduck-kissqy 后重新填写 IP。"
                self.log("已提交开启热点（不会自动重试）")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    // MARK: 固件


    func prepareFirmware(zip: Data, name: String) {
        do {
            let (info, archive) = try FirmwarePackage.inspect(zip: zip, fileName: name)
            firmwareInfo = info
            preparedArchive = archive
            featureMessage = "本地固件已校验，与本版中控（v\(UpstreamRelease.consoleVersion) / \(UpstreamRelease.serviceBuild)）一致，共 \(info.bytes) 字节。"
            log("固件 ZIP 校验通过，SHA-256 \(info.sha256)")
        } catch {
            firmwareInfo = nil
            preparedArchive = nil
            featureMessage = String(describing: error)
        }
    }

    func flashFirmware(enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        guard let archive = preparedArchive else { featureMessage = "请先选择并校验本版固件 ZIP"; return }
        var cmd = ServiceOps.Command(action: "upgrade-service")
        cmd.supported = true
        cmd.firmware = FirmwarePackage.sha256Hex(archive)
        do { _ = try ServiceOps.validate(cmd) } catch { featureMessage = String(describing: error); return }
        guard let s = beginJob(.firmware) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        firmwareProgress = []
        Task {
            defer { self.endJob() }
            do {
                _ = try await s.runFirmwareUpgrade(archive: archive, password: sudo) { step, status, detail in
                    Task { @MainActor in
                        self.firmwareProgress.append((step, status, detail))
                        if status == "失败" || status == "成功" {
                            self.log("固件安装 / \(step)：\(status) · \(detail)")
                        }
                    }
                }
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = "固件安装已完成。运行状态见实时反馈。安装后不自动回 HOME。"
                self.log("固件安装成功回执已收到")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    // MARK: 模式 / 合唱 / 参数

    func switchMode(to target: String, enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        var cmd = ServiceOps.Command(action: "switch-mode")
        cmd.target = target
        cmd.supported = true
        do { _ = try ServiceOps.validate(cmd) } catch { featureMessage = String(describing: error); return }
        guard let s = beginJob(.switchMode) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob(); self.refreshCatalog() }
            do {
                let v = try await s.runSwitchMode(target: target, password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = v["message"]?.string ?? "模式切换已提交，请等待实时反馈。"
                self.log("服务模式切换：\(target)")
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func reconnectService(enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        guard let s = beginJob(.reconnect) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob(); self.refreshCatalog() }
            do {
                _ = try await s.runServiceHelper(args: ["reconnect"], password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = "已请求重启固件；服务启动结果见实时反馈。"
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func setPadSettings(mouth: Double, head: Double, enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        var cmd = ServiceOps.Command(action: "set-pad-settings")
        cmd.supported = true
        cmd.mouthPercent = mouth
        cmd.headRad = head
        do { _ = try ServiceOps.validate(cmd) } catch { featureMessage = String(describing: error); return }
        guard let s = beginJob(.pad) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob() }
            do {
                _ = try await s.runServiceHelper(args: ["pad-settings", String(mouth), String(head)], password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = "手柄幅度已提交。"
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func setActionScale(model: String, scale: Double, enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        var cmd = ServiceOps.Command(action: "set-action-scale")
        cmd.supported = true
        cmd.model = model
        cmd.scale = scale
        do { _ = try ServiceOps.validate(cmd) } catch { featureMessage = String(describing: error); return }
        guard let s = beginJob(.scale) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob(); self.refreshCatalog() }
            do {
                _ = try await s.runServiceHelper(args: ["action-scale", model, String(scale)], password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = "动作缩放已提交；固件将重启，请支撑机身并重新 HOME。"
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func prepareChorale(enteredSudo: String?, confirmed: Bool) {
        guard confirmed else { featureMessage = "请先确认服务操作"; return }
        var cmd = ServiceOps.Command(action: "chorale-prepare")
        cmd.supported = true
        do { _ = try ServiceOps.validate(cmd) } catch { featureMessage = String(describing: error); return }
        guard let s = beginJob(.chorale) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob(); self.refreshCatalog() }
            do {
                let v = try await s.runChoralePrepare(password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.featureMessage = v["message"]?.string ?? "合唱已启用。"
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func chorale(active: Bool) {
        guard let s = session, isConnected else { return }
        Task {
            do {
                _ = try await s.request("robot.chorale", .object(["active": .bool(active)]))
                self.log(active ? "已请求开始合唱" : "已请求停止合唱")
            } catch { self.featureMessage = String(describing: error) }
        }
    }

    func runDiagnostic(enteredSudo: String?, completion: @escaping (Data?) -> Void) {
        guard let s = beginJob(.diagnostic) else { completion(nil); return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob() }
            var startup: JSONValue?
            do {
                startup = try await s.runStartupDiagnostic(password: sudo)
                if let typed { self.rememberSudo(typed) }
            } catch {
                self.handleManageError(error, typed: typed)
            }
            let data = self.exportDiagnosticData(startup: startup)
            completion(data)
        }
    }

    // MARK: 维护进入 / 编号 / 测试


    var maintenanceActive: Bool { maintenanceState?["active"]?.bool == true && maintenanceState?["owned"]?.bool == true }

    func preflightEnter(mode: String, enteredSudo: String?) {
        guard let s = beginJob(.maintenance) else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        Task {
            defer { self.endJob() }
            do {
                let inspected = try await s.runBench(action: "inspect", password: sudo)
                if let typed { self.rememberSudo(typed) }
                self.preflight = inspected
                self.workerPath = inspected["worker_path"]?.string
                self.featureMessage = inspected["reason"]?.string ?? inspected["serial_reason"]?.string
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func enterMaintenance(mode: String, enteredSudo: String?, stopConfirmed: Bool) {
        guard let s = session, isConnected, !repair.running else { return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        releasePad()
        featureBusy = true
        featureMessage = stopConfirmed ? "正在停止总线并释放串口；请等待实际回执…" : "正在进入维护，请等待实际回执…"
        Task {
            defer { self.endJob() }
            do {
                let inspected = try await s.runBench(action: "inspect", password: sudo)
                if inspected["robotd_running"]?.bool == true && !stopConfirmed {
                    self.featureMessage = "机器人总线仍在运行，请先确认是否停止并进入"
                    self.preflight = inspected
                    return
                }
                if inspected["requires_component_install"]?.bool == true {
                    self.featureMessage = "正在准备编号 / 测试组件，不影响标定和模型；请等待实际回执…"
                    if inspected["robotd_running"]?.bool == true {
                        _ = try await s.runBench(action: "stop", password: sudo, stopConfirmed: true)
                    }
                    let prepared = try await s.runBench(action: "prepare", password: sudo)
                    guard let path = prepared["worker_path"]?.string,
                          Maintenance.isValidWorkerPath(path, componentID: MaintenanceBundle.componentID) else {
                        throw ManageStdin.Failure.badReceipt("维护组件回执程序路径无效，未执行任何维护程序")
                    }
                    self.workerPath = path
                } else if inspected["robotd_running"]?.bool == true {
                    _ = try await s.runBench(action: "stop", password: sudo, stopConfirmed: true)
                }
                let path = self.workerPath ?? inspected["worker_path"]?.string ?? Maintenance.defaultWorker
                guard Maintenance.isValidWorkerPath(path, componentID: inspected["component_id"]?.string ?? MaintenanceBundle.componentID)
                        || path == Maintenance.defaultWorker else {
                    throw ManageStdin.Failure.badReceipt("维护组件程序路径无效")
                }
                self.workerPath = path
                let token = Maintenance.makePreflightID() + Maintenance.makePreflightID() // 32 hex already; token is 64
                // 上游 begin 的 token 是 secrets.token_hex(32)（64 hex）。再拼一次得到 64。
                var req = Maintenance.Request(action: "begin")
                req.mode = mode
                let result = try await s.runMaintenanceWorker(req, token: token, password: sudo, workerPath: path)
                if result["active"]?.bool != true || result["owned"]?.bool != true || result["mode"]?.string != mode {
                    throw ManageStdin.Failure.badReceipt("没有确认维护会话成功建立，请检查实际状态")
                }
                if let typed { self.rememberSudo(typed) }
                self.maintenanceToken = result["session_id"]?.string ?? token
                self.maintenanceState = result
                self.featureMessage = "已进入\(mode == "numbering" ? "编号" : "板卡测试")维护会话。"
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func runMaintenance(_ request: Maintenance.Request, enteredSudo: String?) {
        guard let s = session, let path = workerPath ?? Optional(Maintenance.defaultWorker) else { return }
        guard maintenanceActive || request.action == "status" || request.action == "end" else {
            featureMessage = "请先进入编号或板卡测试维护会话"
            return
        }
        var req = request
        do { _ = try Maintenance.validate(req) } catch { featureMessage = String(describing: error); return }
        let typed = enteredSudo.flatMap { $0.isEmpty ? nil : $0 }
        let sudo = resolvedAndCheckSudo(entered: enteredSudo)
        featureBusy = true
        Task {
            defer { self.endJob() }
            do {
                let result = try await s.runMaintenanceWorker(req, token: self.maintenanceToken, password: sudo, workerPath: path)
                if let typed { self.rememberSudo(typed) }
                self.maintenanceState = result
                if let devs = result["devices"]?.array { self.scanDevices = devs }
                if req.action == "end" {
                    self.maintenanceToken = nil
                    self.featureMessage = "维护已结束，串口已释放；机器人服务保持停止。"
                }
            } catch { self.handleManageError(error, typed: typed) }
        }
    }

    func sendBusCommand(_ command: ServiceOps.Command) {
        guard let s = session, isConnected else { return }
        do {
            let params = try ServiceOps.busCommandParams(command)
            featureBusy = true
            Task {
                defer { self.endJob() }
                do {
                    _ = try await s.request(ServiceOps.rpcMethod(command.action), params, timeout: command.action == "center" ? 150 : 20)
                    self.log("\(ServiceOps.actionLabels[command.action] ?? command.action) 已提交，以服务回执为准")
                } catch {
                    self.featureMessage = String(describing: error)
                }
            }
        } catch {
            featureMessage = String(describing: error)
        }
    }
}
