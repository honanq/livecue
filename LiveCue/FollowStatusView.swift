import SwiftUI

struct FollowStatusView: View {
    @ObservedObject var speech: SpeechListener
    var lastMatchAt: Date?
    var isFollowing: Bool
    @Binding var expanded: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let summary = status(at: context.date)
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text(verbatim: summary).font(.caption.weight(.medium)).lineLimit(1)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(CueTheme.accent)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(CueTheme.pale, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "收起识别状态" : "查看识别到的文字")
            .accessibilityValue(Text(verbatim: summary))
        }
    }

    private func status(at now: Date) -> String {
        guard speech.isListening else {
            return speech.isStarting ? "正在准备" : "收听已暂停"
        }
        if let last = speech.lastTranscriptAt {
            if now.timeIntervalSince(last) > 10 { return "等待新文字" }
            if let lastMatchAt, now.timeIntervalSince(lastMatchAt) < 5 {
                return isFollowing ? "已匹配原文" : "手动浏览中"
            }
            return "正在定位原文"
        }
        if let began = speech.listeningStartedAt, now.timeIntervalSince(began) > 6 {
            return "尚无识别文字"
        }
        return "等待语音"
    }
}

struct TranscriptDetails: View {
    @ObservedObject var speech: SpeechListener

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("识别文字 · \(speech.recognitionMode)")
                .font(.caption.weight(.semibold)).foregroundStyle(CueTheme.accent)
            Text(verbatim: speech.transcript.isEmpty ? "尚未收到识别文字。" : String(speech.transcript.suffix(160)))
                .font(.footnote).lineLimit(3).textSelection(.enabled)
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CueTheme.pale)
    }
}
