import Foundation
import GRDB
import SwiftUI

nonisolated struct MailLabel: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "labels"

    var id: UUID
    var name: String
    var colorHex: String
    var symbolName: String
    var sortOrder: Int
    var createdAt: Date

    static let curatedSymbols: [String] = [
        "tag.fill",
        "star.fill",
        "bolt.fill",
        "ladybug.fill",
        "doc.text.fill",
        "creditcard.fill",
        "flag.fill",
        "wrench.and.screwdriver.fill",
        "person.crop.circle.badge.checkmark",
        "shield.fill"
    ]

    init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = "#0969DA",
        symbolName: String = "tag.fill",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.symbolName = symbolName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

nonisolated struct ThreadLabelLink: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "thread_labels"

    var threadId: UUID
    var labelId: UUID
}

extension Color {
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.04; g = 0.41; b = 0.85
        }
        self.init(red: r, green: g, blue: b)
    }

    func toHexString() -> String {
        guard let nsColor = NSColor(self).usingColorSpace(.sRGB) else {
            return "#0969DA"
        }
        let r = Int(round(nsColor.redComponent * 255))
        let g = Int(round(nsColor.greenComponent * 255))
        let b = Int(round(nsColor.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
