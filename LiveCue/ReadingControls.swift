import SwiftUI
import CueCore

struct ListeningDock: View {
    @ObservedObject var speech: SpeechListener
    let canNavigate: Bool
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
                Button(action: questions) {
                    Label("答疑", systemImage: "bubble.left.and.bubble.right")
                        .font(.subheadline.weight(.medium)).lineLimit(1).frame(minWidth: 44, minHeight: 44)
                }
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
                .accessibilityValue(speech.isListening ? Text("输入音量 \(Int(speech.level * 100))%") : Text(""))
                action("下一段", symbol: "forward.end.fill", perform: next)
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
                    Picker("跟读预载", selection: $model.batchSize) {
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
                    Label("轻点“答疑”，搜索问题、关键词或回答，点开即可查看完整原文。", systemImage: "bubble.left")
                    Label("滑动时，把要念的那一行移到读线上。松手后直接从这行继续，也可以长按或双击某个字微调起点。", systemImage: "hand.draw")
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
    let entries: [FAQEntry]
    let fontSize: Double
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var results: [FAQEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return entries }
        return entries.filter { entry in
            entry.question.localizedStandardContains(term) || entry.answer.localizedStandardContains(term) ||
                entry.searchKeywords.contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                let matches = results
                ForEach(matches) { entry in
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text(verbatim: entry.question).font(.headline).accessibilityAddTraits(.isHeader)
                                Text(verbatim: entry.answer).font(.system(size: fontSize))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                            .textSelection(.enabled)
                        }
                        .navigationTitle("回答原文").navigationBarTitleDisplayMode(.inline)
                        .toolbar { closeButton }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: entry.question).font(.headline)
                            if !entry.searchKeywords.isEmpty {
                                Text(verbatim: entry.searchKeywords.joined(separator: "、"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(verbatim: entry.answer).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .padding(.vertical, 4)
                    }
                }
                if entries.isEmpty {
                    Text("暂无答疑，可在话术库中编辑添加。").foregroundStyle(.secondary)
                } else if matches.isEmpty {
                    Text("没有找到相关答疑").foregroundStyle(.secondary)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索问题、关键词或回答")
            .navigationTitle("观众答疑").navigationBarTitleDisplayMode(.inline)
            .toolbar { closeButton }
        }
    }

    private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } }
    }
}
