import SwiftUI
import CueCore

struct PrompterView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheet: Panel?
    @State private var confirmRestart = false

    private enum Panel: String, Identifiable {
        case library, settings, questions
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let notice = model.notice {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle")
                    Text(verbatim: notice).font(.footnote)
                    Spacer(minLength: 0)
                    Button { model.clearNotice() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭提示").frame(minWidth: 44, minHeight: 44)
                }
                .foregroundStyle(CueTheme.ink).padding(.horizontal, 20)
                .background(CueTheme.pale)
            }
            if model.cards.isEmpty {
                ContentUnavailableView {
                    Label("准备好你的第一份话术", systemImage: "text.document")
                } description: {
                    Text("粘贴文字或导入 TXT，然后轻点麦克风。")
                } actions: {
                    Button("导入话术") { sheet = .library }.buttonStyle(.borderedProminent)
                }
            } else {
                cardArea
            }
            controls
            ListeningDock(speech: model.speech) { Task { await model.toggleListening() } }
        }
        .background(CueTheme.background.ignoresSafeArea())
        .foregroundStyle(CueTheme.ink)
        .sheet(item: $sheet) { panel in
            switch panel {
            case .library: LibraryView(model: model)
            case .settings: ReadingSettings(model: model)
            case .questions: QuestionPanel(model: model)
            }
        }
        .alert("需要留意", isPresented: Binding(get: { model.errorMessage != nil }, set: {
            if !$0 { model.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("回到主线开头？", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("从头开始") { model.restart() }
        } message: { Text("当前这份话术的阅读位置将重置，话术原文不会改变。") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { sheet = .library } label: {
                HStack(spacing: 10) {
                    Image(systemName: "quote.opening").font(.title2.bold())
                        .frame(width: 44, height: 44).background(CueTheme.pale, in: RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("随声提词").font(.headline)
                        Text(verbatim: model.currentDocument?.title ?? "你的开播小搭档")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain).accessibilityLabel("打开话术库")
            Spacer(minLength: 0)
            Button { sheet = .settings } label: {
                Image(systemName: "textformat.size").font(.title3)
                    .frame(width: 48, height: 48).background(.white.opacity(0.8), in: Circle())
            }.accessibilityLabel("字号和提词设置")
        }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 14)
    }

    private var cardArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
                        Text(cardText(card, index: index))
                            .font(.system(size: model.fontSize, weight: index == 0 ? .semibold : .regular))
                            .lineSpacing(model.fontSize * 0.24)
                            .foregroundStyle(index == 0 ? CueTheme.ink : CueTheme.ink.opacity(0.78))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(24)
                            .background(index == 0 ? Color.white : Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 25))
                            .overlay(alignment: .leading) {
                                if index == 0 {
                                    Capsule().fill(CueTheme.accent).frame(width: 4, height: 40).padding(.leading, 1)
                                }
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 25)
                                    .strokeBorder(index == 0 ? CueTheme.accent.opacity(0.15) : Color.clear, lineWidth: 1)
                            }
                            .id(card.id)
                    }
                }
                .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 16)
            }
            .onChange(of: model.cards.first?.id) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func cardText(_ card: CueCard, index: Int) -> AttributedString {
        var text = AttributedString(card.text)
        guard !card.isAnswer, index == (model.activeAnswerID == nil ? 0 : 1), model.progress.mainOffset > 0 else { return text }
        var normalizedCount = 0
        var characterCount = 0
        for character in card.text {
            if normalizedCount >= model.progress.mainOffset { break }
            normalizedCount += CueText.normalized(String(character)).count
            characterCount += 1
        }
        let end = text.characters.index(text.startIndex, offsetBy: characterCount)
        text[text.startIndex..<end].foregroundColor = CueTheme.ink.opacity(0.48)
        assert(String(text.characters) == card.text, "Styling must never rewrite the script")
        return text
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button { model.previous() } label: { Image(systemName: "backward.end").frame(width: 44, height: 44) }
                .accessibilityLabel("上一段")
            Button { confirmRestart = true } label: { Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44) }
                .accessibilityLabel("从头开始")
            Spacer(minLength: 0)
            if model.activeAnswerID != nil {
                Button("回主线") { model.returnToMain() }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            } else {
                Button { sheet = .questions } label: { Label("答疑", systemImage: "bubble.left.and.bubble.right").font(.subheadline) }
                    .frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            Button { model.next() } label: {
                Label(model.activeAnswerID == nil ? "下一段" : "答完继续", systemImage: "forward.end")
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
        }
        .disabled(model.cards.isEmpty)
        .padding(.horizontal, 22).padding(.vertical, 2)
    }
}
