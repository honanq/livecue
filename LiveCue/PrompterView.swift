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
    @State private var mainResumedDuring: String?

    private struct PaneFollow {
        var enabled = true
        var revision = 0

        mutating func resume() {
            enabled = true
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
            cardArea
            Divider()
            ListeningDock(speech: model.speech, canNavigate: !model.cards.isEmpty,
                          hasSecondary: model.secondaryCard != nil, previous: model.previous,
                          next: model.secondaryCard == nil ? model.next : model.returnToMain,
                          questions: { sheet = .questions }, restart: { confirmRestart = true }) {
                if !model.speech.isListening && !model.speech.isStarting {
                    if model.secondaryCard == nil { resumeMain() } else { secondaryFollow.resume() }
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
        .onChange(of: model.selectedID) { _, _ in
            resumeMain()
            secondaryFollow.resume()
        }
        .onChange(of: model.secondaryCard?.id) { _, newID in
            mainResumedDuring = nil
            if newID == nil { resumeMain() } else { secondaryFollow.resume() }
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
                             isFollowing: model.secondaryCard == nil ? mainFollow.enabled : secondaryFollow.enabled,
                             expanded: $showTranscript)
            Button { sheet = .settings } label: {
                Image(systemName: "textformat.size").frame(width: 44, height: 44)
            }.accessibilityLabel("字号和提词设置")
        }
        .padding(.horizontal, 14)
    }

    private var cardArea: some View {
        GeometryReader { bounds in
            let shortAndWide = verticalSize == .compact || (bounds.size.height < 420 && bounds.size.width > 500)
            let across = shortAndWide && model.secondaryCard != nil
            let layout = across ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                mainPane
                secondaryPane
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
    }

    private var mainPane: some View {
        VStack(spacing: 0) {
            paneHeader(title: "卡片一", role: "主线", current: model.secondaryCard == nil && !model.cards.isEmpty,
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
                                 followEnabled: mainFollow.enabled && mainResumedDuring == model.secondaryCard?.id,
                                 followRevision: mainFollow.revision, scrollIdentifier: "livecue.mainCards") {
                    mainFollow.enabled = false
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var secondaryPane: some View {
        if let card = model.secondaryCard {
            VStack(spacing: 0) {
                paneHeader(title: "卡片二", role: model.activeAnswerID == nil ? "话题" : "答疑",
                           current: true, browsing: !secondaryFollow.enabled,
                           resume: { secondaryFollow.resume() })
                // Topic cards use mainOffset in TextKit; FAQ cards use activeOffset.
                ReadingCardsView(cards: [card], fontSize: model.fontSize,
                                 mainOffset: model.secondaryOffset, activeOffset: model.secondaryOffset,
                                 activeAnswerID: model.activeAnswerID, followEnabled: secondaryFollow.enabled,
                                 followRevision: secondaryFollow.revision, scrollIdentifier: "livecue.secondaryCards") {
                    if model.secondaryCard?.id == card.id { secondaryFollow.enabled = false }
                }
                .id(card.id) // A new topic starts with its own scroll position and drag gesture.
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 8) {
                Text("卡片二").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Text("匹配到话题或答疑后在这里显示")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func paneHeader(title: String, role: String, current: Bool, browsing: Bool,
                            resume: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: browsing ? "手动浏览" : role).font(.caption).foregroundStyle(.secondary)
            if current {
                Label("当前朗读", systemImage: "speaker.wave.2.fill")
                    .font(.caption2.bold()).foregroundStyle(CueTheme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(CueTheme.pale, in: Capsule())
            }
            Spacer(minLength: 0)
            if browsing {
                Button(action: resume) {
                    Text("恢复跟读").font(.caption.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(Text(verbatim: "\(title)恢复跟读"))
                .accessibilityHint("结束手动浏览，回到当前进度")
            }
        }
        .frame(minHeight: 30)
        .padding(.horizontal, 18)
    }

    private func resumeMain() {
        mainFollow.resume()
        // An explicit resume can return the parked pane to its bookmark while card two keeps reading.
        mainResumedDuring = model.secondaryCard?.id
    }
}
