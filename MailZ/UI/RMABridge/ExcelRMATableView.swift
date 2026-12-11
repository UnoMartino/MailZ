import AppKit
import SwiftUI

struct ExcelRMATableView: NSViewRepresentable {
    let controller: ExcelRMATableController
    let env: AppEnvironment

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, env: env)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let tableView = ExcelSpreadsheetTableView()
        tableView.coordinator = context.coordinator
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 30
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.backgroundColor = .textBackgroundColor
        tableView.selectionHighlightStyle = .none
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.allowsColumnSelection = false
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.focusRingType = .none

        let indexCol = NSTableColumn(identifier: Coordinator.indexColumnID)
        indexCol.title = "#"
        indexCol.width = 48
        indexCol.minWidth = 42
        indexCol.maxWidth = 74
        indexCol.resizingMask = []
        indexCol.headerCell.alignment = .center
        tableView.addTableColumn(indexCol)

        for col in ExcelSerwisyColumn.allCases {
            let tableCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.rawValue))
            tableCol.title = col.headerTitle
            tableCol.width = col.width
            tableCol.minWidth = 72
            tableCol.maxWidth = 650
            tableCol.resizingMask = .userResizingMask
            tableView.addTableColumn(tableCol)
        }

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.headerView = NSTableHeaderView()

        context.coordinator.tableView = tableView
        context.coordinator.scrollView = scrollView
        context.coordinator.installKeyMonitor()
        context.coordinator.syncFromController(forceReload: true)

        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.controller = controller
        context.coordinator.env = env
        context.coordinator.syncFromController(forceReload: false)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        static let indexColumnID = NSUserInterfaceItemIdentifier("__rowIndex")
        static let statusColumnID = NSUserInterfaceItemIdentifier(ExcelSerwisyColumn.status.rawValue)
        static let indexCellID = NSUserInterfaceItemIdentifier("IndexCell")
        static let statusCellID = NSUserInterfaceItemIdentifier("StatusCell")
        static let textCellID = NSUserInterfaceItemIdentifier("TextCell")

        var controller: ExcelRMATableController
        var env: AppEnvironment
        weak var tableView: ExcelSpreadsheetTableView?
        weak var scrollView: NSScrollView?

        private var cachedRecords: [RMABridgeRecord] = []
        private var lastDataRevision: Int = -1
        private var lastSortColumn: ExcelSerwisyColumn?
        private var lastSortAscending: Bool?

        // Active inline editor & overflow popover tracking
        private var activeEditRowNumber: Int?
        private var activeEditColumn: ExcelSerwisyColumn?
        private var activeEditOriginalValue: String = ""
        private var isCancellingEdit: Bool = false
        private var overflowPopover: NSPopover?
        private nonisolated(unsafe) var keyMonitor: Any?

        init(controller: ExcelRMATableController, env: AppEnvironment) {
            self.controller = controller
            self.env = env
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }

        func installKeyMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return event }
                    return self.handleLocalKeyEvent(event)
                }
            }
        }

        func tearDown() {
            dismissOverflowPopover()
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }

        private func handleLocalKeyEvent(_ event: NSEvent) -> NSEvent? {
            guard env.activeModule == .excelRMA,
                  let tableView,
                  let window = tableView.window,
                  window.isKeyWindow,
                  window.attachedSheet == nil else {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Ctrl+; inserts today's date (YYYY-MM-DD).
            let isCtrlOnly = flags.contains(.control) && !flags.contains(.command) && !flags.contains(.option)
            if isCtrlOnly && (chars == ";" || event.keyCode == 41) {
                if let textView = window.firstResponder as? NSTextView,
                   textView.isDescendant(of: tableView) {
                    let today = ExcelRMATableController.todayISOString()
                    textView.insertText(today, replacementRange: textView.selectedRange())
                    return nil
                }
                if !(window.firstResponder is NSTextView) {
                    insertTodayDateInSelection()
                    return nil
                }
                return event
            }

            // Cmd+Z / Cmd+Shift+Z for Excel Table Undo/Redo (leave text inputs to native text undo).
            let hasCmd = flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option)
            if hasCmd && chars == "z" {
                if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
                    return event
                }
                if flags.contains(.shift) {
                    if controller.canRedo {
                        performRedo()
                        return nil
                    }
                } else if controller.canUndo {
                    performUndo()
                    return nil
                }
            }

            return event
        }

        func insertTodayDateInSelection() {
            let selectedRows = controller.selectedRecords
            let targetRows = selectedRows.isEmpty
                ? controller.primarySelectedRecord.map { [$0] } ?? []
                : selectedRows
            guard !targetRows.isEmpty else { return }

            let targetCols = ExcelSerwisyColumn.allCases.filter { controller.selectedColumns.contains($0) }
            let cols = targetCols.isEmpty ? [controller.activeColumn] : targetCols
            Task { @MainActor in
                await controller.insertTodayDate(env: env, records: targetRows, columns: cols)
            }
        }

        func performUndo() {
            Task { @MainActor in
                await controller.undo(env: env)
            }
        }

        func performRedo() {
            Task { @MainActor in
                await controller.redo(env: env)
            }
        }

        func syncFromController(forceReload: Bool) {
            guard let tableView else { return }

            let rev = controller.dataRevision
            let needsReload = forceReload || (rev != lastDataRevision)
            if needsReload {
                dismissOverflowPopover()
                let prevClipOrigin = scrollView?.contentView.bounds.origin
                cachedRecords = controller.displayedRecords
                lastDataRevision = rev
                tableView.reloadData()
                tableView.invalidateVisibleRowViews()
                if let prevClipOrigin, !forceReload, let scrollView {
                    let maxY = max(0, (tableView.bounds.height - scrollView.contentView.bounds.height))
                    let maxX = max(0, (tableView.bounds.width - scrollView.contentView.bounds.width))
                    let clamped = NSPoint(
                        x: min(max(0, prevClipOrigin.x), maxX),
                        y: min(max(0, prevClipOrigin.y), maxY)
                    )
                    scrollView.contentView.setBoundsOrigin(clamped)
                }
            }

            if lastSortColumn != controller.sortColumn || lastSortAscending != controller.sortAscending {
                updateSortIndicators(in: tableView)
                lastSortColumn = controller.sortColumn
                lastSortAscending = controller.sortAscending
            }

            // Mirror controller selection back into tableView without clobbering drag state.
            if !tableView.isTrackingMouseDrag {
                tableView.syncVisualSelection(
                    selectedRowNumbers: controller.selectedRowNumbers,
                    selectedColumns: controller.selectedColumns,
                    primaryRowNumber: controller.primaryRowNumber,
                    activeColumn: controller.activeColumn,
                    records: cachedRecords
                )
            }
        }

        private func updateSortIndicators(in tableView: NSTableView) {
            let upImg = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Ascending")
            let downImg = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Descending")
            for tc in tableView.tableColumns {
                if tc.identifier.rawValue == controller.sortColumn.rawValue {
                    tableView.setIndicatorImage(controller.sortAscending ? upImg : downImg, in: tc)
                } else {
                    tableView.setIndicatorImage(nil, in: tc)
                }
            }
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            cachedRecords.count
        }

        // MARK: - NSTableViewDelegate

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowID = NSUserInterfaceItemIdentifier("ExcelRowView")
            if let reused = tableView.makeView(withIdentifier: rowID, owner: self) as? ExcelSpreadsheetRowView {
                return reused
            }
            let rv = ExcelSpreadsheetRowView()
            rv.identifier = rowID
            return rv
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < cachedRecords.count, let tableColumn else { return nil }
            let record = cachedRecords[row]

            if tableColumn.identifier == Self.indexColumnID {
                let cell = (tableView.makeView(withIdentifier: Self.indexCellID, owner: self) as? IndexCellView)
                    ?? IndexCellView(identifier: Self.indexCellID)
                cell.configure(rowNumber: record.rowNumber)
                return cell
            }

            guard let col = ExcelSerwisyColumn(rawValue: tableColumn.identifier.rawValue) else {
                return nil
            }

            if col == .status {
                let cell = (tableView.makeView(withIdentifier: Self.statusCellID, owner: self) as? StatusCellView)
                    ?? StatusCellView(identifier: Self.statusCellID)
                cell.configure(status: record.status, rowNumber: record.rowNumber) { [weak self] targetRowNumber, newStatus in
                    self?.handleStatusChange(fromRowNumber: targetRowNumber, newStatus: newStatus)
                }
                return cell
            }

            let cell = (tableView.makeView(withIdentifier: Self.textCellID, owner: self) as? TextCellView)
                ?? TextCellView(identifier: Self.textCellID)
            let isEditingThis = (activeEditRowNumber == record.rowNumber && activeEditColumn == col)
            cell.configure(record: record, column: col, keepEditorActive: isEditingThis)
            return cell
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            dismissOverflowPopover()
            guard tableColumn.identifier != Self.indexColumnID,
                  let col = ExcelSerwisyColumn(rawValue: tableColumn.identifier.rawValue) else {
                return
            }
            controller.toggleSort(for: col)
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            tableView?.invalidateVisibleRowViews()
        }

        // MARK: - Cell Overflow Popover

        func dismissOverflowPopover() {
            if let popover = overflowPopover, popover.isShown {
                popover.performClose(nil)
            }
            overflowPopover = nil
        }

        func showOverflowPopover(visibleRow: Int, dataColIndex: Int, cellRect: NSRect) {
            guard let tableView,
                  visibleRow >= 0, visibleRow < cachedRecords.count,
                  dataColIndex >= 0, dataColIndex < ExcelSerwisyColumn.allCases.count else {
                return
            }
            let record = cachedRecords[visibleRow]
            let column = ExcelSerwisyColumn.allCases[dataColIndex]
            let value = column.value(in: record)
            guard !value.isEmpty else { return }

            dismissOverflowPopover()

            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = NSHostingController(
                rootView: CellOverflowPopoverView(
                    columnTitle: column.headerTitle,
                    rmaNumber: record.rmaNumber,
                    value: value,
                    isMonospaced: column.isMonospaced
                )
            )
            popover.show(relativeTo: cellRect, of: tableView, preferredEdge: .maxY)
            overflowPopover = popover
        }

        // MARK: - Selection, Double Click, Copy/Paste Bridges

        func commitSelectionFromTable(
            selectedVisibleIndices: IndexSet,
            selectedDataColumns: Set<ExcelSerwisyColumn>,
            primaryVisibleIndex: Int?,
            activeColumn: ExcelSerwisyColumn
        ) {
            var rowNumbers: Set<Int> = []
            for idx in selectedVisibleIndices where idx >= 0 && idx < cachedRecords.count {
                rowNumbers.insert(cachedRecords[idx].rowNumber)
            }
            controller.selectedRowNumbers = rowNumbers
            if let primaryVisibleIndex, primaryVisibleIndex >= 0, primaryVisibleIndex < cachedRecords.count {
                controller.primaryRowNumber = cachedRecords[primaryVisibleIndex].rowNumber
            } else {
                controller.primaryRowNumber = rowNumbers.first
            }
            controller.selectedColumns = selectedDataColumns.isEmpty ? [activeColumn] : selectedDataColumns
            controller.activeColumn = activeColumn
        }

        func handleDoubleClick(visibleRow: Int, dataColIndex: Int) {
            guard visibleRow >= 0, visibleRow < cachedRecords.count,
                  dataColIndex >= 0, dataColIndex < ExcelSerwisyColumn.allCases.count else {
                return
            }
            let record = cachedRecords[visibleRow]
            let col = ExcelSerwisyColumn.allCases[dataColIndex]

            if col == .status {
                if let cell = tableView?.view(atColumn: dataColIndex + 1, row: visibleRow, makeIfNecessary: false) as? StatusCellView {
                    cell.openMenu()
                }
                return
            }

            let val = col.value(in: record)
            if col == .notesInternal && val.hasPrefix("[TXT] ") {
                controller.txtRecord = record
                return
            }

            beginInlineEdit(visibleRow: visibleRow, dataColIndex: dataColIndex)
        }

        func beginInlineEdit(visibleRow: Int, dataColIndex: Int) {
            dismissOverflowPopover()
            guard let tableView,
                  visibleRow >= 0, visibleRow < cachedRecords.count,
                  dataColIndex >= 0, dataColIndex < ExcelSerwisyColumn.allCases.count else {
                return
            }
            let col = ExcelSerwisyColumn.allCases[dataColIndex]
            guard col != .status else { return }

            let record = cachedRecords[visibleRow]
            tableView.scrollRowToVisible(visibleRow)
            tableView.scrollColumnToVisible(dataColIndex + 1)

            guard let cell = tableView.view(atColumn: dataColIndex + 1, row: visibleRow, makeIfNecessary: false) as? TextCellView else {
                return
            }

            activeEditRowNumber = record.rowNumber
            activeEditColumn = col
            activeEditOriginalValue = col.value(in: record)
            isCancellingEdit = false

            cell.beginEditing(delegate: self, initialText: activeEditOriginalValue)
        }

        func finishPendingInlineEdit() {
            guard let tableView else { return }
            if let responder = tableView.window?.firstResponder as? NSTextView,
               responder.delegate is NSTextField {
                tableView.window?.makeFirstResponder(tableView)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                isCancellingEdit = false
                tableView?.window?.makeFirstResponder(tableView)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                isCancellingEdit = true
                if let tf = control as? NSTextField {
                    tf.stringValue = activeEditOriginalValue
                }
                tableView?.window?.makeFirstResponder(tableView)
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            let rowNumber = activeEditRowNumber
            let col = activeEditColumn
            let original = activeEditOriginalValue
            let cancelled = isCancellingEdit

            activeEditRowNumber = nil
            activeEditColumn = nil
            isCancellingEdit = false

            tf.isEditable = false
            tf.isSelectable = false
            tf.drawsBackground = false

            if let textCell = tf.superview as? TextCellView {
                textCell.endEditingAppearance()
            }

            guard !cancelled,
                  let rowNumber,
                  let col,
                  let record = cachedRecords.first(where: { $0.rowNumber == rowNumber }) ?? controller.allRecords.first(where: { $0.rowNumber == rowNumber }) else {
                return
            }

            let newValue = tf.stringValue
            guard newValue != original else { return }
            Task { @MainActor in
                await controller.updateSingleCell(env: env, record: record, column: col, newValue: newValue)
            }
        }

        private func handleStatusChange(fromRowNumber rowNumber: Int, newStatus: String) {
            let selected = controller.selectedRecords
            let targets: [RMABridgeRecord]
            if selected.count > 1 && selected.contains(where: { $0.rowNumber == rowNumber }) {
                targets = selected
            } else if let single = cachedRecords.first(where: { $0.rowNumber == rowNumber }) ?? controller.allRecords.first(where: { $0.rowNumber == rowNumber }) {
                targets = [single]
            } else {
                targets = []
            }
            guard !targets.isEmpty else { return }
            Task { @MainActor in
                await controller.updateStatus(env: env, targetRecords: targets, newStatus: newStatus)
            }
        }

        func copySelectedCellsToPasteboard(
            selectedVisibleRowIndices: [Int],
            selectedColumnIndices: [Int]
        ) {
            let cols = ExcelSerwisyColumn.allCases
            let validRows = selectedVisibleRowIndices.filter { $0 >= 0 && $0 < cachedRecords.count }
            let validCols = selectedColumnIndices.filter { $0 >= 0 && $0 < cols.count }
            guard !validRows.isEmpty, !validCols.isEmpty else { return }

            let lines: [String] = validRows.map { rIdx in
                let rec = cachedRecords[rIdx]
                return validCols.map { cols[$0].value(in: rec) }.joined(separator: "\t")
            }
            let tsv = lines.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tsv, forType: .string)
        }

        func pasteFromPasteboard(
            selectedVisibleRowIndices: [Int],
            anchorVisibleRowIndex: Int,
            selectedColumnIndices: [Int],
            anchorColumnIndex: Int
        ) {
            guard let raw = NSPasteboard.general.string(forType: .string), !raw.isEmpty else { return }
            Task { @MainActor in
                await controller.pasteClipboardMatrix(
                    env: env,
                    rawText: raw,
                    selectedVisibleRowIndices: selectedVisibleRowIndices,
                    anchorVisibleRowIndex: anchorVisibleRowIndex,
                    selectedColumnIndices: selectedColumnIndices,
                    anchorColumnIndex: anchorColumnIndex
                )
            }
        }

        func buildContextMenu(
            clickedVisibleRow: Int,
            clickedDataColIndex: Int,
            selectedVisibleRowIndices: [Int],
            selectedColumnIndices: [Int]
        ) -> NSMenu? {
            guard clickedVisibleRow >= 0, clickedVisibleRow < cachedRecords.count else { return nil }
            let record = cachedRecords[clickedVisibleRow]
            let allCols = ExcelSerwisyColumn.allCases
            let activeCol = (clickedDataColIndex >= 0 && clickedDataColIndex < allCols.count)
                ? allCols[clickedDataColIndex]
                : controller.activeColumn

            let targetRecords = selectedVisibleRowIndices
                .filter { $0 >= 0 && $0 < cachedRecords.count }
                .map { cachedRecords[$0] }
            let effectiveTargets = targetRecords.isEmpty ? [record] : targetRecords

            let menu = NSMenu()

            let copyItem = NSMenuItem(
                title: effectiveTargets.count > 1
                    ? "Kopiuj zaznaczone komórki (\(effectiveTargets.count) wiersze)"
                    : "Kopiuj komórkę (\(activeCol.headerTitle))",
                action: #selector(ExcelSpreadsheetTableView.copy(_:)),
                keyEquivalent: ""
            )
            copyItem.target = tableView
            menu.addItem(copyItem)

            if let pasteText = NSPasteboard.general.string(forType: .string), !pasteText.isEmpty {
                let pasteItem = NSMenuItem(
                    title: "Wklej ze schowka (Cmd+V)",
                    action: #selector(ExcelSpreadsheetTableView.paste(_:)),
                    keyEquivalent: ""
                )
                pasteItem.target = tableView
                menu.addItem(pasteItem)
            }

            if activeCol != .status {
                let todayItem = NSMenuItem(
                    title: "Wstaw dzisiejszą datę (Ctrl+;)",
                    action: #selector(Coordinator.contextInsertTodayDate(_:)),
                    keyEquivalent: ""
                )
                todayItem.target = self
                todayItem.representedObject = (effectiveTargets, [activeCol])
                menu.addItem(todayItem)
            }

            if controller.canUndo {
                let undoTitle = controller.undoActionTitle.map { "Cofnij: \($0) (Cmd+Z)" } ?? "Cofnij (Cmd+Z)"
                let undoItem = NSMenuItem(
                    title: undoTitle,
                    action: #selector(ExcelSpreadsheetTableView.undo(_:)),
                    keyEquivalent: ""
                )
                undoItem.target = tableView
                menu.addItem(undoItem)
            }

            if effectiveTargets.count > 1 {
                let bulkItem = NSMenuItem(
                    title: "Ustaw '\(activeCol.headerTitle)' dla zaznaczonych (\(effectiveTargets.count))...",
                    action: #selector(Coordinator.contextBulkEditColumn(_:)),
                    keyEquivalent: ""
                )
                bulkItem.target = self
                bulkItem.representedObject = BulkColumnEditTarget(column: activeCol, records: effectiveTargets)
                menu.addItem(bulkItem)
            }

            menu.addItem(.separator())

            let editItem = NSMenuItem(title: "Edytuj wszystkie pola...", action: #selector(Coordinator.contextEditRow(_:)), keyEquivalent: "")
            editItem.target = self
            editItem.representedObject = record
            menu.addItem(editItem)

            if record.status == "Oczekuje na przyjecie" || record.status == "Oczekuje na przyjecie (CS)" {
                let receiveItem = NSMenuItem(title: "Przyjmij do serwisu", action: #selector(Coordinator.contextMarkReceived(_:)), keyEquivalent: "")
                receiveItem.target = self
                receiveItem.representedObject = record
                menu.addItem(receiveItem)
            }

            let extItem = NSMenuItem(title: "Przyjmij z RMA zewnętrznego...", action: #selector(Coordinator.contextReceiveExternal(_:)), keyEquivalent: "")
            extItem.target = self
            extItem.representedObject = record
            menu.addItem(extItem)

            let txtItem = NSMenuItem(title: "Załącznik [TXT]...", action: #selector(Coordinator.contextOpenTxt(_:)), keyEquivalent: "")
            txtItem.target = self
            txtItem.representedObject = record
            menu.addItem(txtItem)

            if !record.client.isEmpty {
                menu.addItem(.separator())
                let crsItem = NSMenuItem(title: "Generuj Rozliczenie CRS (\(record.client))...", action: #selector(Coordinator.contextGenerateCRS(_:)), keyEquivalent: "")
                crsItem.target = self
                crsItem.representedObject = record.client
                menu.addItem(crsItem)

                let closeItem = NSMenuItem(title: "Zamknij pozycje klienta (\(record.client))...", action: #selector(Coordinator.contextCloseClient(_:)), keyEquivalent: "")
                closeItem.target = self
                closeItem.representedObject = record.client
                menu.addItem(closeItem)
            }

            menu.addItem(.separator())
            let ticketItem = NSMenuItem(title: "Otwórz ticket w MailZ", action: #selector(Coordinator.contextOpenTicket(_:)), keyEquivalent: "")
            ticketItem.target = self
            ticketItem.representedObject = record
            menu.addItem(ticketItem)

            return menu
        }

        @objc private func contextBulkEditColumn(_ sender: NSMenuItem) {
            if let target = sender.representedObject as? BulkColumnEditTarget {
                controller.bulkEditTarget = target
            }
        }

        @objc private func contextInsertTodayDate(_ sender: NSMenuItem) {
            if let (records, columns) = sender.representedObject as? ([RMABridgeRecord], [ExcelSerwisyColumn]) {
                Task { @MainActor in
                    await controller.insertTodayDate(env: env, records: records, columns: columns)
                }
            }
        }

        @objc private func contextEditRow(_ sender: NSMenuItem) {
            if let rec = sender.representedObject as? RMABridgeRecord {
                controller.editingRowRecord = rec
            }
        }

        @objc private func contextMarkReceived(_ sender: NSMenuItem) {
            if let rec = sender.representedObject as? RMABridgeRecord {
                Task { @MainActor in
                    await controller.markReceived(env: env, record: rec)
                }
            }
        }

        @objc private func contextReceiveExternal(_ sender: NSMenuItem) {
            if let rec = sender.representedObject as? RMABridgeRecord {
                controller.receivingExternalRecord = rec
            }
        }

        @objc private func contextOpenTxt(_ sender: NSMenuItem) {
            if let rec = sender.representedObject as? RMABridgeRecord {
                controller.txtRecord = rec
            }
        }

        @objc private func contextGenerateCRS(_ sender: NSMenuItem) {
            if let client = sender.representedObject as? String {
                controller.crsClientTarget = client
            }
        }

        @objc private func contextCloseClient(_ sender: NSMenuItem) {
            if let client = sender.representedObject as? String {
                controller.closeClientTarget = client
            }
        }

        @objc private func contextOpenTicket(_ sender: NSMenuItem) {
            if let rec = sender.representedObject as? RMABridgeRecord {
                Task { @MainActor in
                    await controller.openMatchingTicketInMailZ(env: env, record: rec)
                }
            }
        }
    }
}

// MARK: - Custom NSTableView with Excel Cell Selection, Keyboard Navigation & Copy/Paste

@MainActor
final class ExcelSpreadsheetTableView: NSTableView {
    weak var coordinator: ExcelRMATableView.Coordinator?

    private(set) var selectedVisibleRows: IndexSet = []
    private(set) var selectedDataColumns: Set<ExcelSerwisyColumn> = [.rmaNumber]
    private(set) var primaryVisibleRow: Int?
    private(set) var activeDataColumn: ExcelSerwisyColumn = .rmaNumber
    private var anchorVisibleRow: Int = 0
    private var anchorDataColIndex: Int = 0
    private(set) var isTrackingMouseDrag: Bool = false

    override var acceptsFirstResponder: Bool { true }

    func syncVisualSelection(
        selectedRowNumbers: Set<Int>,
        selectedColumns: Set<ExcelSerwisyColumn>,
        primaryRowNumber: Int?,
        activeColumn: ExcelSerwisyColumn,
        records: [RMABridgeRecord]
    ) {
        var idxSet = IndexSet()
        var resolvedPrimary: Int?
        for (idx, rec) in records.enumerated() {
            if selectedRowNumbers.contains(rec.rowNumber) {
                idxSet.insert(idx)
            }
            if rec.rowNumber == primaryRowNumber {
                resolvedPrimary = idx
            }
        }
        let colsChanged = (selectedDataColumns != selectedColumns || activeDataColumn != activeColumn)
        let rowsChanged = (selectedVisibleRows != idxSet || primaryVisibleRow != resolvedPrimary)
        if colsChanged || rowsChanged {
            selectedVisibleRows = idxSet
            selectedDataColumns = selectedColumns
            primaryVisibleRow = resolvedPrimary
            activeDataColumn = activeColumn
            if let resolvedPrimary {
                anchorVisibleRow = resolvedPrimary
            }
            if let colIdx = ExcelSerwisyColumn.allCases.firstIndex(of: activeColumn) {
                anchorDataColIndex = colIdx
            }
            invalidateVisibleRowViews()
        }
    }

    func invalidateVisibleRowViews() {
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        coordinator?.dismissOverflowPopover()
        coordinator?.finishPendingInlineEdit()
        window?.makeFirstResponder(self)

        let pt = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: pt)
        let clickedTableCol = column(at: pt)
        guard clickedRow >= 0, clickedRow < numberOfRows, clickedTableCol >= 0 else {
            super.mouseDown(with: event)
            return
        }

        let allCols = ExcelSerwisyColumn.allCases
        let modifiers = event.modifierFlags
        let hasShift = modifiers.contains(.shift)
        let hasCmd = modifiers.contains(.command)

        if clickedTableCol == 0 {
            // Row index column (#): selects entire row(s) A–R.
            if hasShift {
                let low = min(anchorVisibleRow, clickedRow)
                let high = max(anchorVisibleRow, clickedRow)
                selectedVisibleRows = IndexSet(integersIn: low...high)
            } else if hasCmd {
                if selectedVisibleRows.contains(clickedRow) {
                    selectedVisibleRows.remove(clickedRow)
                } else {
                    selectedVisibleRows.insert(clickedRow)
                }
                anchorVisibleRow = clickedRow
            } else {
                selectedVisibleRows = IndexSet(integer: clickedRow)
                anchorVisibleRow = clickedRow
            }
            selectedDataColumns = Set(allCols)
            activeDataColumn = allCols[0]
            anchorDataColIndex = 0
            primaryVisibleRow = clickedRow
            pushSelectionAndRedraw()
            return
        }

        let dataColIdx = clickedTableCol - 1
        guard dataColIdx >= 0, dataColIdx < allCols.count else { return }
        let clickedCol = allCols[dataColIdx]

        if event.clickCount == 2 {
            selectedVisibleRows = IndexSet(integer: clickedRow)
            selectedDataColumns = [clickedCol]
            primaryVisibleRow = clickedRow
            activeDataColumn = clickedCol
            anchorVisibleRow = clickedRow
            anchorDataColIndex = dataColIdx
            pushSelectionAndRedraw()
            coordinator?.handleDoubleClick(visibleRow: clickedRow, dataColIndex: dataColIdx)
            return
        }

        // If clicking directly on the Status popup control without Shift/Cmd, allow menu to open cleanly.
        if clickedCol == .status && !hasShift && !hasCmd,
           let statusCell = view(atColumn: clickedTableCol, row: clickedRow, makeIfNecessary: false) as? StatusCellView {
            let localPt = statusCell.convert(event.locationInWindow, from: nil)
            if statusCell.isPointInsidePopUp(localPt) {
                if !selectedVisibleRows.contains(clickedRow) {
                    selectedVisibleRows = IndexSet(integer: clickedRow)
                    selectedDataColumns = [.status]
                    primaryVisibleRow = clickedRow
                    activeDataColumn = .status
                    anchorVisibleRow = clickedRow
                    anchorDataColIndex = dataColIdx
                    pushSelectionAndRedraw()
                }
                super.mouseDown(with: event)
                return
            }
        }

        if hasShift {
            let rLow = min(anchorVisibleRow, clickedRow)
            let rHigh = max(anchorVisibleRow, clickedRow)
            let cLow = min(anchorDataColIndex, dataColIdx)
            let cHigh = max(anchorDataColIndex, dataColIdx)
            selectedVisibleRows = IndexSet(integersIn: rLow...rHigh)
            selectedDataColumns = Set(cLow...cHigh).map { allCols[$0] }.reduce(into: Set<ExcelSerwisyColumn>()) { $0.insert($1) }
            primaryVisibleRow = clickedRow
            activeDataColumn = clickedCol
            pushSelectionAndRedraw()
            return
        }

        if hasCmd {
            if selectedVisibleRows.contains(clickedRow) {
                selectedVisibleRows.remove(clickedRow)
            } else {
                selectedVisibleRows.insert(clickedRow)
            }
            if selectedDataColumns.isEmpty {
                selectedDataColumns = [clickedCol]
            } else if selectedVisibleRows.count <= 1 {
                selectedDataColumns = [clickedCol]
            }
            primaryVisibleRow = clickedRow
            activeDataColumn = clickedCol
            anchorVisibleRow = clickedRow
            anchorDataColIndex = dataColIdx
            pushSelectionAndRedraw()
            return
        }

        // Plain left-click + optional drag rectangle selection.
        anchorVisibleRow = clickedRow
        anchorDataColIndex = dataColIdx
        selectedVisibleRows = IndexSet(integer: clickedRow)
        selectedDataColumns = [clickedCol]
        primaryVisibleRow = clickedRow
        activeDataColumn = clickedCol
        pushSelectionAndRedraw()

        isTrackingMouseDrag = true
        var didDragToOtherCell = false
        defer {
            isTrackingMouseDrag = false
            pushSelectionAndRedraw()
        }

        while let nextEvent = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if nextEvent.type == .leftMouseUp {
                break
            }
            autoscroll(with: nextEvent)
            let dragPt = convert(nextEvent.locationInWindow, from: nil)
            let dragRow = min(max(0, row(at: dragPt)), numberOfRows - 1)
            let rawTableCol = column(at: dragPt)
            let dragColIdx = rawTableCol >= 1 ? min(max(0, rawTableCol - 1), allCols.count - 1) : anchorDataColIndex

            if dragRow != anchorVisibleRow || dragColIdx != anchorDataColIndex {
                didDragToOtherCell = true
            }

            let rLow = min(anchorVisibleRow, dragRow)
            let rHigh = max(anchorVisibleRow, dragRow)
            let cLow = min(anchorDataColIndex, dragColIdx)
            let cHigh = max(anchorDataColIndex, dragColIdx)

            selectedVisibleRows = IndexSet(integersIn: rLow...rHigh)
            var draggedCols: Set<ExcelSerwisyColumn> = []
            for ci in cLow...cHigh {
                draggedCols.insert(allCols[ci])
            }
            selectedDataColumns = draggedCols
            primaryVisibleRow = dragRow
            activeDataColumn = allCols[dragColIdx]
            invalidateVisibleRowViews()
        }

        if !didDragToOtherCell, clickedCol != .status,
           let textCell = view(atColumn: clickedTableCol, row: clickedRow, makeIfNecessary: false) as? TextCellView,
           textCell.isTextTruncated() {
            let cellRect = frameOfCell(atColumn: clickedTableCol, row: clickedRow)
            coordinator?.showOverflowPopover(visibleRow: clickedRow, dataColIndex: dataColIdx, cellRect: cellRect)
        }
    }

    private func pushSelectionAndRedraw() {
        invalidateVisibleRowViews()
        coordinator?.commitSelectionFromTable(
            selectedVisibleIndices: selectedVisibleRows,
            selectedDataColumns: selectedDataColumns,
            primaryVisibleIndex: primaryVisibleRow,
            activeColumn: activeDataColumn
        )
    }

    override func keyDown(with event: NSEvent) {
        coordinator?.dismissOverflowPopover()
        let allCols = ExcelSerwisyColumn.allCases
        let hasShift = event.modifierFlags.contains(.shift)
        let currentRow = primaryVisibleRow ?? anchorVisibleRow
        let currentColIdx = allCols.firstIndex(of: activeDataColumn) ?? anchorDataColIndex

        switch event.keyCode {
        case 126: // Up
            moveActiveCell(toRow: max(0, currentRow - 1), colIdx: currentColIdx, extendSelection: hasShift)
        case 125: // Down
            moveActiveCell(toRow: min(max(0, numberOfRows - 1), currentRow + 1), colIdx: currentColIdx, extendSelection: hasShift)
        case 123: // Left
            moveActiveCell(toRow: currentRow, colIdx: max(0, currentColIdx - 1), extendSelection: hasShift)
        case 124: // Right
            moveActiveCell(toRow: currentRow, colIdx: min(allCols.count - 1, currentColIdx + 1), extendSelection: hasShift)
        case 48: // Tab
            let nextCol = hasShift ? max(0, currentColIdx - 1) : min(allCols.count - 1, currentColIdx + 1)
            moveActiveCell(toRow: currentRow, colIdx: nextCol, extendSelection: false)
        case 36, 76: // Return / Keypad Enter
            guard numberOfRows > 0 else { return }
            coordinator?.handleDoubleClick(visibleRow: currentRow, dataColIndex: currentColIdx)
        default:
            super.keyDown(with: event)
        }
    }

    private func moveActiveCell(toRow newRow: Int, colIdx newColIdx: Int, extendSelection: Bool) {
        guard numberOfRows > 0 else { return }
        let allCols = ExcelSerwisyColumn.allCases
        let clampedRow = min(max(0, newRow), numberOfRows - 1)
        let clampedCol = min(max(0, newColIdx), allCols.count - 1)
        let col = allCols[clampedCol]

        if extendSelection {
            let rLow = min(anchorVisibleRow, clampedRow)
            let rHigh = max(anchorVisibleRow, clampedRow)
            let cLow = min(anchorDataColIndex, clampedCol)
            let cHigh = max(anchorDataColIndex, clampedCol)
            selectedVisibleRows = IndexSet(integersIn: rLow...rHigh)
            selectedDataColumns = Set((cLow...cHigh).map { allCols[$0] })
        } else {
            anchorVisibleRow = clampedRow
            anchorDataColIndex = clampedCol
            selectedVisibleRows = IndexSet(integer: clampedRow)
            selectedDataColumns = [col]
        }

        primaryVisibleRow = clampedRow
        activeDataColumn = col
        scrollRowToVisible(clampedRow)
        scrollColumnToVisible(clampedCol + 1)
        pushSelectionAndRedraw()
    }

    @objc func copy(_ sender: Any?) {
        coordinator?.dismissOverflowPopover()
        let allCols = ExcelSerwisyColumn.allCases
        let rows = selectedVisibleRows.sorted()
        let cols = selectedDataColumns.compactMap { allCols.firstIndex(of: $0) }.sorted()
        coordinator?.copySelectedCellsToPasteboard(
            selectedVisibleRowIndices: rows,
            selectedColumnIndices: cols
        )
    }

    @objc func paste(_ sender: Any?) {
        coordinator?.dismissOverflowPopover()
        let allCols = ExcelSerwisyColumn.allCases
        let rows = selectedVisibleRows.sorted()
        let cols = selectedDataColumns.compactMap { allCols.firstIndex(of: $0) }.sorted()
        let anchorRow = rows.first ?? primaryVisibleRow ?? anchorVisibleRow
        let startCol = cols.first ?? allCols.firstIndex(of: activeDataColumn) ?? anchorDataColIndex
        coordinator?.pasteFromPasteboard(
            selectedVisibleRowIndices: rows,
            anchorVisibleRowIndex: anchorRow,
            selectedColumnIndices: cols,
            anchorColumnIndex: startCol
        )
    }

    @objc func undo(_ sender: Any?) {
        coordinator?.dismissOverflowPopover()
        coordinator?.performUndo()
    }

    @objc func redo(_ sender: Any?) {
        coordinator?.dismissOverflowPopover()
        coordinator?.performRedo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return !selectedVisibleRows.isEmpty && !selectedDataColumns.isEmpty
        }
        if item.action == #selector(paste(_:)) {
            let hasString = (NSPasteboard.general.string(forType: .string)?.isEmpty == false)
            return hasString && (!selectedVisibleRows.isEmpty || numberOfRows > 0)
        }
        if item.action == #selector(undo(_:)) {
            return coordinator?.controller.canUndo == true
        }
        if item.action == #selector(redo(_:)) {
            return coordinator?.controller.canRedo == true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: pt)
        let clickedTableCol = column(at: pt)
        guard clickedRow >= 0, clickedRow < numberOfRows else { return nil }

        let allCols = ExcelSerwisyColumn.allCases
        let dataColIdx = clickedTableCol >= 1 ? min(max(0, clickedTableCol - 1), allCols.count - 1) : 0
        if !selectedVisibleRows.contains(clickedRow) {
            anchorVisibleRow = clickedRow
            anchorDataColIndex = dataColIdx
            selectedVisibleRows = IndexSet(integer: clickedRow)
            selectedDataColumns = clickedTableCol == 0 ? Set(allCols) : [allCols[dataColIdx]]
            primaryVisibleRow = clickedRow
            activeDataColumn = allCols[dataColIdx]
            pushSelectionAndRedraw()
        }

        let rows = selectedVisibleRows.sorted()
        let cols = selectedDataColumns.compactMap { allCols.firstIndex(of: $0) }.sorted()
        return coordinator?.buildContextMenu(
            clickedVisibleRow: clickedRow,
            clickedDataColIndex: dataColIdx,
            selectedVisibleRowIndices: rows,
            selectedColumnIndices: cols
        )
    }
}

// MARK: - Zebra Row View

@MainActor
final class ExcelSpreadsheetRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()

        guard let table = superview as? ExcelSpreadsheetTableView else { return }
        let rowIdx = table.row(for: self)

        if rowIdx % 2 == 1 {
            NSColor.labelColor.withAlphaComponent(0.035).setFill()
            dirtyRect.fill(using: .sourceOver)
        }

        if table.selectedVisibleRows.contains(rowIdx), !table.selectedDataColumns.isEmpty {
            let allCols = ExcelSerwisyColumn.allCases
            let selectedColIndices = table.selectedDataColumns.compactMap { allCols.firstIndex(of: $0) }.sorted()
            if !selectedColIndices.isEmpty {
                let fillColor = NSColor.controlAccentColor.withAlphaComponent(0.16)
                let strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.85)
                let drawTopBorder = !table.selectedVisibleRows.contains(rowIdx - 1)
                let drawBottomBorder = !table.selectedVisibleRows.contains(rowIdx + 1)

                for colRange in contiguousRanges(from: selectedColIndices) {
                    let leftRect = convert(table.rect(ofColumn: colRange.lowerBound + 1), from: table)
                    let rightRect = convert(table.rect(ofColumn: colRange.upperBound + 1), from: table)
                    let cellBox = NSRect(
                        x: leftRect.minX,
                        y: 0,
                        width: rightRect.maxX - leftRect.minX,
                        height: bounds.height
                    )
                    guard cellBox.intersects(dirtyRect) else { continue }

                    fillColor.setFill()
                    cellBox.fill(using: .sourceOver)

                    strokeColor.setStroke()
                    let borderPath = NSBezierPath()
                    borderPath.lineWidth = 1.5

                    // Left edge
                    borderPath.move(to: NSPoint(x: cellBox.minX + 0.75, y: 0))
                    borderPath.line(to: NSPoint(x: cellBox.minX + 0.75, y: bounds.height))

                    // Right edge
                    borderPath.move(to: NSPoint(x: cellBox.maxX - 0.75, y: 0))
                    borderPath.line(to: NSPoint(x: cellBox.maxX - 0.75, y: bounds.height))

                    if drawTopBorder {
                        borderPath.move(to: NSPoint(x: cellBox.minX, y: 0.75))
                        borderPath.line(to: NSPoint(x: cellBox.maxX, y: 0.75))
                    }
                    if drawBottomBorder {
                        borderPath.move(to: NSPoint(x: cellBox.minX, y: bounds.height - 0.75))
                        borderPath.line(to: NSPoint(x: cellBox.maxX, y: bounds.height - 0.75))
                    }
                    borderPath.stroke()
                }
            }
        }

        // Draw crisp 1pt cell grid lines on every row (unaffected by zebra shading or layer updates).
        NSColor.separatorColor.withAlphaComponent(0.32).setStroke()
        let gridPath = NSBezierPath()
        gridPath.lineWidth = 1.0

        let bottomY = bounds.height - 0.5
        gridPath.move(to: NSPoint(x: dirtyRect.minX, y: bottomY))
        gridPath.line(to: NSPoint(x: dirtyRect.maxX, y: bottomY))

        for colIdx in 0..<table.numberOfColumns {
            let colRect = convert(table.rect(ofColumn: colIdx), from: table)
            let xPos = colRect.maxX - 0.5
            if xPos >= dirtyRect.minX - 1 && xPos <= dirtyRect.maxX + 1 {
                gridPath.move(to: NSPoint(x: xPos, y: 0))
                gridPath.line(to: NSPoint(x: xPos, y: bounds.height))
            }
        }
        gridPath.stroke()
    }

    private func contiguousRanges(from sortedValues: [Int]) -> [ClosedRange<Int>] {
        guard let first = sortedValues.first else { return [] }
        var ranges: [ClosedRange<Int>] = []
        var start = first
        var end = first
        for val in sortedValues.dropFirst() {
            if val == end + 1 {
                end = val
            } else {
                ranges.append(start...end)
                start = val
                end = val
            }
        }
        ranges.append(start...end)
        return ranges
    }
}

private struct CellOverflowPopoverView: View {
    let columnTitle: String
    let rmaNumber: String
    let value: String
    let isMonospaced: Bool

    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(columnTitle)
                    .font(.caption.weight(.semibold))
                Text(rmaNumber)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Skopiowano" : "Kopiuj", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }

            Divider()

            ScrollView {
                Text(value)
                    .font(isMonospaced ? .system(size: 12, design: .monospaced) : .system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
        }
        .padding(12)
        .frame(width: 360)
    }
}

// MARK: - Cell Views

@MainActor
private final class IndexCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(rowNumber: Int) {
        label.stringValue = "\(rowNumber)"
    }
}

@MainActor
private final class StatusCellView: NSTableCellView {
    private let pillBackground = NSView()
    private let dotView = NSView()
    private let popUpButton = NSPopUpButton(frame: .zero, pullsDown: false)

    private var rowNumber: Int = 0
    private var onSelectStatus: ((Int, String) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        pillBackground.wantsLayer = true
        pillBackground.layer?.cornerRadius = 5
        pillBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pillBackground)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        pillBackground.addSubview(dotView)

        popUpButton.isBordered = false
        popUpButton.controlSize = .small
        popUpButton.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        popUpButton.lineBreakMode = .byTruncatingTail
        popUpButton.addItems(withTitles: RMABridgeStatusCatalog.allowedStatuses)
        popUpButton.target = self
        popUpButton.action = #selector(statusChanged(_:))
        popUpButton.translatesAutoresizingMaskIntoConstraints = false
        pillBackground.addSubview(popUpButton)

        NSLayoutConstraint.activate([
            pillBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            pillBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            pillBackground.centerYAnchor.constraint(equalTo: centerYAnchor),
            pillBackground.heightAnchor.constraint(equalToConstant: 22),

            dotView.leadingAnchor.constraint(equalTo: pillBackground.leadingAnchor, constant: 7),
            dotView.centerYAnchor.constraint(equalTo: pillBackground.centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),

            popUpButton.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 4),
            popUpButton.trailingAnchor.constraint(equalTo: pillBackground.trailingAnchor, constant: -4),
            popUpButton.centerYAnchor.constraint(equalTo: pillBackground.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(status: String, rowNumber: Int, onSelectStatus: @escaping (Int, String) -> Void) {
        self.rowNumber = rowNumber
        self.onSelectStatus = onSelectStatus

        if !status.isEmpty, popUpButton.indexOfItem(withTitle: status) == -1 {
            popUpButton.addItem(withTitle: status)
        }
        popUpButton.selectItem(withTitle: status)

        let nsColor = RMABridgeStatusCatalog.nsBadgeColor(for: status)
        dotView.layer?.backgroundColor = nsColor.cgColor
        pillBackground.layer?.backgroundColor = nsColor.withAlphaComponent(0.16).cgColor
    }

    func isPointInsidePopUp(_ localPoint: NSPoint) -> Bool {
        pillBackground.frame.contains(localPoint)
    }

    func openMenu() {
        popUpButton.performClick(nil)
    }

    @objc private func statusChanged(_ sender: NSPopUpButton) {
        guard let title = sender.selectedItem?.title, !title.isEmpty else { return }
        onSelectStatus?(rowNumber, title)
    }
}

@MainActor
private final class TextCellView: NSTableCellView {
    private let field = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true

        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(record: RMABridgeRecord, column: ExcelSerwisyColumn, keepEditorActive: Bool) {
        let value = column.value(in: record)
        if !keepEditorActive {
            field.isEditable = false
            field.isSelectable = false
            field.drawsBackground = false
            field.stringValue = value
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }

        if column == .rmaNumber {
            field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            field.textColor = .labelColor
            field.attributedStringValue = NSAttributedString(
                string: value,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.labelColor
                ]
            )
        } else if column == .notesInternal && value.hasPrefix("[TXT] ") {
            let font = NSFont.systemFont(ofSize: 12, weight: .regular)
            field.font = font
            field.attributedStringValue = NSAttributedString(
                string: value,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.controlAccentColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ]
            )
        } else {
            let font = column.isMonospaced
                ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                : NSFont.systemFont(ofSize: 12, weight: .regular)
            field.font = font
            field.textColor = .labelColor
            field.stringValue = value
        }
    }

    func isTextTruncated() -> Bool {
        let text = field.stringValue
        guard !text.isEmpty else { return false }
        if text.contains("\n") || text.contains("\r") {
            return true
        }
        let font = field.font ?? NSFont.systemFont(ofSize: 12)
        let measuredWidth = (text as NSString).size(withAttributes: [.font: font]).width
        return measuredWidth > (field.bounds.width - 2)
    }

    func beginEditing(delegate: NSTextFieldDelegate, initialText: String) {
        field.delegate = delegate
        field.stringValue = initialText
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func endEditingAppearance() {
        layer?.borderWidth = 0
        layer?.borderColor = nil
    }
}
