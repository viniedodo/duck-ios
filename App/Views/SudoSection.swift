import SwiftUI

struct SudoSection: View {
    @EnvironmentObject var model: AppModel
    @Binding var sudo: String
    var footer: String = "密码只经 SSH 标准输入交给 sudo，不会出现在命令行或日志里。默认只在本次运行记住；勾选后才写入钥匙串。留空时先尝试免密 sudo。"

    var body: some View {
        Section {
            if !model.hasSudoPassword {
                SecureField("Zero sudo 密码", text: $sudo)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Toggle("记住到本机钥匙串", isOn: $model.rememberSudoInKeychain)
            if model.hasSudoPassword {
                Button("清除已记住的 sudo 密码", role: .destructive) { model.forgetSudoPassword() }
            }
        } header: { Text("sudo 权限") } footer: { Text(footer) }
    }
}

struct RiskNote: View {
    let text: String
    var body: some View {
        Text("风险：\(text)").font(.caption).foregroundStyle(.orange)
    }
}

struct FeatureBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let m = model.featureMessage, !m.isEmpty {
            Text(m).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if model.featureBusy {
            HStack { ProgressView(); Text("正在等待实际回执…").font(.footnote) }
        }
    }
}
