import AppKit
import Foundation
import Observation

nonisolated enum ExcelSerwisyColumn: String, CaseIterable, Identifiable, Hashable, Sendable {
    case rmaNumber
    case status
    case client
    case deviceName
    case serialIn
    case serialOut
    case receivedDate
    case shippedDate
    case trackingToClient
    case notesInternal
    case notesCrs
    case faultDescription
    case faultConfirmed
    case externalService
    case externalRma
    case sentExternalDate
    case trackingToExternal
    case returnedExternalDate

    var id: String { rawValue }

    var headerTitle: String {
        switch self {
        case .rmaNumber: return "Nr RMA"
        case .status: return "Status naprawy"
        case .client: return "Klient"
        case .deviceName: return "Nazwa urządzenia"
        case .serialIn: return "Nr seryjny przyjęty"
        case .serialOut: return "Nr seryjny wydany"
        case .receivedDate: return "Data przyjęcia"
        case .shippedDate: return "Data wydania"
        case .trackingToClient: return "List do klienta"
        case .notesInternal: return "Uwagi (wewnętrzne)"
        case .notesCrs: return "Uwagi (na CRS)"
        case .faultDescription: return "Zgłoszona usterka"
        case .faultConfirmed: return "Potwierdzona"
        case .externalService: return "Serwis zewn."
        case .externalRma: return "RMA zewn."
        case .sentExternalDate: return "Wysłano zewn."
        case .trackingToExternal: return "List zewn."
        case .returnedExternalDate: return "Powrót zewn."
        }
    }

    var columnLetter: String {
        switch self {
        case .rmaNumber: return "A"
        case .status: return "B"
        case .client: return "C"
        case .deviceName: return "D"
        case .serialIn: return "E"
        case .serialOut: return "F"
        case .receivedDate: return "G"
        case .shippedDate: return "H"
        case .trackingToClient: return "I"
        case .notesInternal: return "J"
        case .notesCrs: return "K"
        case .faultDescription: return "L"
        case .faultConfirmed: return "M"
        case .externalService: return "N"
        case .externalRma: return "O"
        case .sentExternalDate: return "P"
        case .trackingToExternal: return "Q"
        case .returnedExternalDate: return "R"
        }
    }

    var width: CGFloat {
        switch self {
        case .rmaNumber: return 126
        case .status: return 224
        case .client: return 138
        case .deviceName: return 164
        case .serialIn: return 168
        case .serialOut: return 168
        case .receivedDate, .shippedDate, .sentExternalDate, .returnedExternalDate: return 108
        case .trackingToClient, .trackingToExternal: return 152
        case .notesInternal, .notesCrs, .faultDescription: return 225
        case .faultConfirmed: return 104
        case .externalService: return 124
        case .externalRma: return 140
        }
    }

    var isMonospaced: Bool {
        switch self {
        case .rmaNumber, .serialIn, .serialOut, .trackingToClient, .trackingToExternal, .externalRma,
             .receivedDate, .shippedDate, .sentExternalDate, .returnedExternalDate:
            return true
        default:
            return false
        }
    }

    func value(in record: RMABridgeRecord) -> String {
        switch self {
        case .rmaNumber: return record.rmaNumber
        case .status: return record.status
        case .client: return record.client
        case .deviceName: return record.deviceName
        case .serialIn: return record.serialIn
        case .serialOut: return record.serialOut
        case .receivedDate: return record.receivedDate ?? ""
        case .shippedDate: return record.shippedToClientDate ?? ""
        case .trackingToClient: return record.trackingToClient
        case .notesInternal: return record.notesInternal
        case .notesCrs: return record.notesCrs
        case .faultDescription: return record.faultDescription
        case .faultConfirmed: return record.faultConfirmed
        case .externalService: return record.externalService
        case .externalRma: return record.externalRma
        case .sentExternalDate: return record.sentExternalDate ?? ""
        case .trackingToExternal: return record.trackingToExternal
        case .returnedExternalDate: return record.returnedExternalDate ?? ""
        }
    }

    func applyingValue(_ rawValue: String, to patch: inout RMABridgeUpdateRequest) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .rmaNumber: break
        case .status: patch.status = trimmed
        case .client: patch.client = trimmed
        case .deviceName: patch.deviceName = trimmed
        case .serialIn: patch.serialIn = trimmed
        case .serialOut: patch.serialOut = trimmed
        case .receivedDate: patch.receivedDate = trimmed
        case .shippedDate: patch.shippedToClientDate = trimmed
        case .trackingToClient: patch.trackingToClient = trimmed
        case .notesInternal: patch.notesInternal = trimmed
        case .notesCrs: patch.notesCrs = trimmed
        case .faultDescription: patch.faultDescription = trimmed
        case .faultConfirmed: patch.faultConfirmed = trimmed
        case .externalService: patch.externalService = trimmed
        case .externalRma: patch.externalRma = trimmed
        case .sentExternalDate: patch.sentExternalDate = trimmed
        case .trackingToExternal: patch.trackingToExternal = trimmed
        case .returnedExternalDate: patch.returnedExternalDate = trimmed
        }
    }

    static func normalizedStatus(_ raw: String) -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return RMABridgeStatusCatalog.allowedStatuses.first {
            $0.compare(cleaned, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || $0.caseInsensitiveCompare(cleaned) == .orderedSame
        }
    }
}

nonisolated struct BulkColumnEditTarget: Identifiable, Hashable, Sendable {
    let id = UUID()
    let column: ExcelSerwisyColumn
    let records: [RMABridgeRecord]
}

nonisolated struct ExcelRMAUndoEntry: Sendable {
    let title: String
    let undoItems: [RMABridgeBulkUpdateItem]
    let redoItems: [RMABridgeBulkUpdateItem]
}

@Observable
@MainActor
final class ExcelRMATableController {
    var allRecords: [RMABridgeRecord] = [] {
        didSet { recomputeCaches(updateClients: true) }
    }
    private(set) var displayedRecords: [RMABridgeRecord] = []
    private(set) var distinctClients: [String] = []
    private(set) var dataRevision: Int = 0

    var health: RMABridgeHealth?
    var isLoading: Bool = false
    var isMutating: Bool = false
    var errorMessage: String?

    var searchText: String = "" {
        didSet {
            if oldValue != searchText { recomputeCaches(updateClients: false) }
        }
    }
    var statusFilter: String = "" {
        didSet {
            if oldValue != statusFilter { recomputeCaches(updateClients: false) }
        }
    }
    var clientFilter: String = "" {
        didSet {
            if oldValue != clientFilter { recomputeCaches(updateClients: false) }
        }
    }
    var sortColumn: ExcelSerwisyColumn = .rmaNumber {
        didSet {
            if oldValue != sortColumn { recomputeCaches(updateClients: false) }
        }
    }
    var sortAscending: Bool = false {
        didSet {
            if oldValue != sortAscending { recomputeCaches(updateClients: false) }
        }
    }

    // Selection state tracked by immutable Excel rowNumber & column enum.
    var selectedRowNumbers: Set<Int> = []
    var primaryRowNumber: Int?
    var selectedColumns: Set<ExcelSerwisyColumn> = [.rmaNumber]
    var activeColumn: ExcelSerwisyColumn = .rmaNumber

    // Sheet triggers shared between the window top toolbar and ExcelRMAModuleView.
    var showCreateSheet: Bool = false
    var showReceiveScanSheet: Bool = false
    var showReceiveExternalScanSheet: Bool = false
    var editingRowRecord: RMABridgeRecord?
    var receivingExternalRecord: RMABridgeRecord?
    var txtRecord: RMABridgeRecord?
    var crsClientTarget: String?
    var closeClientTarget: String?
    var bulkEditTarget: BulkColumnEditTarget?

    private(set) var undoStack: [ExcelRMAUndoEntry] = []
    private(set) var redoStack: [ExcelRMAUndoEntry] = []

    var canUndo: Bool {
        !undoStack.isEmpty && !isMutating
    }

    var canRedo: Bool {
        !redoStack.isEmpty && !isMutating
    }

    var undoActionTitle: String? {
        undoStack.last?.title
    }

    var redoActionTitle: String? {
        redoStack.last?.title
    }

    var selectedRecords: [RMABridgeRecord] {
        displayedRecords.filter { selectedRowNumbers.contains($0.rowNumber) }
    }

    var primarySelectedRecord: RMABridgeRecord? {
        if let primaryRowNumber,
           let match = displayedRecords.first(where: { $0.rowNumber == primaryRowNumber }) ?? allRecords.first(where: { $0.rowNumber == primaryRowNumber }) {
            return match
        }
        return selectedRecords.first
    }

    var effectiveClientTarget: String? {
        if let rec = primarySelectedRecord, !rec.client.isEmpty {
            return rec.client
        }
        if !clientFilter.isEmpty {
            return clientFilter
        }
        return nil
    }

    private func recomputeCaches(updateClients: Bool) {
        if updateClients {
            distinctClients = Array(Set(allRecords.map(\.client).filter { !$0.isEmpty })).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }

        var result = allRecords
        if !statusFilter.isEmpty {
            result = result.filter { $0.status == statusFilter }
        }
        if !clientFilter.isEmpty {
            result = result.filter { $0.client.localizedCaseInsensitiveCompare(clientFilter) == .orderedSame }
        }
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            result = result.filter { rec in
                ExcelSerwisyColumn.allCases.contains { col in
                    col.value(in: rec).lowercased().contains(needle)
                }
            }
        }

        result.sort { lhs, rhs in
            if sortColumn == .rmaNumber {
                if lhs.rmaBase != rhs.rmaBase {
                    return sortAscending ? (lhs.rmaBase < rhs.rmaBase) : (lhs.rmaBase > rhs.rmaBase)
                }
                return lhs.rmaSuffix < rhs.rmaSuffix
            }
            let lv = sortColumn.value(in: lhs)
            let rv = sortColumn.value(in: rhs)
            if lv.isEmpty != rv.isEmpty {
                return !lv.isEmpty
            }
            let cmp = lv.localizedStandardCompare(rv)
            if cmp != .orderedSame {
                return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
            if lhs.rmaBase != rhs.rmaBase {
                return lhs.rmaBase > rhs.rmaBase
            }
            return lhs.rmaSuffix < rhs.rmaSuffix
        }

        displayedRecords = result
        dataRevision &+= 1
    }

    func toggleSort(for column: ExcelSerwisyColumn) {
        if sortColumn == column {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = (column != .rmaNumber)
        }
    }

    func clearFilters() {
        searchText = ""
        statusFilter = ""
        clientFilter = ""
    }

    func selectSingleRow(_ record: RMABridgeRecord, column: ExcelSerwisyColumn? = nil) {
        selectedRowNumbers = [record.rowNumber]
        primaryRowNumber = record.rowNumber
        if let column {
            activeColumn = column
            selectedColumns = [column]
        }
    }

    func replaceRecordsInMemory(_ updatedRecords: [RMABridgeRecord]) {
        guard !updatedRecords.isEmpty else { return }
        var copy = allRecords
        for updated in updatedRecords {
            if let idx = copy.firstIndex(where: { $0.rowNumber == updated.rowNumber }) {
                copy[idx] = updated
            } else if let idx = copy.firstIndex(where: { $0.rmaNumber == updated.rmaNumber }) {
                copy[idx] = updated
            }
        }
        allRecords = copy
    }

    static func todayISOString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    func recordUndo(title: String, before: [RMABridgeRecord], after: [RMABridgeRecord]) {
        let beforeByRow = Dictionary(before.map { ($0.rowNumber, $0) }, uniquingKeysWith: { first, _ in first })
        var undoItems: [RMABridgeBulkUpdateItem] = []
        var redoItems: [RMABridgeBulkUpdateItem] = []

        for afterRec in after {
            guard let beforeRec = beforeByRow[afterRec.rowNumber], beforeRec != afterRec else { continue }
            var undoPatch = RMABridgeUpdateRequest()
            var redoPatch = RMABridgeUpdateRequest()
            var undoNewRma: String?
            var redoNewRma: String?
            var hasDiff = false

            for col in ExcelSerwisyColumn.allCases {
                let oldVal = col.value(in: beforeRec)
                let newVal = col.value(in: afterRec)
                guard oldVal != newVal else { continue }
                hasDiff = true
                if col == .rmaNumber {
                    undoNewRma = oldVal
                    redoNewRma = newVal
                } else {
                    col.applyingValue(oldVal, to: &undoPatch)
                    col.applyingValue(newVal, to: &redoPatch)
                }
            }

            guard hasDiff else { continue }
            undoItems.append(RMABridgeBulkUpdateItem(
                rowNumber: afterRec.rowNumber,
                rmaNumber: afterRec.rmaNumber,
                newRmaNumber: undoNewRma,
                patch: undoPatch
            ))
            redoItems.append(RMABridgeBulkUpdateItem(
                rowNumber: beforeRec.rowNumber,
                rmaNumber: beforeRec.rmaNumber,
                newRmaNumber: redoNewRma,
                patch: redoPatch
            ))
        }

        guard !undoItems.isEmpty else { return }
        undoStack.append(ExcelRMAUndoEntry(title: title, undoItems: undoItems, redoItems: redoItems))
        if undoStack.count > 50 {
            undoStack.removeFirst(undoStack.count - 50)
        }
        redoStack.removeAll()
    }

    func undo(env: AppEnvironment) async {
        guard !isMutating, let entry = undoStack.popLast() else { return }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let res = try await env.rmaBridge.bulkUpdateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeBulkUpdateRequest(items: entry.undoItems)
            )
            replaceRecordsInMemory(res.updated)
            redoStack.append(entry)
            env.statusBannerMessage = "Cofnięto: \(entry.title)."
        } catch {
            undoStack.append(entry)
            errorMessage = error.localizedDescription
        }
    }

    func redo(env: AppEnvironment) async {
        guard !isMutating, let entry = redoStack.popLast() else { return }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let res = try await env.rmaBridge.bulkUpdateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeBulkUpdateRequest(items: entry.redoItems)
            )
            replaceRecordsInMemory(res.updated)
            undoStack.append(entry)
            env.statusBannerMessage = "Ponowiono: \(entry.title)."
        } catch {
            redoStack.append(entry)
            errorMessage = error.localizedDescription
        }
    }

    func insertTodayDate(
        env: AppEnvironment,
        records: [RMABridgeRecord],
        columns: [ExcelSerwisyColumn]
    ) async {
        let targetCols = columns.filter { $0 != .status }
        guard !records.isEmpty, !targetCols.isEmpty else {
            if !records.isEmpty {
                env.statusBannerMessage = "Zaznacz komórkę poza kolumną Status, aby wstawić dzisiejszą datę."
            }
            return
        }

        let today = Self.todayISOString()
        let beforeRecords = records
        let items: [RMABridgeBulkUpdateItem] = records.map { rec in
            var patch = RMABridgeUpdateRequest()
            var newRma: String?
            for col in targetCols {
                if col == .rmaNumber {
                    newRma = today
                } else {
                    col.applyingValue(today, to: &patch)
                }
            }
            return RMABridgeBulkUpdateItem(
                rowNumber: rec.rowNumber,
                rmaNumber: rec.rmaNumber,
                newRmaNumber: newRma,
                patch: patch
            )
        }

        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let res = try await env.rmaBridge.bulkUpdateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeBulkUpdateRequest(items: items)
            )
            replaceRecordsInMemory(res.updated)
            recordUndo(title: "Dzisiejsza data (\(today))", before: beforeRecords, after: res.updated)
            env.statusBannerMessage = "Wstawiono datę \(today) w \(res.updatedCount) wierszach."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadData(env: AppEnvironment, fresh: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let baseURL = env.settingsStore.data.rmaBridgeBaseURL
        do {
            async let healthTask = env.rmaBridge.health(baseURL: baseURL)
            async let listTask = env.rmaBridge.listRMA(baseURL: baseURL, limit: 500, fresh: fresh)
            let (h, l) = try await (healthTask, listTask)
            health = h
            allRecords = l.items
            if primaryRowNumber == nil, let first = displayedRecords.first {
                selectedRowNumbers = [first.rowNumber]
                primaryRowNumber = first.rowNumber
                selectedColumns = [.rmaNumber]
                activeColumn = .rmaNumber
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateSingleCell(
        env: AppEnvironment,
        record: RMABridgeRecord,
        column: ExcelSerwisyColumn,
        newValue: String
    ) async {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard column.value(in: record) != trimmed else { return }

        if column == .rmaNumber {
            guard !trimmed.isEmpty else {
                errorMessage = "Nr RMA nie może być pusty."
                return
            }
        }

        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            if column == .rmaNumber {
                let item = RMABridgeBulkUpdateItem(
                    rowNumber: record.rowNumber,
                    rmaNumber: record.rmaNumber,
                    newRmaNumber: trimmed,
                    patch: RMABridgeUpdateRequest()
                )
                let res = try await env.rmaBridge.bulkUpdateRMA(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    payload: RMABridgeBulkUpdateRequest(items: [item])
                )
                replaceRecordsInMemory(res.updated)
                recordUndo(title: "Edycja: \(column.headerTitle)", before: [record], after: res.updated)
                env.statusBannerMessage = "Zmieniono Nr RMA: \(record.rmaNumber) -> \(trimmed)."
            } else {
                var patch = RMABridgeUpdateRequest()
                column.applyingValue(trimmed, to: &patch)
                let updated = try await env.rmaBridge.updateRMA(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    rmaNumber: record.rmaNumber,
                    patch: patch
                )
                replaceRecordsInMemory([updated])
                recordUndo(title: "Edycja: \(column.headerTitle)", before: [record], after: [updated])
                env.statusBannerMessage = "Zaktualizowano \(record.rmaNumber) (\(column.headerTitle))."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateStatus(env: AppEnvironment, targetRecords: [RMABridgeRecord], newStatus: String) async {
        let changed = targetRecords.filter { $0.status != newStatus }
        guard !changed.isEmpty else { return }

        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            if changed.count == 1, let single = changed.first {
                let updated = try await env.rmaBridge.updateRMA(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    rmaNumber: single.rmaNumber,
                    patch: RMABridgeUpdateRequest(status: newStatus)
                )
                replaceRecordsInMemory([updated])
                recordUndo(title: "Zmiana statusu -> \(newStatus)", before: [single], after: [updated])
                env.statusBannerMessage = "Zmieniono status \(single.rmaNumber) -> \(newStatus)."
            } else {
                let items = changed.map { rec in
                    RMABridgeBulkUpdateItem(
                        rowNumber: rec.rowNumber,
                        rmaNumber: rec.rmaNumber,
                        newRmaNumber: nil,
                        patch: RMABridgeUpdateRequest(status: newStatus)
                    )
                }
                let res = try await env.rmaBridge.bulkUpdateRMA(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    payload: RMABridgeBulkUpdateRequest(items: items)
                )
                replaceRecordsInMemory(res.updated)
                recordUndo(title: "Zmiana statusu (\(res.updatedCount) poz.)", before: changed, after: res.updated)
                env.statusBannerMessage = "Zmieniono status w \(res.updatedCount) wierszach -> \(newStatus)."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyBulkSingleValue(
        env: AppEnvironment,
        records: [RMABridgeRecord],
        column: ExcelSerwisyColumn,
        newValue: String
    ) async {
        guard !records.isEmpty else { return }
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)

        if column == .rmaNumber && trimmed.isEmpty {
            errorMessage = "Nr RMA nie może być pusty."
            return
        }

        var normalizedStatus: String?
        if column == .status {
            guard let resolved = ExcelSerwisyColumn.normalizedStatus(trimmed) else {
                errorMessage = "Nieobsługiwany status: \(trimmed)"
                return
            }
            normalizedStatus = resolved
        }

        let items: [RMABridgeBulkUpdateItem] = records.map { rec in
            var patch = RMABridgeUpdateRequest()
            if column != .rmaNumber {
                column.applyingValue(normalizedStatus ?? trimmed, to: &patch)
            }
            return RMABridgeBulkUpdateItem(
                rowNumber: rec.rowNumber,
                rmaNumber: rec.rmaNumber,
                newRmaNumber: column == .rmaNumber ? trimmed : nil,
                patch: patch
            )
        }

        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let res = try await env.rmaBridge.bulkUpdateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeBulkUpdateRequest(items: items)
            )
            replaceRecordsInMemory(res.updated)
            recordUndo(title: "Masowa edycja: \(column.headerTitle)", before: records, after: res.updated)
            env.statusBannerMessage = "Zaktualizowano '\(column.headerTitle)' w \(res.updatedCount) wierszach."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Parses TSV/multiline Excel clipboard matrix and applies values to selected rows/columns or downward from anchor.
    func pasteClipboardMatrix(
        env: AppEnvironment,
        rawText: String,
        selectedVisibleRowIndices: [Int],
        anchorVisibleRowIndex: Int,
        selectedColumnIndices: [Int],
        anchorColumnIndex: Int
    ) async {
        let matrix = Self.parseClipboardMatrix(rawText)
        guard !matrix.isEmpty else { return }

        let allCols = ExcelSerwisyColumn.allCases
        let visibleRows = displayedRecords
        guard !visibleRows.isEmpty else { return }

        let clipRowCount = matrix.count
        let clipColCount = matrix.map(\.count).max() ?? 1

        // Determine target row indices in displayedRecords.
        let targetRowIndices: [Int]
        if clipRowCount == 1 {
            // Single clipboard row fills every selected row (or anchor row).
            if selectedVisibleRowIndices.isEmpty {
                targetRowIndices = [anchorVisibleRowIndex]
            } else {
                targetRowIndices = selectedVisibleRowIndices
            }
        } else if selectedVisibleRowIndices.count > 1 {
            // Multiple rows selected (e.g., 4 rows in Nr RMA column) + N clipboard lines -> 1-to-1 mapping across selected rows.
            targetRowIndices = Array(selectedVisibleRowIndices.prefix(clipRowCount))
        } else {
            // Single row selected -> paste downward N consecutive rows from anchor.
            let endIdx = min(visibleRows.count, anchorVisibleRowIndex + clipRowCount)
            targetRowIndices = Array(anchorVisibleRowIndex..<endIdx)
        }

        // Determine target column indices.
        let targetColumnIndices: [Int]
        if clipColCount == 1 {
            if selectedColumnIndices.isEmpty {
                targetColumnIndices = [anchorColumnIndex]
            } else {
                targetColumnIndices = selectedColumnIndices
            }
        } else {
            let endCol = min(allCols.count, anchorColumnIndex + clipColCount)
            targetColumnIndices = Array(anchorColumnIndex..<endCol)
        }

        guard !targetRowIndices.isEmpty, !targetColumnIndices.isEmpty else { return }

        var itemsByRowNumber: [Int: RMABridgeBulkUpdateItem] = [:]
        var orderedRowNumbers: [Int] = []
        var updatedCellCount = 0

        var beforeRecords: [RMABridgeRecord] = []
        for (rOffset, visRowIdx) in targetRowIndices.enumerated() {
            guard visRowIdx >= 0 && visRowIdx < visibleRows.count else { continue }
            let record = visibleRows[visRowIdx]
            let srcRow = matrix[min(rOffset, matrix.count - 1)]

            if itemsByRowNumber[record.rowNumber] == nil {
                beforeRecords.append(record)
            }

            var item = itemsByRowNumber[record.rowNumber] ?? RMABridgeBulkUpdateItem(
                rowNumber: record.rowNumber,
                rmaNumber: record.rmaNumber,
                newRmaNumber: nil,
                patch: RMABridgeUpdateRequest()
            )

            for (cOffset, colIdx) in targetColumnIndices.enumerated() {
                guard colIdx >= 0 && colIdx < allCols.count else { continue }
                let col = allCols[colIdx]
                let rawCell = srcRow[min(cOffset, srcRow.count - 1)]
                let cleaned = rawCell.trimmingCharacters(in: .whitespacesAndNewlines)

                if col == .rmaNumber {
                    if cleaned.isEmpty {
                        errorMessage = "Nie można wkleić pustej wartości do kolumny Nr RMA (wiersz \(record.rowNumber))."
                        return
                    }
                    item.newRmaNumber = cleaned
                    updatedCellCount += 1
                } else if col == .status {
                    guard let validStatus = ExcelSerwisyColumn.normalizedStatus(cleaned) else {
                        errorMessage = "Niepoprawny status przy wklejaniu: '\(cleaned)'."
                        return
                    }
                    item.patch.status = validStatus
                    updatedCellCount += 1
                } else {
                    col.applyingValue(cleaned, to: &item.patch)
                    updatedCellCount += 1
                }
            }

            if itemsByRowNumber[record.rowNumber] == nil {
                orderedRowNumbers.append(record.rowNumber)
            }
            itemsByRowNumber[record.rowNumber] = item
        }

        let payloadItems = orderedRowNumbers.compactMap { itemsByRowNumber[$0] }
        guard !payloadItems.isEmpty else { return }

        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let res = try await env.rmaBridge.bulkUpdateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeBulkUpdateRequest(items: payloadItems)
            )
            replaceRecordsInMemory(res.updated)
            recordUndo(title: "Wklejenie (\(updatedCellCount) kom.)", before: beforeRecords, after: res.updated)
            env.statusBannerMessage = "Wklejono \(updatedCellCount) kom. w \(res.updatedCount) wierszach w Excelu."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func parseClipboardMatrix(_ rawText: String) -> [[String]] {
        var normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if normalized.hasSuffix("\n") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty else { return [] }
        return normalized.components(separatedBy: "\n").map { line in
            line.components(separatedBy: "\t")
        }
    }

    func markReceived(env: AppEnvironment, record: RMABridgeRecord) async {
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let updated = try await env.rmaBridge.receiveRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeReceiveRequest(rmaNumber: record.rmaNumber)
            )
            replaceRecordsInMemory([updated])
            recordUndo(title: "Przyjęcie: \(record.rmaNumber)", before: [record], after: [updated])
            env.statusBannerMessage = "Przyjęto \(record.rmaNumber) do serwisu."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func lookupMissingPNs(env: AppEnvironment) async {
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let missingSerials = allRecords
                .filter { $0.deviceName.isEmpty && !$0.serialIn.isEmpty }
                .map(\.serialIn)
            let res = try await env.rmaBridge.lookupPN(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeLookupPnRequest(serials: missingSerials, applyToSheet: true, includeOldWorkbook: false)
            )
            env.statusBannerMessage = "Uzupełniono Part Number w \(res.appliedRows) wierszach."
            await reloadData(env: env, fresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncExchangesForSelection(env: AppEnvironment) async {
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        let selected = selectedRecords
        let targetRmas: [String]? = selected.isEmpty ? nil : selected.map(\.rmaNumber)
        let targetClient = primarySelectedRecord?.client ?? (clientFilter.isEmpty ? nil : clientFilter)
        do {
            let res = try await env.rmaBridge.syncExchanges(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeSyncExchangesRequest(client: targetClient, rmaNumbers: targetRmas, todayOnly: targetRmas == nil)
            )
            env.statusBannerMessage = "Numery_seryjne: zaktualizowano \(res.updatedCount), duplikaty: \(res.duplicates.count), brak: \(res.notFound.count)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openMatchingTicketInMailZ(env: AppEnvironment, record: RMABridgeRecord) async {
        let queries = [record.rmaBase, record.rmaNumber, record.serialIn].filter { !$0.isEmpty }
        for q in queries {
            if let matches = try? await env.ticketRepository.fetchTicketListItems(searchQuery: q, limit: 1),
               let first = matches.first {
                env.activeModule = .mail
                env.sidebarSelection = .allTickets
                env.selectedTicketId = first.ticket.id
                env.selectedThreadId = first.ticket.threadId
                return
            }
        }
        env.statusBannerMessage = "Nie znaleziono pasującego ticketu dla \(record.rmaNumber) w MailZ."
    }
}
