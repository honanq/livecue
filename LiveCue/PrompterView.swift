import SwiftUI
import UIKit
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
            ZStack(alignment: .bottom) {
                reader
                    .id(model.scriptRevision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if showTranscript { TranscriptDetails(speech: model.speech) }
                    }
                if browsedScript == nil, sheet == nil, let suggestion = model.jumpSuggestion {
                    jumpBanner(suggestion)
                        .id(suggestion.id)
                        .zIndex(1)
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

    private func jumpBanner(_ suggestion: JumpSuggestion) -> some View {
        let destination = "第 \(suggestion.paragraphIndex + 1) 段"
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: suggestion.preview)
                .font(.subheadline).foregroundStyle(.white)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                Label(destination, systemImage: "arrow.turn.down.right")
                    .font(.headline).foregroundStyle(.white).accessibilityHidden(true)
                Spacer(minLength: 0)
                Button { model.dismissJump(suggestion) } label: {
                    Text("收起").font(.subheadline).foregroundStyle(.white).frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain).accessibilityLabel("收起跳段提示")
                JumpConfirmationButton(destination: destination, preview: suggestion.preview) {
                    if model.confirmJump(suggestion) { resumeMain() }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(CueTheme.ink, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12).padding(.bottom, 6)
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

private struct JumpConfirmationButton: UIViewRepresentable {
    let destination: String
    let preview: String
    let confirm: () -> Void

    func makeUIView(context: Context) -> UIButton {
        var style = UIButton.Configuration.filled()
        style.title = "跳到这里"
        style.baseBackgroundColor = .white
        style.baseForegroundColor = UIColor(CueTheme.ink)
        style.cornerStyle = .capsule
        style.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        let button = UIButton(configuration: style)
        button.titleLabel?.numberOfLines = 1
        button.isAccessibilityElement = true
        button.accessibilityTraits = [.button]
        button.accessibilityIdentifier = "livecue.confirmJump"
        button.accessibilityLabel = "跳到这里，\(destination)"
        button.accessibilityValue = preview
        button.accessibilityHint = "从这段原文继续跟读"
        // The view is keyed by suggestion ID. A late tap must keep its original target.
        button.addAction(UIAction { _ in confirm() }, for: .touchUpInside)
        return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: size.width, height: max(44, size.height))
    }

    func updateUIView(_ uiView: UIButton, context: Context) { }
}
