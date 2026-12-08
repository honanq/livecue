import SwiftUI
import UniformTypeIdentifiers
import CueCore

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var editor: EditorDraft?
    @State private var deleting: ScriptDocument?
    @State private var importError: String?

    private struct EditorDraft: Identifiable {
        var id = UUID()
        var document: ScriptDocument
        var isNew: Bool
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { editor = EditorDraft(document: ScriptDocument(title: "", mainText: ""), isNew: true) } label: {
                        Label("输入 / 粘贴话术", systemImage: "square.and.pencil")
                    }
                    Button { importing = true } label: { Label("导入 TXT 文件", systemImage: "doc.badge.plus") }
                } footer: {
                    Text("每段之间空一行。主线原文与答疑分别保存，提词内容不会被改写。")
                }
                Section("我的话术 · \(model.documents.count)") {
                    if let current = model.currentDocument {
                        NavigationLink {
                            ScriptExportView(document: current)
                        } label: {
                            Label("导出当前话术（TXT）", systemImage: "square.and.arrow.up")
                        }
                    }
                    ForEach(model.documents) { document in
                        HStack(spacing: 12) {
                            Button {
                                model.select(document.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: model.selectedID == document.id ? "checkmark.circle.fill" : "doc.text")
                                        .font(.title3).foregroundStyle(CueTheme.accent)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(verbatim: document.title).font(.headline).foregroundStyle(CueTheme.ink)
                                        Text("\(document.paragraphs.count) 段主线 · \(document.questions.count) 条答疑")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(.vertical, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Menu {
                                Button("编辑", systemImage: "pencil") {
                                    model.pauseAndSave()
                                    editor = EditorDraft(document: document, isNew: false)
                                }
                                Button("删除", systemImage: "trash", role: .destructive) { deleting = document }
                            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                            .accessibilityLabel("管理\(document.title)")
                        }
                    }
                }
                Section {
                    Text("这是双设备提词工具，不负责直播推流或读取评论。开播时将本机放在镜头附近，保持提词页可见。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("话术库")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    let document = try TXTImport.read(url)
                    model.pauseAndSave()
                    editor = EditorDraft(document: document, isNew: true)
                } catch { importError = error.localizedDescription }
            }
            .sheet(item: $editor) { draft in
                DocumentEditor(document: draft.document, isNew: draft.isNew) { model.upsert($0) }
            }
            .alert("无法导入", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("知道了", role: .cancel) { importError = nil }
            } message: { Text(importError ?? "") }
            .confirmationDialog("删除这份话术？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("删除话术", role: .destructive) {
                    if let deleting { model.delete(deleting.id) }
                    deleting = nil
                }
            } message: { Text("删除后无法在应用内恢复，原始 TXT 文件不受影响。") }
        }
    }
}

struct DocumentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var document: ScriptDocument
    let isNew: Bool
    var save: (ScriptDocument) -> Void
    @State private var confirmDiscard = false
    @State private var validationMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") { TextField("例如：周五开播话术", text: $document.title) }
                Section {
                    TextEditor(text: $document.mainText)
                        .frame(minHeight: 260).font(.body)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityLabel("主线话术原文")
                } header: { Text("主线原文") } footer: {
                    Text("一段一段粘贴，每段间空一行。标点、语气词和数字都会保留。修改后保存会从头开始。")
                }
                Section {
                    ForEach($document.questions) { $entry in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("观众问题").font(.caption).foregroundStyle(.secondary)
                            TextField("观众可能问什么？", text: $entry.question, axis: .vertical)
                                .font(.headline).accessibilityLabel("观众问题")
                            Text("匹配关键词").font(.caption).foregroundStyle(.secondary)
                            TextField("多个关键词用逗号分隔", text: Binding(get: { entry.keywords.joined(separator: ", ") }, set: {
                                entry.keywords = FAQEntry.keywordFields($0)
                            }))
                            .font(.subheadline).accessibilityLabel("匹配关键词")
                            Text("回答原文").font(.caption).foregroundStyle(.secondary)
                            TextField("可以直接念的回答原文", text: $entry.answer, axis: .vertical)
                                .lineLimit(3...12).autocorrectionDisabled().accessibilityLabel("回答原文")
                            Button("移除此答疑", role: .destructive) {
                                document.questions.removeAll { $0.id == entry.id }
                            }.font(.caption).frame(minHeight: 44)
                        }.padding(.vertical, 6)
                    }
                    Button { document.questions.append(FAQEntry(question: "", answer: "")) } label: {
                        Label("添加答疑", systemImage: "plus.circle")
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("答疑库")
                        Text("给每条答疑填写独有的关键词，例如“洗杯子”。收听时说出这个词，匹配后卡片二会显示这条回答原文。")
                            .textCase(nil)
                    }
                }
            }
            .navigationTitle(isNew ? "准备话术" : "编辑话术").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { confirmDiscard = true } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { validateAndSave() }.bold() }
            }
            .interactiveDismissDisabled()
            .confirmationDialog("放弃本次编辑？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .alert("检查一下话术", isPresented: Binding(get: { validationMessage != nil }, set: { if !$0 { validationMessage = nil } })) {
                Button("继续编辑", role: .cancel) { validationMessage = nil }
            } message: { Text(validationMessage ?? "") }
        }
    }

    private func validateAndSave() {
        guard !document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            validationMessage = "给这份话术起一个名字吧。"; return
        }
        guard !document.paragraphs.isEmpty else { validationMessage = "请先填写主线话术。"; return }
        guard document.mainText.count + document.questions.reduce(0, { $0 + $1.answer.count + $1.question.count }) <= 100_000 else {
            validationMessage = "单份话术请控制在 10 万字以内，较长内容可以分成多份保存。"; return
        }
        guard document.questions.allSatisfy({
            !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { validationMessage = "每条答疑都需要问题和回答；不用的空白答疑可以移除。"; return }
        save(document)
        dismiss()
    }
}
