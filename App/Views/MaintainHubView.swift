import DuckCore
import SwiftUI

/// 「维护」页：网页中控里尚未单独成页、但需要 sudo / 确认的功能入口。
struct MaintainHubView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("连接与网络") {
                    NavigationLink("Wi-Fi 与热点") { WifiView() }
                    Text("先显示当前连接，再扫描、连接或忘记网络。开热点会清除已保存的 Wi-Fi。").font(.caption).foregroundStyle(.secondary)
                }
                Section("危险操作（会改板子或舵机）") {
                    NavigationLink("舵机编号 / 中位校准") { NumberingView() }
                    NavigationLink("板卡测试（IMU / 麦克风 / 鸭叫）") { HardwareTestView() }
                    NavigationLink("关节标定（commissioning）") { CalibrationView() }
                    NavigationLink("固件升级") { FirmwareView() }
                    RiskNote(text: "编号和中位会写 EEPROM；升级失败可能无法开机；改 Wi-Fi 可能断线。")
                }
                Section("服务参数") {
                    NavigationLink("模式、合唱、幅度与缩放") { AdvancedServiceView() }
                    NavigationLink("录制、回放与诊断导出") { RecordingView() }
                }
                Section("未做成原生界面的功能") {
                    Text("3D 鸭子视图：网格是 CC BY-SA-NC，许可允许非商用再分发，但格式是自定义的 11 MB duck-visual.bin（不是 glTF / USDZ）。原生 SceneKit 加载器无法在 Linux 编译或目视验证，因此本版不打包，避免只增大 ipa 却无法确认画面。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("豆包语音 / 视觉：网页中控把电脑当麦克风和扬声器，协议在 ai_doubao.py。手机本来也可以当音频端，但完整实时语音需要 AVAudioEngine，无法在本仓库的 Linux 环境里如实测试。本版不把 API 密钥写进源码或日志；请继续用电脑中控或已安装在鸭子上的独立语音服务。密钥若将来接入，只进钥匙串。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.recordingOn {
                    Label("正在录制 \(model.recorder.frameCount()) 帧", systemImage: "record.circle")
                        .foregroundStyle(.red)
                }
                FeatureBanner()
            }
            .navigationTitle("维护")
        }
    }
}
