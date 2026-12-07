import SwiftUI
import CueCore

struct PrompterView: View {
    @ObservedObject var model: AppModel
    @State private var sheet: Panel?
    @State private var confirmRestart = false
    @State private var following = true
    @State private var followRevision = 0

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
            FollowStatusView(speech: model.speech, lastMatchAt: model.lastMatchAt,
                             isFollowing: following, resumeFollowing: resumeFollowing)
            controls
            ListeningDock(speech: model.speech) {
                if !model.speech.isListening && !model.speech.isStarting { resumeFollowing() }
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
        .onChange(of: model.selectedID) { _, _ in resumeFollowing() }
        .alert("需要留意", isPresented: Binding(get: { model.errorMessage != nil }, set: {
            if !$0 { model.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("回到主线开头？", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("从头开始") { model.restart(); resumeFollowing() }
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
        ReadingCardsView(cards: model.cards, fontSize: model.fontSize,
                         mainOffset: model.progress.mainOffset, activeOffset: model.activeOffset,
                         activeAnswerID: model.activeAnswerID, followEnabled: following,
                         followRevision: followRevision, onManualScroll: { following = false })
    }

    private func resumeFollowing() {
        following = true
        followRevision &+= 1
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
