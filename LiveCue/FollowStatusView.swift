import SwiftUI

struct FollowStatusView: View {
    @ObservedObject var speech: SpeechListener
    var lastMatchAt: Date?
    var isFollowing: Bool
    var resumeFollowing: () -> Void
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(status(at: context.date))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if !isFollowing {
                    Button("恢复跟读", action: resumeFollowing)
                        .font(.caption.weight(.semibold)).frame(minHeight: 44)
                }
                Button { showDetails.toggle() } label: {
                    Image(systemName: showDetails ? "chevron.up.circle" : "waveform.badge.magnifyingglass")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(showDetails ? "收起识别状态" : "查看识别到的文字")
            }
            if showDetails {
                Text(speech.recognitionMode)
                    .font(.caption2).foregroundStyle(.secondary)
                Text(verbatim: speech.transcript.isEmpty ? "尚未收到识别文字。波形跳动只代表麦克风有声音，不代表已识别成功。" : String(speech.transcript.suffix(160)))
                    .font(.footnote).lineLimit(3).textSelection(.enabled)
                Text("这里只显示识别状态，不是要朗读的话术。不会保存转写记录。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, showDetails ? 8 : 0)
    }

    private func status(at now: Date) -> String {
        guard speech.isListening else {
            return speech.isStarting ? "正在准备语音识别…" : "跟读已暂停"
        }
        if let last = speech.lastTranscriptAt {
            if now.timeIntervalSince(last) > 10 {
                return "暂未收到新文字，展开查看识别状态"
            }
            if let lastMatchAt, now.timeIntervalSince(lastMatchAt) < 5 {
                return isFollowing ? "已匹配原文 · 正在跟读" : "已匹配原文 · 已暂停自动滚动"
            }
            return "已识别文字，正在定位原文"
        }
        if let began = speech.listeningStartedAt, now.timeIntervalSince(began) > 6 {
            return "麦克风已开，但尚未识别出文字"
        }
        return "麦克风已开，等待识别文字…"
    }
}
