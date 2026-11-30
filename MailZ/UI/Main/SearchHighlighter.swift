import AppKit
import Foundation
import SwiftUI

enum SearchHighlighter {
    nonisolated static func tokens(from query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var unique: [String] = []
        var seen = Set<String>()

        func appendIfNew(_ candidate: String) {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let key = clean.lowercased()
            if seen.insert(key).inserted {
                unique.append(clean)
            }
        }

        appendIfNew(trimmed)

        for word in trimmed.components(separatedBy: .whitespacesAndNewlines) {
            appendIfNew(word)
        }

        for subToken in trimmed.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            if subToken.count >= 2 {
                appendIfNew(subToken)
            }
        }

        return unique.sorted { lhs, rhs in
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs < rhs
        }
    }

    static func highlighted(_ text: String, query: String) -> AttributedString {
        guard !text.isEmpty else { return AttributedString(text) }
        let searchTokens = tokens(from: query)
        guard !searchTokens.isEmpty else { return AttributedString(text) }

        var rawRanges: [Range<String.Index>] = []
        for token in searchTokens {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(
                      of: token,
                      options: [.caseInsensitive, .diacriticInsensitive],
                      range: searchStart..<text.endIndex
                  ) {
                guard !found.isEmpty else { break }
                rawRanges.append(found)
                searchStart = found.upperBound
            }
        }

        guard !rawRanges.isEmpty else { return AttributedString(text) }

        rawRanges.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }

        var merged: [Range<String.Index>] = []
        for range in rawRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        var attributed = AttributedString(text)
        let highlightColor = Color(nsColor: .findHighlightColor)
        for range in merged {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].backgroundColor = highlightColor
                attributed[lower..<upper].foregroundColor = .black
            }
        }
        return attributed
    }

    nonisolated static func containsMatch(in text: String, query: String) -> Bool {
        guard !text.isEmpty else { return false }
        for token in tokens(from: query) {
            if text.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                return true
            }
        }
        return false
    }
}
