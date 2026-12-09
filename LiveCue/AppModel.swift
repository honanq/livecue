import Foundation
import Combine
import UIKit
import CueCore

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var documents: [ScriptDocument] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var cards: [CueCard] = []
    @Published private(set) var browseCards: [CueCard] = []
    private(set) var scriptRevision = 0
    @Published private(set) var notice: String?
    @Published private(set) var progress = CueProgress()
    @Published private(set) var isReadingSecondary = false
    @Published private(set) var secondaryCard: CueCard?
    @Published private(set) var secondaryOffset = 0
    @Published private(set) var lastMatchAt: Date?
    @Published var errorMessage: String?
    @Published var fontSize: Double = 30 {
        didSet { UserDefaults.standard.set(fontSize, forKey: "cue.fontSize") }
    }
    @Published var batchSize: Int = 4 {
        didSet {
            UserDefaults.standard.set(batchSize, forKey: "cue.batchSize")
            refresh()
        }
    }
    @Published var allowServerRecognition = false {
        didSet {
            UserDefaults.standard.set(allowServerRecognition, forKey: "cue.serverRecognition")
            if oldValue != allowServerRecognition { speech.stop() }
        }
    }
    let speech = SpeechListener()
    private var engine: CueEngine?
    private var savedProgress: [String: CueProgress] = [:]
    private var saveTask: Task<Void, Never>?
    private var storageAvailable = true
    private var previousIdleSetting: Bool?
    private let storageURL: URL

    private struct Library: Codable {
        var version = 1
        var documents: [ScriptDocument]
        var selectedID: UUID?
        var progress: [String: CueProgress]
    }

    var currentDocument: ScriptDocument? {
        documents.first { $0.id == selectedID }
    }

    init(libraryDirectory: URL? = nil) {
        let directory = libraryDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveCue", isDirectory: true)
        storageURL = directory.appendingPathComponent("library.json")
        let preferences = UserDefaults.standard
        if preferences.object(forKey: "cue.fontSize") != nil {
            fontSize = min(56, max(22, preferences.double(forKey: "cue.fontSize")))
        }
        if preferences.object(forKey: "cue.batchSize") != nil {
            batchSize = min(5, max(3, preferences.integer(forKey: "cue.batchSize")))
        }
        allowServerRecognition = preferences.bool(forKey: "cue.serverRecognition")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: storageURL.path) {
                let library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: storageURL))
                guard library.version == 1 else { throw StorageError.unsupportedVersion }
                documents = library.documents
                selectedID = library.selectedID
                savedProgress = library.progress
            } else {
                documents = [Self.demo]
                selectedID = documents.first?.id
            }
        } catch {
            storageAvailable = false
            errorMessage = "本地话术库读取失败，原文件已保留，不会覆盖。请先备份应用文件。\n\(error.localizedDescription)"
        }
        if currentDocument == nil { selectedID = documents.first?.id }
        rebuildEngine()
        speech.onTranscript = { [weak self] text, segment in
            guard let self, let engine = self.engine else { return }
            engine.ingest(text, segmentID: segment)
            if self.progress != engine.progress || self.isReadingSecondary != (engine.secondaryCard != nil)
                || self.secondaryOffset != engine.displayedSecondaryOffset || self.secondaryCard != engine.displayedSecondaryCard {
                self.lastMatchAt = Date()
            }
            self.refresh()
        }
        speech.onListeningChanged = { [weak self] listening in
            guard let self else { return }
            if listening {
                if self.previousIdleSetting == nil {
                    self.previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
                }
                UIApplication.shared.isIdleTimerDisabled = true
            } else {
                if let previous = self.previousIdleSetting {
                    UIApplication.shared.isIdleTimerDisabled = previous
                    self.previousIdleSetting = nil
                }
                self.saveNow()
            }
        }
    }

    func toggleListening() async {
        if speech.isListening || speech.isStarting { speech.stop(); return }
        guard let document = currentDocument, !document.paragraphs.isEmpty else {
            errorMessage = "请先导入至少一段主线话术。"
            return
        }
        let separators = CharacterSet(charactersIn: "，。！？；,!?;\n")
        let scriptPhrases = (engine?.cards(count: 5) ?? []).flatMap {
            $0.text.components(separatedBy: separators)
        }.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
            .filter { $0.count >= 2 }
        // Put one short trigger from each FAQ in the device recognizer's limited hint list first.
        let shortTriggers = document.questions.compactMap { $0.searchKeywords.min { $0.count < $1.count } }
        let questions = shortTriggers + document.questions.flatMap { $0.searchKeywords + [$0.question] }
        var hints: [String] = ["从头再讲一遍"]
        var seen = Set(hints)
        // Give both the script and audience vocabulary room in the recognizer's limited list.
        for index in 0..<max(scriptPhrases.count, questions.count) {
            if index < questions.count, seen.insert(questions[index]).inserted { hints.append(questions[index]) }
            if index < scriptPhrases.count, seen.insert(scriptPhrases[index]).inserted { hints.append(scriptPhrases[index]) }
            if hints.count >= 80 { break }
        }
        lastMatchAt = nil
        await speech.start(allowServerRecognition: allowServerRecognition,
                           contextualStrings: Array(hints.prefix(80)))
    }

    func select(_ id: UUID) {
        guard selectedID != id, documents.contains(where: { $0.id == id }) else { return }
        pauseAndSave()
        selectedID = id
        rebuildEngine()
        saveNow()
    }

    func upsert(_ document: ScriptDocument) {
        pauseAndSave()
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            documents[index] = document
        } else {
            documents.append(document)
        }
        savedProgress[document.id.uuidString] = nil
        selectedID = document.id
        rebuildEngine()
        saveNow()
    }

    func delete(_ id: UUID) {
        pauseAndSave()
        documents.removeAll { $0.id == id }
        savedProgress[id.uuidString] = nil
        if selectedID == id {
            selectedID = documents.first?.id
            rebuildEngine()
        }
        saveNow()
    }

    @discardableResult
    func seek(cardID: String, offset: Int) -> Bool {
        guard let engine else { return false }
        if let index = browseCards.firstIndex(where: { $0.id == cardID }) {
            guard engine.seekMainParagraph(at: index, cardID: cardID, offset: offset) else { return false }
        } else {
            guard (cards.contains { $0.id == cardID } || secondaryCard?.id == cardID),
                  engine.seek(cardID: cardID, offset: offset) else { return false }
        }
        refresh()
        return true
    }

    func next() { engine?.next(); refresh() }
    func previous() { engine?.previous(); refresh() }
    func restart() { engine?.restart(); refresh() }
    func answer(_ id: UUID) { engine?.answer(id); refresh() }
    func ask(_ text: String) { engine?.ask(text); refresh() }
    func returnToMain() { engine?.returnToMain(); refresh() }
    func clearNotice() { engine?.clearNotice(); refresh() }

    func pauseAndSave() {
        speech.stop()
        saveNow()
    }

    private func rebuildEngine() {
        scriptRevision &+= 1
        if let document = currentDocument {
            engine = CueEngine(document: document, progress: savedProgress[document.id.uuidString] ?? CueProgress())
        } else {
            engine = nil
        }
        refresh(rebuildBrowseCards: true)
    }

    private func refresh(rebuildBrowseCards: Bool = false) {
        let newCycle = engine?.progress.cycle ?? 1
        if rebuildBrowseCards || progress.cycle != newCycle {
            browseCards = engine?.mainBrowseCards() ?? []
        }
        let updated = engine?.mainCards(count: batchSize) ?? []
        if cards != updated { cards = updated }
        let readingSecondary = engine?.secondaryCard != nil
        if isReadingSecondary != readingSecondary { isReadingSecondary = readingSecondary }
        let displayed = engine?.displayedSecondaryCard
        if secondaryCard != displayed { secondaryCard = displayed }
        let offset = engine?.displayedSecondaryOffset ?? 0
        if secondaryOffset != offset { secondaryOffset = offset }
        if notice != engine?.notice { notice = engine?.notice }
        let newProgress = engine?.progress ?? CueProgress()
        if progress != newProgress { progress = newProgress }
        if let id = selectedID, savedProgress[id.uuidString] != newProgress {
            savedProgress[id.uuidString] = newProgress
            saveTask?.cancel()
            // Disk coalescing only: recognition and visible cards are never debounced.
            saveTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                self?.saveNow()
            }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard storageAvailable else { return }
        do {
            let state = Library(documents: documents, selectedID: selectedID, progress: savedProgress)
            let data = try JSONEncoder().encode(state)
            try data.write(to: storageURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            errorMessage = "话术或进度暂时未能保存：\(error.localizedDescription)"
        }
    }

    private enum StorageError: LocalizedError {
        case unsupportedVersion
        var errorDescription: String? { "话术库版本不兼容。" }
    }

    static var demo: ScriptDocument {
        ScriptDocument(title: "第一次开播 · 练习稿", mainText: "欢迎来到我的直播间，刚进来的朋友可以先停一停。今天我们慢慢聊，你有问题也可以随时提。\n\n第一次开播，难免有一点紧张。不过没关系，我已经把想说的话准备好了，咱们一段一段来。\n\n你现在看到的是练习话术。正式开播前，请换成你自己的内容，价格、规格和服务承诺都要核对准确。\n\n如果有朋友提问，我会先回答问题，再接着刚才的话题继续讲。没找到现成答案的地方，我会先核实，不随口承诺。\n\n刚进来的朋友也不用着急，接下来我会再从头介绍一遍。你最关心哪一点，可以告诉我。", questions: [
            FAQEntry(question: "怎么导入话术？", keywords: ["导入", "文本"], answer: "打开话术库，可以直接输入，也可以导入 TXT 文件。每段之间空一行，提词时会保留原来的文字。"),
            FAQEntry(question: "如何调节文字大小？", keywords: ["字号", "文字大小"], answer: "点击右上角的文字设置，拖动字号滑条，就可以把提词调到适合自己的大小。")
        ])
    }
}
