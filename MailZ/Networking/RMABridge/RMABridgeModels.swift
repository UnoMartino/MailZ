import AppKit
import Foundation
import SwiftUI

nonisolated enum RMABridgeStatusCatalog {
    static let allowedStatuses: [String] = [
        "Oczekuje na przyjecie",
        "Przyjeto do serwisu",
        "Sprawdzono zgłoszoną usterkę",
        "Wysłane do serwisu zewnętrznego",
        "Oczekuje na decyzję klienta",
        "Gotowe do odbioru",
        "Zakonczone",
        "Uwaga",
        "Oczekuje na przyjecie (CS)"
    ]

    static func badgeColor(for status: String) -> Color {
        switch status {
        case "Zakonczone":
            return .green
        case "Gotowe do odbioru":
            return .mint
        case "Przyjeto do serwisu":
            return .orange
        case "Wysłane do serwisu zewnętrznego":
            return .cyan
        case "Sprawdzono zgłoszoną usterkę":
            return .purple
        case "Oczekuje na decyzję klienta":
            return .yellow
        case "Uwaga":
            return .red
        case "Oczekuje na przyjecie", "Oczekuje na przyjecie (CS)":
            return .secondary
        default:
            return .gray
        }
    }

    static func nsBadgeColor(for status: String) -> NSColor {
        switch status {
        case "Zakonczone":
            return .systemGreen
        case "Gotowe do odbioru":
            return .systemMint
        case "Przyjeto do serwisu":
            return .systemOrange
        case "Wysłane do serwisu zewnętrznego":
            return .systemCyan
        case "Sprawdzono zgłoszoną usterkę":
            return .systemPurple
        case "Oczekuje na decyzję klienta":
            return .systemYellow
        case "Uwaga":
            return .systemRed
        case "Oczekuje na przyjecie", "Oczekuje na przyjecie (CS)":
            return .secondaryLabelColor
        default:
            return .systemGray
        }
    }
}

nonisolated struct RMABridgeHealth: Codable, Sendable, Equatable {
    var status: String
    var excelConnected: Bool
    var excelVersion: String?
    var serwisowyOpen: Bool
    var serwisowyAutosave: Bool?
    var serwisowyReadonly: Bool?
    var numerySeryjneOpen: Bool
    var numerySeryjneStareOpen: Bool
    var crsDirAccessible: Bool
    var crsOutputAccessible: Bool
    var rowCount: Int
    var error: String?

    enum CodingKeys: String, CodingKey {
        case status
        case excelConnected = "excel_connected"
        case excelVersion = "excel_version"
        case serwisowyOpen = "serwisowy_open"
        case serwisowyAutosave = "serwisowy_autosave"
        case serwisowyReadonly = "serwisowy_readonly"
        case numerySeryjneOpen = "numery_seryjne_open"
        case numerySeryjneStareOpen = "numery_seryjne_stare_open"
        case crsDirAccessible = "crs_dir_accessible"
        case crsOutputAccessible = "crs_output_accessible"
        case rowCount = "row_count"
        case error
    }
}

nonisolated struct RMABridgeRecord: Identifiable, Codable, Hashable, Sendable {
    var id: String { rmaNumber }

    var rowNumber: Int
    var rmaNumber: String
    var rmaBase: String
    var rmaSuffix: Int
    var status: String
    var client: String
    var deviceName: String
    var serialIn: String
    var serialOut: String
    var receivedDate: String?
    var shippedToClientDate: String?
    var trackingToClient: String
    var notesInternal: String
    var notesCrs: String
    var faultDescription: String
    var faultConfirmed: String
    var externalService: String
    var externalRma: String
    var sentExternalDate: String?
    var trackingToExternal: String
    var returnedExternalDate: String?
    var txtFilename: String?

    enum CodingKeys: String, CodingKey {
        case rowNumber = "row_number"
        case rmaNumber = "rma_number"
        case rmaBase = "rma_base"
        case rmaSuffix = "rma_suffix"
        case status
        case client
        case deviceName = "device_name"
        case serialIn = "serial_in"
        case serialOut = "serial_out"
        case receivedDate = "received_date"
        case shippedToClientDate = "shipped_to_client_date"
        case trackingToClient = "tracking_to_client"
        case notesInternal = "notes_internal"
        case notesCrs = "notes_crs"
        case faultDescription = "fault_description"
        case faultConfirmed = "fault_confirmed"
        case externalService = "external_service"
        case externalRma = "external_rma"
        case sentExternalDate = "sent_external_date"
        case trackingToExternal = "tracking_to_external"
        case returnedExternalDate = "returned_external_date"
        case txtFilename = "txt_filename"
    }
}

nonisolated struct RMABridgeListResponse: Codable, Sendable {
    var items: [RMABridgeRecord]
    var totalMatched: Int
    var allowedStatuses: [String]

    enum CodingKeys: String, CodingKey {
        case items
        case totalMatched = "total_matched"
        case allowedStatuses = "allowed_statuses"
    }
}

nonisolated struct RMABridgeCreateItemInput: Codable, Sendable {
    var deviceName: String?
    var serialIn: String?
    var faultDescription: String?
    var notesInternal: String?
    var notesCrs: String?

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case serialIn = "serial_in"
        case faultDescription = "fault_description"
        case notesInternal = "notes_internal"
        case notesCrs = "notes_crs"
    }
}

nonisolated struct RMABridgeCreateRequest: Codable, Sendable {
    var count: Int = 1
    var client: String?
    var deviceName: String?
    var serialIn: String?
    var faultDescription: String?
    var notesInternal: String?
    var notesCrs: String?
    var externalService: String?
    var externalRma: String?
    var status: String?
    var autoLookupPn: Bool = true
    var items: [RMABridgeCreateItemInput]?

    enum CodingKeys: String, CodingKey {
        case count
        case client
        case deviceName = "device_name"
        case serialIn = "serial_in"
        case faultDescription = "fault_description"
        case notesInternal = "notes_internal"
        case notesCrs = "notes_crs"
        case externalService = "external_service"
        case externalRma = "external_rma"
        case status
        case autoLookupPn = "auto_lookup_pn"
        case items
    }
}

nonisolated struct RMABridgeCreateResponse: Codable, Sendable {
    var rmaBase: String
    var created: [RMABridgeRecord]

    enum CodingKeys: String, CodingKey {
        case rmaBase = "rma_base"
        case created
    }
}

nonisolated struct RMABridgeUpdateRequest: Codable, Sendable {
    var status: String?
    var client: String?
    var deviceName: String?
    var serialIn: String?
    var serialOut: String?
    var receivedDate: String?
    var shippedToClientDate: String?
    var trackingToClient: String?
    var notesInternal: String?
    var notesCrs: String?
    var faultDescription: String?
    var faultConfirmed: String?
    var externalService: String?
    var externalRma: String?
    var sentExternalDate: String?
    var trackingToExternal: String?
    var returnedExternalDate: String?

    enum CodingKeys: String, CodingKey {
        case status
        case client
        case deviceName = "device_name"
        case serialIn = "serial_in"
        case serialOut = "serial_out"
        case receivedDate = "received_date"
        case shippedToClientDate = "shipped_to_client_date"
        case trackingToClient = "tracking_to_client"
        case notesInternal = "notes_internal"
        case notesCrs = "notes_crs"
        case faultDescription = "fault_description"
        case faultConfirmed = "fault_confirmed"
        case externalService = "external_service"
        case externalRma = "external_rma"
        case sentExternalDate = "sent_external_date"
        case trackingToExternal = "tracking_to_external"
        case returnedExternalDate = "returned_external_date"
    }
}

nonisolated struct RMABridgeBulkUpdateItem: Codable, Sendable {
    var rowNumber: Int?
    var rmaNumber: String?
    var newRmaNumber: String?
    var patch: RMABridgeUpdateRequest

    enum CodingKeys: String, CodingKey {
        case rowNumber = "row_number"
        case rmaNumber = "rma_number"
        case newRmaNumber = "new_rma_number"
        case patch
    }
}

nonisolated struct RMABridgeBulkUpdateRequest: Codable, Sendable {
    var items: [RMABridgeBulkUpdateItem]
}

nonisolated struct RMABridgeBulkUpdateResponse: Codable, Sendable {
    var updated: [RMABridgeRecord]
    var updatedCount: Int

    enum CodingKeys: String, CodingKey {
        case updated
        case updatedCount = "updated_count"
    }
}

nonisolated struct RMABridgeReceiveRequest: Codable, Sendable {
    var serialIn: String?
    var rmaNumber: String?
    var receivedDate: String?

    enum CodingKeys: String, CodingKey {
        case serialIn = "serial_in"
        case rmaNumber = "rma_number"
        case receivedDate = "received_date"
    }
}

nonisolated struct RMABridgeReceiveExternalRequest: Codable, Sendable {
    var externalRma: String?
    var rmaNumber: String?
    var serialOut: String?
    var returnedDate: String?

    enum CodingKeys: String, CodingKey {
        case externalRma = "external_rma"
        case rmaNumber = "rma_number"
        case serialOut = "serial_out"
        case returnedDate = "returned_date"
    }
}

nonisolated struct RMABridgeCloseClientRequest: Codable, Sendable {
    var client: String
    var trackingNumber: String
    var rmaNumbers: [String]?

    enum CodingKeys: String, CodingKey {
        case client
        case trackingNumber = "tracking_number"
        case rmaNumbers = "rma_numbers"
    }
}

nonisolated struct RMABridgeCloseClientResponse: Codable, Sendable {
    var updatedCount: Int
    var client: String
    var trackingNumber: String
    var updated: [RMABridgeRecord]

    enum CodingKeys: String, CodingKey {
        case updatedCount = "updated_count"
        case client
        case trackingNumber = "tracking_number"
        case updated
    }
}

nonisolated struct RMABridgeLookupPnRequest: Codable, Sendable {
    var serials: [String]
    var applyToSheet: Bool = false
    var includeOldWorkbook: Bool = false

    enum CodingKeys: String, CodingKey {
        case serials
        case applyToSheet = "apply_to_sheet"
        case includeOldWorkbook = "include_old_workbook"
    }
}

nonisolated struct RMABridgeLookupPnResponse: Codable, Sendable {
    var matches: [String: String]
    var missing: [String]
    var appliedRows: Int

    enum CodingKeys: String, CodingKey {
        case matches
        case missing
        case appliedRows = "applied_rows"
    }
}

nonisolated struct RMABridgeSyncExchangesRequest: Codable, Sendable {
    var client: String?
    var rmaNumbers: [String]?
    var todayOnly: Bool = true

    enum CodingKeys: String, CodingKey {
        case client
        case rmaNumbers = "rma_numbers"
        case todayOnly = "today_only"
    }
}

nonisolated struct RMABridgeSyncExchangesResponse: Codable, Sendable {
    var analyzedCount: Int
    var updatedCount: Int
    var duplicates: [String]
    var notFound: [[String: String]]

    enum CodingKeys: String, CodingKey {
        case analyzedCount = "analyzed_count"
        case updatedCount = "updated_count"
        case duplicates
        case notFound = "not_found"
    }
}

nonisolated struct RMABridgeGenerateCrsRequest: Codable, Sendable {
    var client: String
    var language: String = "PL"
    var rmaNumbers: [String]?

    enum CodingKeys: String, CodingKey {
        case client
        case language
        case rmaNumbers = "rma_numbers"
    }
}

nonisolated struct RMABridgeCrsInfo: Codable, Sendable, Equatable {
    var filename: String
    var pdfFilename: String?
    var crsNumber: String
    var client: String?
    var language: String
    var sizeBytes: Int
    var modifiedAt: String?
    var includedRmas: [String]

    var preferredAttachmentFilename: String {
        pdfFilename ?? filename
    }

    enum CodingKeys: String, CodingKey {
        case filename
        case pdfFilename = "pdf_filename"
        case crsNumber = "crs_number"
        case client
        case language
        case sizeBytes = "size_bytes"
        case modifiedAt = "modified_at"
        case includedRmas = "included_rmas"
    }
}

nonisolated struct RMABridgeCrsListResponse: Codable, Sendable {
    var items: [RMABridgeCrsInfo]
}

nonisolated struct RMABridgePrintCrsRequest: Codable, Sendable {
    var printerName: String?
    var copies: Int = 1

    enum CodingKeys: String, CodingKey {
        case printerName = "printer_name"
        case copies
    }
}

nonisolated struct RMABridgePrintCrsResponse: Codable, Sendable {
    var filename: String
    var printerName: String
    var copies: Int
    var status: String

    enum CodingKeys: String, CodingKey {
        case filename
        case printerName = "printer_name"
        case copies
        case status
    }
}

nonisolated struct RMABridgeTxtAttachment: Codable, Sendable, Equatable {
    var rmaNumber: String
    var filename: String
    var content: String
    var sizeBytes: Int
    var cellAddress: String?

    enum CodingKeys: String, CodingKey {
        case rmaNumber = "rma_number"
        case filename
        case content
        case sizeBytes = "size_bytes"
        case cellAddress = "cell_address"
    }
}

nonisolated struct RMABridgeTxtUploadRequest: Codable, Sendable {
    var filename: String
    var content: String
}
