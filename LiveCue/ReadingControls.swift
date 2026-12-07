import SwiftUI
import CueCore

struct ListeningDock: View {
    @ObservedObject var speech: SpeechListener
    var toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    private var compact: Bool { verticalSize == .compact }
    private let profile: [CGFloat] = [0.24, 0.46, 0.72, 0.50, 1, 0.68, 0.38, 0.85, 0.56, 0.32, 0.64]

    var body: some View {
        VStack(spacing: 10) {
            if let message = speech.message {
                HStack(alignment: .top) {
                    Text(verbatim: message).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { speech.clearMessage() } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭麦克风提示")
                }.foregroundStyle(.secondary).padding(.horizontal, 22)
            }
            HStack(spacing: 22) {
                meter.flipsForRightToLeftLayoutDirection(false)
                Button(action: toggle) {
                    ZStack {
                        Circle().fill(CueTheme.accent.opacity(0.08)).frame(width: compact ? 56 : 86, height: compact ? 56 : 86)
                            .scaleEffect(speech.isListening && !reduceMotion ? 1 + CGFloat(speech.level) * 0.06 : 1)
                        Circle().fill(CueTheme.accent).frame(width: compact ? 48 : 70, height: compact ? 48 : 70)
                        if speech.isStarting {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: speech.isListening ? "pause.fill" : "mic.fill")
                                .font(.system(size: 27, weight: .semibold)).foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speech.isStarting ? "取消启动收听" : (speech.isListening ? "暂停收听" : "开始收听"))
                meter.scaleEffect(x: -1, y: 1)
            }
            if !compact {
                Text(speech.isStarting ? "正在连接麦克风" : (speech.isListening ? "正在收听 · 跟着你的节奏" : "轻点麦克风，开始跟读"))
                    .font(.subheadline.weight(.medium))
                Text("原文直出  ·  提前备好下一段")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 10).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(CueTheme.background)
    }

    private var meter: some View {
        HStack(spacing: 4) {
            ForEach(profile.indices, id: \.self) { index in
                Capsule().fill(CueTheme.accent.opacity(speech.isListening ? 0.55 : 0.15))
                    .frame(width: 3, height: reduceMotion ? 5 : 5 + 27 * profile[index] * CGFloat(speech.level))
            }
        }
        .frame(height: 34)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: speech.level)
        .accessibilityHidden(true)
    }
}

struct ReadingSettings: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmServer = false

    var body: some View {
        NavigationStack {
            Form {
                Section("阅读") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack { Text("字号"); Spacer(); Text("\(Int(model.fontSize))").monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: $model.fontSize, in: 22...56, step: 1).accessibilityLabel("提词字号")
                        Text("把下一句话，稳稳接住。")
                            .font(.system(size: model.fontSize)).lineLimit(3)
                    }.padding(.vertical, 6)
                    Picker("每批话术", selection: $model.batchSize) {
                        ForEach(3...5, id: \.self) { Text("\($0) 段").tag($0) }
                    }
                }
                Section {
                    Toggle("允许 Apple 在线识别", isOn: Binding(get: { model.allowServerRecognition }, set: { enabled in
                        if enabled { confirmServer = true } else { model.allowServerRecognition = false }
                    }))
                } header: { Text("识别与隐私") } footer: {
                    Text("默认优先使用设备端普通话识别，不保存录音。设备不支持离线识别时，只有你开启此选项后才会使用 Apple 在线服务。变更此设置会暂停收听。")
                }
                Section("开播小提示") {
                    Label("另一台设备直播，本机保持提词页在前台。", systemImage: "iphone.gen3.radiowaves.left.and.right")
                    Label("直接念出问题，例如“观众问，怎么导入话术”。", systemImage: "bubble.left")
                    Label("说“从头再讲一遍”可回到开头，也能手动切换段落。", systemImage: "arrow.counterclockwise")
                    Label("识别有短暂延迟。嘈杂或相似话术容易误匹配，请保留手动下一段作为兜底。", systemImage: "waveform")
                }.font(.subheadline)
            }
            .navigationTitle("提词设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("允许将音频发送给 Apple 识别？", isPresented: $confirmServer, titleVisibility: .visible) {
                Button("允许在线识别") { model.allowServerRecognition = true }
            } message: {
                Text("仅在设备端识别不可用时使用。可能需要网络并受 Apple 服务可用性影响。你的话术文件仍保存在本机。")
            }
        }
    }
}

struct QuestionPanel: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("输入观众的问题", text: $question, axis: .vertical)
                    Button("匹配话术库") { model.ask(question); dismiss() }
                        .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: { Text("答案只取自你录入的原文；没有匹配内容时不会编造。") }
                Section("已准备的答疑") {
                    ForEach(model.currentDocument?.questions ?? []) { entry in
                        Button { model.answer(entry.id); dismiss() } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: entry.question).foregroundStyle(CueTheme.ink)
                                Text(verbatim: entry.answer).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }.padding(.vertical, 4)
                        }
                    }
                    if model.currentDocument?.questions.isEmpty != false {
                        Text("暂无答疑。可以在话术库中编辑添加。").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("观众答疑").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
