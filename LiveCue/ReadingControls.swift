import SwiftUI
import CueCore

struct ListeningDock: View {
    @ObservedObject var speech: SpeechListener
    let canNavigate: Bool
    let hasSecondary: Bool
    let previous: () -> Void
    let next: () -> Void
    let questions: () -> Void
    let restart: () -> Void
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let message = speech.message {
                HStack {
                    Text(verbatim: message).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { speech.clearMessage() } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭麦克风提示")
                }.foregroundStyle(.secondary).padding(.horizontal, 18)
            }
            HStack(spacing: 2) {
                action("答疑", symbol: "bubble.left.and.bubble.right", perform: questions)
                Spacer(minLength: 0)
                action("上一段", symbol: "backward.end.fill", perform: previous)
                Button(action: toggle) {
                    HStack(spacing: 6) {
                        if speech.isStarting {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: speech.isListening ? "pause.fill" : "mic.fill")
                        }
                        Text(speech.isStarting ? "取消" : (speech.isListening ? "暂停" : "收听"))
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        meter
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
                    .background(CueTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speech.isStarting ? "取消启动收听" : (speech.isListening ? "暂停收听" : "开始收听"))
                if hasSecondary {
                    Button(action: next) {
                        Text("回主线").font(.caption.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                    }
                } else {
                    action("下一段", symbol: "forward.end.fill", perform: next)
                }
                Spacer(minLength: 0)
                action("从头开始", symbol: "arrow.counterclockwise", perform: restart)
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 12).padding(.vertical, 3)
        }
        .frame(maxWidth: .infinity)
        .background(CueTheme.background)
    }

    private func action(_ label: String, symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text(verbatim: label))
        .disabled(!canNavigate)
    }

    private var meter: some View {
        // Fixed bars show real input level without moving or pulsing the controls.
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5) { index in
                Capsule().fill(.white.opacity(speech.isListening && speech.level > Float(index) / 5 ? 1 : 0.3))
                    .frame(width: 2, height: CGFloat(4 + index * 3))
            }
        }
        .flipsForRightToLeftLayoutDirection(false)
        .accessibilityHidden(true)
    }
}

struct ReadingSettings: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmServer = false
    @State private var showingLibrary = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showingLibrary = true } label: {
                        Label("我的话术", systemImage: "books.vertical")
                    }
                }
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
            .sheet(isPresented: $showingLibrary) { LibraryView(model: model) }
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
