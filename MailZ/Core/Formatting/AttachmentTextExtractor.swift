import Foundation
import PDFKit

nonisolated enum AttachmentTextExtractor {
    private static let maxExtractedChars = 250_000
    private static let maxTextFileBytes = 5 * 1024 * 1024
    private static let maxPDFPages = 100

    private static let textExtensions: Set<String> = [
        "txt", "log", "csv", "tsv", "json", "xml", "md", "markdown",
        "ini", "conf", "cfg", "yml", "yaml", "sql", "html", "htm", "eml"
    ]

    static func isSupported(mimeType: String, filename: String) -> Bool {
        let lowerMime = mimeType.lowercased()
        let ext = (filename as NSString).pathExtension.lowercased()
        if lowerMime == "application/pdf" || ext == "pdf" {
            return true
        }
        if lowerMime.hasPrefix("text/") && lowerMime != "text/calendar" {
            return true
        }
        if lowerMime == "application/json" || lowerMime == "application/xml" || lowerMime == "application/csv" {
            return true
        }
        return textExtensions.contains(ext)
    }

    static func extractText(from fileURL: URL, mimeType: String, filename: String) -> String? {
        guard isSupported(mimeType: mimeType, filename: filename) else { return nil }
        let lowerMime = mimeType.lowercased()
        let ext = (filename as NSString).pathExtension.lowercased()

        if lowerMime == "application/pdf" || ext == "pdf" {
            return extractPDFText(from: fileURL)
        }
        return extractPlainText(from: fileURL, stripHTML: lowerMime == "text/html" || ext == "html" || ext == "htm")
    }

    private static func extractPDFText(from fileURL: URL) -> String? {
        guard let doc = PDFDocument(url: fileURL) else { return nil }
        let pageCount = min(doc.pageCount, maxPDFPages)
        guard pageCount > 0 else { return nil }

        var parts: [String] = []
        var totalChars = 0
        for idx in 0..<pageCount {
            guard let pageText = doc.page(at: idx)?.string else { continue }
            let trimmed = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            parts.append(trimmed)
            totalChars += trimmed.count + 1
            if totalChars >= maxExtractedChars {
                break
            }
        }
        let joined = parts.joined(separator: "\n")
        return truncateAndNormalize(joined)
    }

    private static func extractPlainText(from fileURL: URL, stripHTML: Bool) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber else {
            return nil
        }
        let cappedBytes = min(size.intValue, maxTextFileBytes)
        guard cappedBytes > 0,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: cappedBytes), !data.isEmpty else {
            return nil
        }

        let encodings: [String.Encoding] = [
            .utf8,
            .windowsCP1250,
            .isoLatin2,
            .isoLatin1,
            .utf16
        ]
        var decoded: String?
        for encoding in encodings {
            if let str = String(data: data, encoding: encoding) {
                decoded = str
                break
            }
        }
        guard var text = decoded else { return nil }
        if stripHTML {
            text = MIMEParser.stripHTMLTags(text)
        }
        return truncateAndNormalize(text)
    }

    private static func truncateAndNormalize(_ raw: String) -> String? {
        let trimmed = raw
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count > maxExtractedChars {
            return String(trimmed.prefix(maxExtractedChars))
        }
        return trimmed
    }
}
