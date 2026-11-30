import DuckCore
import SwiftUI

struct ControlView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirm: DangerousAction?
    @State private var mouth: Double = 0
    @State private var showRepair = false

    /// robotd `robot.sound` 支持的 tag（duck-ipc-proto / agent.py）。
    private struct Sound: Identifiable { let id: String; let label: String }
    private let sounds: [Sound] = [
        Sound(id: "greet", label: "打招呼"), Sound(id: "inquire", label: "疑问"), Sound(id: "chirp", label: "啾啾"),
        Sound(id: "coo", label: "咕咕"), Sound(id: "peck", label: "啄"), Sound(id: "wheee", label: "欢呼"),
        Sound(id: "alarm", label: "警报"),
    ]

    var body: some View {
        NavigationStack {
            Group {
                if model.isConnected { content } else { NotConnectedHint() }
            }
            .navigationTitle("控制")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("手柄连接修复") { showRepair = true }.disabled(!model.isConnected)
                }
            }
        }
        .sheet(isPresented: $showRepair) { GamepadRepairView() }
        .onDisappear { model.releasePad() }
        .confirmationDialog(confirm?.title ?? "", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), titleVisibility: .visible, presenting: confirm) { action in
            Button("确认执行", role: .destructive) { model.perform(action) }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.warning)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let why = model.motionInputBlockedReason {
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                }
                if let b = model.busyAction {
                    HStack { ProgressView(); Text(b).font(.footnote) }
                }

                Picker("模式", selection: Binding(get: { model.padMode }, set: { model.setPadMode($0) })) {
                    ForEach(PadMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 18) {
                    JoystickView(title: leftTitle) { model.updatePad(left: $0) }
                    JoystickView(title: rightTitle) { model.updatePad(right: $0) }
                }
                .frame(maxHeight: 220)
                .disabled(model.motionInputBlockedReason != nil)

                VStack(alignment: .leading) {
                    Text("嘴巴 \(Int(mouth * 100))%（松手闭合）").font(.footnote)
                    Slider(value: $mouth, in: 0...1, onEditingChanged: { editing in
                        if !editing { mouth = 0; model.updatePad(mouth: 0) }
                    })
                    .onChange(of: mouth) { model.updatePad(mouth: $0) }
                }
                .disabled(model.motionInputBlockedReason != nil)

                GroupBox("上力 / 策略") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 10) {
                        dangerButton(.start, "Start（HOME/策略）", "play.circle")
                        dangerButton(.initHome, "上力回 HOME", "figure.stand")
                        dangerButton(.enableOff, "关闭策略", "pause.circle")
                        dangerButton(.relax, "卸力", "arrow.down.circle")
                        dangerButton(.shutdown, "坐下并关机", "power")
                    }
                }

                GroupBox("技能 · robot.do") {
                    let names = model.skills?.allNames ?? []
                    if names.isEmpty {
                        Text("robotd 未返回技能列表").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], spacing: 8) {
                            ForEach(names, id: \.self) { n in
                                Button(n) { model.doSkill(n) }.buttonStyle(.bordered)
                            }
                        }
                        .disabled(model.motionInputBlockedReason != nil)
                    }
                    if !model.bindings.isEmpty {
                        Divider()
                        ForEach(model.bindings) { b in
                            KV(k: "手柄 \(b.button)", v: b.skill + (b.error.map { "（\($0)）" } ?? ""))
                                .font(.caption)
                        }
                    }
                }

                GroupBox("声音 · robot.sound") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))], spacing: 8) {
                        ForEach(sounds) { s in
                            Button(s.label) { model.playSound(s.id) }.buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding()
        }
    }

    private var leftTitle: String {
        switch model.padMode {
        case .drive: return "前后 / 横移"
        case .head: return "头俯仰 / 偏航"
        case .body: return "高度"
        }
    }

    private var rightTitle: String {
        switch model.padMode {
        case .drive: return "转向"
        case .head: return "颈俯仰 / 侧倾"
        case .body: return "俯仰 / 侧倾"
        }
    }

    private func dangerButton(_ a: DangerousAction, _ label: String, _ icon: String) -> some View {
        Button { confirm = a } label: {
            Label(label, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(a == .start || a == .initHome ? Color.blue : Color.red)
        .disabled(model.busyAction != nil)
    }
}
