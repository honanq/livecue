import SwiftUI
import CueCore

struct PrompterView: View {
    @ObservedObject var model: AppModel
    @State private var sheet: Panel?
    @State private var confirmRestart = false
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var showTranscript = false
    @State private var mainFollow = PaneFollow()
    @State private var secondaryFollow = PaneFollow()

    private var browsingSecondary: Bool {
        !secondaryFollow.enabled && secondaryFollow.browsedCardID == model.secondaryCard?.id
    }

    private struct PaneFollow {
        var browsedCardID: String?
        var enabled: Bool { browsedCardID == nil }
        var revision = 0

        mutating func resume() {
            browsedCardID = nil
            revision &+= 1
        }
    }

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
                    Button { model.clearNotice() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭提示")
                }
                .foregroundStyle(CueTheme.ink).padding(.horizontal, 20)
                .background(CueTheme.pale)
            }
            if showTranscript { TranscriptDetails(speech: model.speech) }
            cardArea.id(model.scriptRevision)
            Divider()
            ListeningDock(speech: model.speech, canNavigate: !model.cards.isEmpty,
                          hasSecondary: model.isReadingSecondary, previous: model.previous,
                          next: model.isReadingSecondary ? model.returnToMain : model.next,
                          questions: { sheet = .questions }, restart: { confirmRestart = true }) {
                if !model.speech.isListening && !model.speech.isStarting {
                    if model.isReadingSecondary { secondaryFollow.resume() } else { resumeMain() }
                }
                Task { await model.toggleListening() }
            }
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
        .onChange(of: model.scriptRevision) { _, _ in
            resumeMain()
            secondaryFollow.resume()
        }
        .onChange(of: model.isReadingSecondary ? model.secondaryCard?.id : nil) { _, activeID in
            if activeID != nil { secondaryFollow.browsedCardID = nil }
            else { mainFollow.browsedCardID = nil }
        }
        .alert("需要留意", isPresented: Binding(get: { model.errorMessage != nil }, set: {
            if !$0 { model.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("回到主线开头？", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("从头开始") { model.restart(); resumeMain() }
        } message: { Text("当前这份话术的阅读位置将重置，话术原文不会改变。") }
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
            FollowStatusView(speech: model.speech, lastMatchAt: model.lastMatchAt,
                             isFollowing: model.isReadingSecondary ? !browsingSecondary : mainFollow.enabled,
                             expanded: $showTranscript)
            Button { sheet = .settings } label: {
                Image(systemName: "textformat.size").frame(width: 44, height: 44)
            }.accessibilityLabel("字号和提词设置")
        }
        .padding(.horizontal, 14)
    }

    private var cardArea: some View {
        GeometryReader { bounds in
            let across = verticalSize == .compact || bounds.size.width > bounds.size.height
            let layout = across ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let width = across ? bounds.size.width / 2 : bounds.size.width
            let height = across ? bounds.size.height : bounds.size.height / 2
            layout {
                mainPane.frame(width: width, height: height)
                secondaryPane.frame(width: width, height: height)
            }
        }
    }

    private var mainPane: some View {
        VStack(spacing: 0) {
            paneHeader(title: "卡片一", role: "主线 · 长按选位", current: !model.isReadingSecondary && !model.cards.isEmpty,
                       browsing: !mainFollow.enabled, resume: resumeMain)
            if model.cards.isEmpty {
                ContentUnavailableView {
                    Label("导入第一份话术", systemImage: "text.document")
                } description: {
                    Text("粘贴文字或导入 TXT。")
                } actions: {
                    Button("导入话术") { sheet = .library }.buttonStyle(.borderedProminent)
                }
            } else {
                ReadingCardsView(cards: model.cards, fontSize: model.fontSize,
                                 mainOffset: model.progress.mainOffset, activeOffset: 0, activeAnswerID: nil,
                                 followEnabled: mainFollow.enabled, followRevision: mainFollow.revision,
                                 isParked: model.isReadingSecondary, browseCards: model.browseCards,
                                 scrollIdentifier: "livecue.mainCards",
                                 onSeek: { id, offset in
                                     guard model.seek(cardID: id, offset: offset) else { return false }
                                     resumeMain()
                                     return true
                                 }) {
                    mainFollow.browsedCardID = model.cards.first?.id
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var secondaryPane: some View {
        let card = model.secondaryCard
        return VStack(spacing: 0) {
            paneHeader(title: "卡片二", role: card.map { $0.isAnswer ? "答疑" : "话题" } ?? "待匹配",
                       current: model.isReadingSecondary, browsing: browsingSecondary,
                       resume: { secondaryFollow.resume() })
            ReadingCardsView(cards: card.map { [$0] } ?? [], fontSize: model.fontSize,
                             mainOffset: model.secondaryOffset, activeOffset: model.secondaryOffset,
                             activeAnswerID: nil, followEnabled: !browsingSecondary,
                             followRevision: secondaryFollow.revision, isParked: !model.isReadingSecondary,
                             scrollIdentifier: "livecue.secondaryCards",
                             onSeek: { id, offset in
                                 guard model.seek(cardID: id, offset: offset) else { return false }
                                 secondaryFollow.resume()
                                 return true
                             }) {
                guard let id = card?.id, model.secondaryCard?.id == id else { return }
                secondaryFollow.browsedCardID = id
            }
            .id(card?.id)
            .allowsHitTesting(card != nil)
            .overlay {
                if card == nil {
                    Text("匹配到话题或答疑后在这里显示")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func paneHeader(title: String, role: String, current: Bool, browsing: Bool,
                            resume: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: browsing ? "双击文字选起点" : role).font(.caption).foregroundStyle(.secondary)
            Label("当前朗读", systemImage: "speaker.wave.2.fill")
                .font(.caption2.bold()).foregroundStyle(CueTheme.accent)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(CueTheme.pale, in: Capsule())
                .opacity(current ? 1 : 0).accessibilityHidden(!current)
            Spacer(minLength: 0)
            Button(action: resume) {
                Text("恢复跟读").font(.caption.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(Text(verbatim: "\(title)恢复跟读"))
            .accessibilityHint("结束手动浏览，回到当前进度")
            .opacity(browsing ? 1 : 0).allowsHitTesting(browsing).accessibilityHidden(!browsing)
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
    }

    private func resumeMain() {
        mainFollow.resume()
    }
}
