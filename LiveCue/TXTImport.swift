import Foundation
import CoreFoundation
import CueCore

enum TXTImport {
    enum ImportError: LocalizedError {
        case tooLarge, encoding, binary, empty
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "TXT 文件请小于 2 MB，较长话术可以拆成多份导入。"
            case .encoding: return "无法识别文件编码，请另存为 UTF-8 格式的 TXT 再导入。"
            case .binary: return "这不是可读取的纯文本文件，请选择 TXT 文件。"
            case .empty: return "这个文件没有可用的主线话术。"
            }
        }
    }

    static func read(_ url: URL) throws -> ScriptDocument {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<ScriptDocument, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            result = Result {
                let size = try readableURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 2_000_000 else { throw ImportError.tooLarge }
                let handle = try FileHandle(forReadingFrom: readableURL)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 2_000_001) ?? Data()
                guard data.count <= 2_000_000 else { throw ImportError.tooLarge }
                let text = try decode(data)
                guard !text.contains("\0") else { throw ImportError.binary }
                let title = url.deletingPathExtension().lastPathComponent
                let document = try ScriptParser.parse(text, title: title)
                guard !document.paragraphs.isEmpty else { throw ImportError.empty }
                return document
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ImportError.encoding }
        return try result.get()
    }

    private static func decode(_ data: Data) throws -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let value = String(data: data.dropFirst(3), encoding: .utf8) { return value }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let value = String(data: data, encoding: .utf16) { return value }
        if let value = String(data: data, encoding: .utf8) { return value }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let value = String(data: data, encoding: gb) { return value }
        throw ImportError.encoding
    }
}
