import CueCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ScriptTXTExport: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let filename: String
    private let data: Data

    init(_ document: ScriptDocument) {
        filename = Self.filename(for: document.title)
        data = Data(ScriptParser.export(document).utf8)
    }

    init(configuration: ReadConfiguration) throws {
        try self.init(file: configuration.file)
    }

    init(file: FileWrapper) throws {
        guard file.isRegularFile, let contents = file.regularFileContents,
              String(data: contents, encoding: .utf8) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        filename = Self.filename(for: file.preferredFilename ?? "")
        data = contents
    }

    var fileWrapper: FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = filename
        return wrapper
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { fileWrapper }

    static func filename(for title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:<>\"|?*").union(.controlCharacters)
        let words = title.components(separatedBy: forbidden).joined(separator: " ")
        var stem = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")[...]
        // Strip filename suffixes such as .PDF or .txt.txt, keeping dates and Chinese wording.
        while !stem.isEmpty {
            if stem.last == "." || stem.last == " " { stem = stem.dropLast(); continue }
            guard let dot = stem.lastIndex(of: ".") else { break }
            let suffix = stem[stem.index(after: dot)...]
            guard let first = suffix.first, first.isASCII, first.isLetter,
                  suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { break }
            stem = stem[..<dot]
        }
        let edges = CharacterSet(charactersIn: " .")
        var name = ""
        var bytes = 0
        for character in stem.trimmingCharacters(in: edges) {
            bytes += character.utf8.count
            guard bytes <= 200 else { break }
            name.append(character)
        }
        name = name.trimmingCharacters(in: edges)
        return (name.isEmpty ? "我的话术" : name) + ".txt"
    }
}

final class SharedScriptFile: Identifiable {
    let url: URL
    private let directory: URL

    init(_ file: ScriptTXTExport, in root: URL = FileManager.default.temporaryDirectory) throws {
        directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(file.filename)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try file.fileWrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        } catch {
            remove()
            throw error
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
    deinit { remove() }
}

private struct ScriptActivitySheet: UIViewControllerRepresentable {
    let file: SharedScriptFile
    let onFinish: (Error?) -> Void

    func makeCoordinator() -> SharedScriptFile { file }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in
            DispatchQueue.main.async { onFinish(error) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIActivityViewController, coordinator: SharedScriptFile) {
        controller.completionWithItemsHandler = nil
        coordinator.remove()
    }
}

struct ScriptExportView: View {
    let document: ScriptDocument
    @State private var saving = false
    @State private var saveDocument: ScriptTXTExport?
    @State private var sharing: SharedScriptFile?
    @State private var exportError: String?

    var body: some View {
        List {
            Section {
                Button {
                    saveDocument = ScriptTXTExport(document)
                    saving = true
                } label: {
                    Label("保存到文件", systemImage: "folder")
                }
                Button {
                    do { sharing = try SharedScriptFile(ScriptTXTExport(document)) }
                    catch { exportError = error.localizedDescription }
                } label: {
                    Label("系统分享", systemImage: "square.and.arrow.up")
                }
                .popover(item: $sharing, attachmentAnchor: .rect(.bounds)) { file in
                    ScriptActivitySheet(file: file) { error in
                        sharing = nil
                        if let error { exportError = error.localizedDescription }
                    }
                    .frame(idealWidth: 400, idealHeight: 500)
                    .presentationCompactAdaptation(.sheet)
                }
            } header: {
                Text(verbatim: ScriptTXTExport.filename(for: document.title)).textCase(nil)
            }
        }
        .navigationTitle("导出当前话术").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $saving, document: saveDocument, contentType: .plainText,
                      defaultFilename: saveDocument?.filename) { result in
            saveDocument = nil
            if case .failure(let error) = result {
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != NSUserCancelledError {
                    exportError = error.localizedDescription
                }
            }
        }
        .alert("无法导出 TXT", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("好", role: .cancel) { exportError = nil }
        } message: { Text(verbatim: exportError ?? "") }
    }
}
