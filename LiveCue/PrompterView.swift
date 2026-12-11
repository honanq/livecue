import SwiftUI
import CueCore

struct PrompterView: View {
    @ObservedObject var model: AppModel
    @State private var sheet: Panel?
    @State private var confirmRestart = false
    @State private var showTranscript = false
    @State private var browsedScript: [CueCard]?
    @State private var followRevision = 0

    private enum Panel: String, Identifiable {
        case library, settings, questions
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            reader
                .id(model.scriptRevision)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if showTranscript { TranscriptDetails(speech: model.speech) }
                }
                .overlay(alignment: .bottom) {
                    if browsedScript == nil, sheet == nil, let suggestion = model.jumpSuggestion {
                        Button {
                            if model.confirmJump(suggestion) { resumeMain() }
                        } label: {
                            HStack(spacing: 8) {
                                Text("第\(suggestion.paragraphIndex + 1)段").fontWeight(.semibold).fixedSize()
                                Text(verbatim: suggestion.preview).lineLimit(1)
                                Spacer(minLength: 0)
                                Text("跳到这里").fontWeight(.semibold).foregroundStyle(CueTheme.accent).fixedSize()
                            }
                            .font(.subheadline).padding(.horizontal, 14)
                            .frame(minHeight: 44).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.horizontal, 14).padding(.bottom, 4)
                        .accessibilityHint("确认跳到这段原文继续跟读")
                        .accessibilityIdentifier("livecue.confirmJump")
                        .id(suggestion.id)
                    }
                }
            Divider()
            ListeningDock(speech: model.speech, canNavigate: !model.cards.isEmpty,
                          previous: { model.previous(); resumeMain() },
                          next: { model.next(); resumeMain() },
                          questions: { model.setLookingUpFAQ(true); sheet = .questions },
                          restart: { confirmRestart = true }) {
                Task { await model.toggleListening() }
            }
        }
        .background(CueTheme.background.ignoresSafeArea())
        .foregroundStyle(CueTheme.ink)
        .sheet(item: $sheet, onDismiss: { model.setLookingUpFAQ(false) }) { panel in
            switch panel {
            case .library: LibraryView(model: model)
            case .settings: ReadingSettings(model: model)
            case .questions: QuestionPanel(entries: model.currentDocument?.questions ?? [], fontSize: model.fontSize)
            }
        }
        .onChange(of: model.scriptRevision) { _, _ in
            if sheet == .questions { sheet = nil }
            resumeMain()
        }
        .alert("需要留意", isPresented: Binding(get: { model.errorMessage != nil }, set: {
            if !$0 { model.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("回到话术开头？", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("从头开始") { model.restart(); resumeMain() }
        } message: { Text("当前这份话术的阅读位置将重置。") }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button { sheet = .library } label: {
                HStack(spacing: 8) {
                    Image(systemName: "books.vertical.fill").foregroundStyle(CueTheme.accent)
                    Text(verbatim: model.currentDocument?.title ?? "话术库")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("打开话术库")
            .accessibilityValue(Text(verbatim: model.currentDocument?.title ?? ""))
            Spacer(minLength: 0)
            if browsedScript != nil {
                Button(action: resumeMain) {
                    Label("恢复跟读", systemImage: "text.line.first.and.arrowtriangle.forward")
                        .font(.subheadline.weight(.semibold)).lineLimit(1).frame(minHeight: 44)
                }
                .accessibilityHint("结束手动浏览，回到当前阅读位置")
            } else {
                FollowStatusView(speech: model.speech, lastMatchAt: model.lastMatchAt,
                                 isFollowing: true, expanded: $showTranscript)
            }
            Button { sheet = .settings } label: {
                Image(systemName: "textformat.size").frame(width: 44, height: 44)
            }.accessibilityLabel("字号和提词设置")
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder private var reader: some View {
        if model.cards.isEmpty {
            Button { sheet = .library } label: { Label("导入话术", systemImage: "doc.badge.plus") }
                .buttonStyle(.borderedProminent)
        } else {
            let revision = model.scriptRevision
            let script = browsedScript ?? model.browseCards
            ReadingCardsView(cards: model.cards, fontSize: model.fontSize,
                             mainOffset: model.progress.mainOffset, activeOffset: 0, activeAnswerID: nil,
                             followEnabled: browsedScript == nil, followRevision: followRevision,
                             browseCards: script, scrollIdentifier: "livecue.mainCards",
                             onSeek: { id, offset in
                                 guard revision == model.scriptRevision else { return false }
                                 var currentID = id
                                 // A lap may finish while browsing. Select the same original paragraph in the current lap.
                                 if script.first?.id != model.browseCards.first?.id,
                                    let index = script.firstIndex(where: { $0.id == id }),
                                    model.browseCards.indices.contains(index) {
                                     currentID = model.browseCards[index].id
                                 }
                                 guard model.seek(cardID: currentID, offset: offset) else { return false }
                                 resumeMain()
                                 return true
                             }) {
                guard revision == model.scriptRevision, browsedScript == nil else { return }
                browsedScript = script
                model.setBrowsing(true)
                showTranscript = false
            }
        }
    }

    private func resumeMain() {
        browsedScript = nil
        followRevision &+= 1
        model.setBrowsing(false)
    }
}
