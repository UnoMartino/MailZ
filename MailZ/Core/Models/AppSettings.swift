import Foundation
import Observation
import os

nonisolated enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case polish = "pl"
    case english = "en"

    var id: String { rawValue }

    var resolvedLocale: Locale {
        switch self {
        case .system: return .current
        case .polish: return Locale(identifier: "pl")
        case .english: return Locale(identifier: "en")
        }
    }

    var overrideLocale: Locale? {
        switch self {
        case .system: return nil
        case .polish: return Locale(identifier: "pl")
        case .english: return Locale(identifier: "en")
        }
    }

    var lprojCode: String? {
        switch self {
        case .system: return nil
        case .polish: return "pl"
        case .english: return "en"
        }
    }

    var displayTitle: String {
        switch self {
        case .system: return AppLocalization.string("settings.language.system")
        case .polish: return "Polski"
        case .english: return "English"
        }
    }
}

nonisolated enum AppLocalization {
    private static let languageLock = OSAllocatedUnfairLock(initialState: AppLanguage.system)

    static var currentLanguage: AppLanguage {
        languageLock.withLock { $0 }
    }

    static var currentLocale: Locale {
        currentLanguage.resolvedLocale
    }

    static func setLanguage(_ language: AppLanguage) {
        languageLock.withLock { $0 = language }
    }

    static func activeBundle() -> Bundle {
        if let code = currentLanguage.lprojCode,
           let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        return .main
    }

    static func string(_ key: String) -> String {
        activeBundle().localizedString(forKey: key, value: nil, table: nil)
    }

    static func formatShortDateTime(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle.dateTime
                .day()
                .month()
                .hour()
                .minute()
                .locale(currentLocale)
        )
    }
}

nonisolated enum AttributionStyle: String, Codable, CaseIterable, Sendable {
    case simple
    case outlook
    case custom

    var localizedTitle: String {
        switch self {
        case .simple: return AppLocalization.string("attribution.style.simple")
        case .outlook: return AppLocalization.string("attribution.style.outlook")
        case .custom: return AppLocalization.string("attribution.style.custom")
        }
    }
}

nonisolated enum TicketTagPosition: String, Codable, CaseIterable, Sendable {
    case prefix
    case suffix
}

nonisolated struct AppSettingsData: Codable, Sendable, Equatable {
    var attributionStyle: AttributionStyle = .simple
    var customAttributionTemplate: String = "On {{date}}, {{sender_name}} <{{sender_email}}> (CC: {{cc}}) wrote regarding \"{{subject}}\":"

    var ticketTaggingEnabled: Bool = true
    var ticketTagPrefix: String = "TICKET"
    var ticketTagSeparator: String = " - "
    var ticketTagDigits: Int = 3
    var ticketTagPosition: TicketTagPosition = .prefix

    var autoCCEnabled: Bool = false
    var autoCCAddress: String = "support@acme.example"
    var autoCCSelfForMail: Bool = false

    var ticketDefaultReplyAll: Bool = true
    var ticketReplyDefaultNextStatus: TicketStatus = .open

    var blockRemoteImagesByDefault: Bool = true

    var defaultPOP3PollIntervalMinutes: Int = 5
    var defaultPOP3DeletePolicy: POP3DeletePolicy = .never
    var defaultPOP3DeleteAfterDays: Int = 14

    var agentDisplayName: String = "Support Agent"

    var threadSortNewestFirst: Bool = true
    var defaultSLAMinutes: Int = 180
    var undoSendDelaySeconds: Int = 5
    var isDemoModeEnabled: Bool = false
    var notificationsEnabled: Bool = true
    var showDockUnreadBadge: Bool = true
    var appLanguage: AppLanguage = .system

    var defaultEditorFontFamily: String = "Aptos"
    var defaultEditorFontSizePt: Double = 12.0
    var defaultEditorLineHeight: Double = 1.5
    var editorSpellCheckEnabled: Bool = true
    var linkedThreadLabelPresets: [String] = ["Vendor", "RMA", "Distributor", "Internal", "Logistics"]

    var editorFontFamilyCSS: String {
        Self.cssFontFamily(for: defaultEditorFontFamily)
    }

    var editorFontSizePtCSS: String {
        Self.cssFontSizePt(defaultEditorFontSizePt)
    }

    var editorLineHeightCSS: String {
        Self.cssLineHeight(defaultEditorLineHeight)
    }

    var editorBodyInlineStyle: String {
        "font-family: \(editorFontFamilyCSS); font-size: \(editorFontSizePtCSS); line-height: \(editorLineHeightCSS);"
    }

    static func cssFontFamily(for family: String) -> String {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "System Font" {
            return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', Helvetica, Arial, sans-serif"
        }
        let escaped = trimmed
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
        return "'\(escaped)', Calibri, -apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif"
    }

    static func cssFontSizePt(_ pt: Double) -> String {
        let clamped = min(max(pt, 6), 144)
        let rounded = (clamped * 2).rounded() / 2
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))pt"
        }
        return String(format: "%.1fpt", rounded)
    }

    static func formattedFontSizeLabel(_ pt: Double) -> String {
        let clamped = min(max(pt, 6), 144)
        let rounded = (clamped * 2).rounded() / 2
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded)) pt"
        }
        return String(format: "%.1f pt", rounded)
    }

    static func cssLineHeight(_ lineHeight: Double) -> String {
        let clamped = min(max(lineHeight, 1.0), 3.0)
        let formatted = String(format: "%.2f", clamped)
        if formatted.hasSuffix("0") {
            return String(formatted.dropLast())
        }
        return formatted
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attributionStyle = try c.decodeIfPresent(AttributionStyle.self, forKey: .attributionStyle) ?? .simple
        customAttributionTemplate = try c.decodeIfPresent(String.self, forKey: .customAttributionTemplate) ?? "On {{date}}, {{sender_name}} <{{sender_email}}> (CC: {{cc}}) wrote regarding \"{{subject}}\":"
        ticketTaggingEnabled = try c.decodeIfPresent(Bool.self, forKey: .ticketTaggingEnabled) ?? true
        ticketTagPrefix = try c.decodeIfPresent(String.self, forKey: .ticketTagPrefix) ?? "TICKET"
        ticketTagSeparator = try c.decodeIfPresent(String.self, forKey: .ticketTagSeparator) ?? " - "
        ticketTagDigits = try c.decodeIfPresent(Int.self, forKey: .ticketTagDigits) ?? 3
        ticketTagPosition = try c.decodeIfPresent(TicketTagPosition.self, forKey: .ticketTagPosition) ?? .prefix
        autoCCEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCCEnabled) ?? false
        autoCCAddress = try c.decodeIfPresent(String.self, forKey: .autoCCAddress) ?? "support@acme.example"
        autoCCSelfForMail = try c.decodeIfPresent(Bool.self, forKey: .autoCCSelfForMail) ?? false
        ticketDefaultReplyAll = try c.decodeIfPresent(Bool.self, forKey: .ticketDefaultReplyAll) ?? true
        ticketReplyDefaultNextStatus = try c.decodeIfPresent(TicketStatus.self, forKey: .ticketReplyDefaultNextStatus) ?? .open
        blockRemoteImagesByDefault = try c.decodeIfPresent(Bool.self, forKey: .blockRemoteImagesByDefault) ?? true
        defaultPOP3PollIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultPOP3PollIntervalMinutes) ?? 5
        defaultPOP3DeletePolicy = try c.decodeIfPresent(POP3DeletePolicy.self, forKey: .defaultPOP3DeletePolicy) ?? .never
        defaultPOP3DeleteAfterDays = try c.decodeIfPresent(Int.self, forKey: .defaultPOP3DeleteAfterDays) ?? 14
        agentDisplayName = try c.decodeIfPresent(String.self, forKey: .agentDisplayName) ?? "Support Agent"
        threadSortNewestFirst = try c.decodeIfPresent(Bool.self, forKey: .threadSortNewestFirst) ?? true
        defaultSLAMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultSLAMinutes) ?? 180
        undoSendDelaySeconds = try c.decodeIfPresent(Int.self, forKey: .undoSendDelaySeconds) ?? 5
        isDemoModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .isDemoModeEnabled) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        showDockUnreadBadge = try c.decodeIfPresent(Bool.self, forKey: .showDockUnreadBadge) ?? true
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        defaultEditorFontFamily = try c.decodeIfPresent(String.self, forKey: .defaultEditorFontFamily) ?? "Aptos"
        defaultEditorFontSizePt = try c.decodeIfPresent(Double.self, forKey: .defaultEditorFontSizePt) ?? 12.0
        defaultEditorLineHeight = try c.decodeIfPresent(Double.self, forKey: .defaultEditorLineHeight) ?? 1.5
        editorSpellCheckEnabled = try c.decodeIfPresent(Bool.self, forKey: .editorSpellCheckEnabled) ?? true
        let decodedPresets = try c.decodeIfPresent([String].self, forKey: .linkedThreadLabelPresets)
        linkedThreadLabelPresets = (decodedPresets?.isEmpty == false) ? decodedPresets! : ["Vendor", "RMA", "Distributor", "Internal", "Logistics"]
    }
}

@Observable
@MainActor
final class SettingsStore {
    private let userDefaults: UserDefaults
    private let storageKey = "pl.unoverse.MailZ.settings.v1"

    var data: AppSettingsData {
        didSet {
            AppLocalization.setLanguage(data.appLanguage)
            Self.syncAppleLanguages(data.appLanguage, userDefaults: userDefaults)
            persist()
        }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        if let rawData = userDefaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(AppSettingsData.self, from: rawData) {
            self.data = decoded
        } else {
            self.data = AppSettingsData()
        }
        AppLocalization.setLanguage(self.data.appLanguage)
        Self.syncAppleLanguages(self.data.appLanguage, userDefaults: userDefaults)
    }

    private func persist() {
        if let encoded = try? JSONEncoder().encode(data) {
            userDefaults.set(encoded, forKey: storageKey)
        }
    }

    private static func syncAppleLanguages(_ language: AppLanguage, userDefaults: UserDefaults) {
        switch language {
        case .system:
            userDefaults.removeObject(forKey: "AppleLanguages")
        case .polish:
            userDefaults.set(["pl"], forKey: "AppleLanguages")
        case .english:
            userDefaults.set(["en"], forKey: "AppleLanguages")
        }
    }
}
