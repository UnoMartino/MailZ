import AppKit
import SwiftUI

struct ExcelRMAModuleView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var controller = env.excelRMAController

        Group {
            if !env.settingsStore.data.rmaBridgeEnabled {
                disabledStateView
            } else {
                VStack(spacing: 0) {
                    filterBar
                    Divider()

                    if let errorMessage = controller.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                            Spacer()
                            Button("Zamknij") {
                                controller.errorMessage = nil
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.08))
                        Divider()
                    }

                    ExcelRMATableView(controller: controller, env: env)
                        .overlay {
                            if controller.displayedRecords.isEmpty && controller.isLoading {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Wczytywanie SERWISOWY2026.xlsm (Serwisy)...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(18)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            } else if controller.displayedRecords.isEmpty {
                                ContentUnavailableView(
                                    "Brak pasujących wierszy",
                                    systemImage: "tablecells",
                                    description: Text("Zmień filtry lub odśwież dane z arkusza Serwisy.")
                                )
                            }
                        }
                }
                .searchable(
                    text: $controller.searchText,
                    placement: .toolbar,
                    prompt: Text("Szukaj RMA, SN, klienta, uwag...")
                )
            }
        }
        .task(id: env.settingsStore.data.rmaBridgeEnabled) {
            if env.settingsStore.data.rmaBridgeEnabled && controller.allRecords.isEmpty {
                await controller.reloadData(env: env, fresh: false)
            }
        }
        .sheet(isPresented: $controller.showCreateSheet) {
            CreateExcelRMASheet(ticket: nil) { res in
                env.statusBannerMessage = "Utworzono RMA \(res.rmaBase) w Excelu (\(res.created.count) poz.)."
                if let first = res.created.first {
                    controller.selectSingleRow(first, column: .rmaNumber)
                }
                Task { await controller.reloadData(env: env, fresh: true) }
            }
            .environment(env)
        }
        .sheet(isPresented: $controller.showReceiveScanSheet) {
            ReceiveScanRMASheet(initialSerialOrRMA: controller.primarySelectedRecord?.serialIn ?? "") { updated in
                let before = controller.allRecords.filter { $0.rowNumber == updated.rowNumber }
                controller.replaceRecordsInMemory([updated])
                controller.recordUndo(title: "Przyjęcie: \(updated.rmaNumber)", before: before, after: [updated])
                controller.selectSingleRow(updated, column: .rmaNumber)
                env.statusBannerMessage = "Przyjęto do serwisu: \(updated.rmaNumber) (\(updated.serialIn))."
                Task { await controller.reloadData(env: env, fresh: true) }
            }
            .environment(env)
        }
        .sheet(item: $controller.editingRowRecord) { rec in
            EditExcelRMASheet(record: rec) { updated in
                let before = controller.allRecords.filter { $0.rowNumber == updated.rowNumber }
                controller.replaceRecordsInMemory([updated])
                controller.recordUndo(title: "Edycja wiersza \(updated.rmaNumber)", before: before, after: [updated])
                env.statusBannerMessage = "Zapisano zmiany w RMA \(updated.rmaNumber)."
            }
            .environment(env)
        }
        .sheet(isPresented: $controller.showReceiveExternalScanSheet) {
            ReceiveExternalRMASheet(record: nil) { updated in
                let before = controller.allRecords.filter { $0.rowNumber == updated.rowNumber }
                controller.replaceRecordsInMemory([updated])
                controller.recordUndo(title: "RMA zewn.: \(updated.rmaNumber)", before: before, after: [updated])
                controller.selectSingleRow(updated, column: .serialOut)
                env.statusBannerMessage = "Przyjęto z serwisu zewn.: \(updated.rmaNumber)."
                Task { await controller.reloadData(env: env, fresh: true) }
            }
            .environment(env)
        }
        .sheet(item: $controller.receivingExternalRecord) { rec in
            ReceiveExternalRMASheet(record: rec) { updated in
                controller.replaceRecordsInMemory([updated])
                controller.recordUndo(title: "RMA zewn.: \(updated.rmaNumber)", before: [rec], after: [updated])
                env.statusBannerMessage = "Przyjęto z serwisu zewn.: \(updated.rmaNumber)."
            }
            .environment(env)
        }
        .sheet(item: $controller.txtRecord) { rec in
            TxtAttachmentSheet(rmaNumber: rec.rmaNumber) {
                Task { await controller.reloadData(env: env, fresh: true) }
            }
            .environment(env)
        }
        .sheet(item: $controller.bulkEditTarget) { target in
            BulkColumnEditSheet(target: target) { newValue in
                Task {
                    await controller.applyBulkSingleValue(
                        env: env,
                        records: target.records,
                        column: target.column,
                        newValue: newValue
                    )
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { controller.crsClientTarget != nil },
            set: { if !$0 { controller.crsClientTarget = nil } }
        )) {
            if let client = controller.crsClientTarget {
                GenerateCRSSheet(clientName: client, scopeRmaNumbers: nil)
                    .environment(env)
            }
        }
        .sheet(isPresented: Binding(
            get: { controller.closeClientTarget != nil },
            set: { if !$0 { controller.closeClientTarget = nil } }
        )) {
            if let client = controller.closeClientTarget {
                CloseClientRMASheet(clientName: client, scopeRmaNumbers: nil) { closeRes, syncRes in
                    let touchedRows = Set(closeRes.updated.map(\.rowNumber))
                    let before = controller.allRecords.filter { touchedRows.contains($0.rowNumber) }
                    controller.replaceRecordsInMemory(closeRes.updated)
                    controller.recordUndo(title: "Zamknięcie pozycji (\(closeRes.updatedCount))", before: before, after: closeRes.updated)
                    var msg = "Zamknięto \(closeRes.updatedCount) poz. (list: \(closeRes.trackingNumber))."
                    if let syncRes {
                        msg += " Zaktualizowano SN: \(syncRes.updatedCount)."
                    }
                    env.statusBannerMessage = msg
                    Task { await controller.reloadData(env: env, fresh: true) }
                }
                .environment(env)
            }
        }
    }

    private var disabledStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "tablecells.badge.ellipsis")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Integracja Excel RMA jest wyłączona")
                .font(.title3.weight(.semibold))
            Text("Włącz połączenie z Windows Excel COM Bridge i skonfiguruj adres serwera oraz token API w Settings -> RMA Bridge.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("Otwórz Ustawienia...") {
                openSettings()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filterBar: some View {
        @Bindable var controller = env.excelRMAController
        let selectedCount = controller.selectedRowNumbers.count
        let readyRows = controller.allRecords.filter { $0.status == "Gotowe do odbioru" }
        let readyClientsList: [(client: String, count: Int)] = {
            var map: [String: Int] = [:]
            for r in readyRows where !r.client.isEmpty {
                map[r.client, default: 0] += 1
            }
            return map.map { (client: $0.key, count: $0.value) }
                .sorted { $0.client.localizedCaseInsensitiveCompare($1.client) == .orderedAscending }
        }()

        return HStack(spacing: 10) {
            Picker("Status", selection: $controller.statusFilter) {
                Text("Wszystkie statusy").tag("")
                ForEach(RMABridgeStatusCatalog.allowedStatuses, id: \.self) { st in
                    Text(st).tag(st)
                }
            }
            .frame(width: 220)
            .controlSize(.small)

            Picker("Klient", selection: $controller.clientFilter) {
                Text("Wszyscy klienci").tag("")
                ForEach(controller.distinctClients, id: \.self) { client in
                    Text(client).tag(client)
                }
            }
            .frame(width: 170)
            .controlSize(.small)

            if !readyRows.isEmpty {
                Menu {
                    ForEach(readyClientsList, id: \.client) { item in
                        Button("\(item.client) (\(item.count))") {
                            openWindow(
                                id: "dispatch-rma",
                                value: DispatchWindowContext(clientName: item.client)
                            )
                        }
                    }
                    Divider()
                    Button("Filtruj: Gotowe do odbioru") {
                        controller.statusFilter = "Gotowe do odbioru"
                    }
                } label: {
                    Label("Do wydania (\(readyRows.count))", systemImage: "shippingbox.fill")
                        .font(.caption.weight(.semibold))
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .tint(.mint)
                .help("Klienci z pozycjami 'Gotowe do odbioru' — kliknij aby otworzyć Wydanie / Wysyłka")
            }

            if !controller.statusFilter.isEmpty || !controller.clientFilter.isEmpty || !controller.searchText.isEmpty {
                Button("Wyczyść") {
                    controller.clearFilters()
                }
                .controlSize(.small)
            }

            Spacer()

            if selectedCount > 1 {
                Text("Zaznaczono: \(selectedCount) wierszy (\(controller.activeColumn.headerTitle)) — Ctrl+;: dziś | Cmd+V: wklej | Cmd+Z: cofnij")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            } else {
                Text("Dwuklik: edytuj | Ctrl+;: dziś | Cmd+V: wklej | Cmd+Z: cofnij")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let health = controller.health {
                HStack(spacing: 5) {
                    Circle()
                        .fill(health.serwisowyOpen ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(health.serwisowyOpen ? "AutoSave \(health.serwisowyAutosave == true ? "On" : "Off")" : "Rozłączono")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Text("\(controller.displayedRecords.count) / \(controller.allRecords.count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct BulkColumnEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let target: BulkColumnEditTarget
    let onApply: (String) -> Void

    @State private var valueText: String = ""
    @State private var selectedStatus: String = RMABridgeStatusCatalog.allowedStatuses.first ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Masowa edycja: \(target.column.headerTitle)")
                .font(.headline)

            Text("Wybrano \(target.records.count) wierszy (kolumna \(target.column.columnLetter)). Nowa wartość zostanie zapisana w SERWISOWY2026.xlsm.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if target.column == .status {
                Picker("Nowy status", selection: $selectedStatus) {
                    ForEach(RMABridgeStatusCatalog.allowedStatuses, id: \.self) { st in
                        Text(st).tag(st)
                    }
                }
            } else {
                TextField("Nowa wartość...", text: $valueText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        applyAndClose()
                    }
            }

            HStack {
                Spacer()
                Button("action.cancel") {
                    dismiss()
                }
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)

                Button("Zapisz w Excelu (\(target.records.count))") {
                    applyAndClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
                .disabled(target.column == .rmaNumber && valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
        .onAppear {
            if let first = target.records.first {
                let current = target.column.value(in: first)
                valueText = current
                if target.column == .status, RMABridgeStatusCatalog.allowedStatuses.contains(current) {
                    selectedStatus = current
                }
            }
        }
    }

    private func applyAndClose() {
        let out = target.column == .status ? selectedStatus : valueText
        onApply(out)
        dismiss()
    }
}

private struct ReceiveScanRMASheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let initialSerialOrRMA: String
    let onReceived: (RMABridgeRecord) -> Void

    @State private var query: String = ""
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Przyjmij do serwisu")
                .font(.headline)
            Text("Wpisz Nr seryjny przyjęty (kol. E) lub Nr RMA, aby ustawić status 'Przyjeto do serwisu' i dzisiejszą datę.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Nr seryjny lub RMA...", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    Task { await submit() }
                }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)
                Button("Przyjmij") {
                    Task { await submit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear {
            query = initialSerialOrRMA
        }
    }

    private func submit() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        let looksLikeRMA = trimmed.range(of: "^\\d{10}(-\\d{2})?$", options: .regularExpression) != nil
        let payload = looksLikeRMA
            ? RMABridgeReceiveRequest(rmaNumber: trimmed)
            : RMABridgeReceiveRequest(serialIn: trimmed)

        do {
            let updated = try await env.rmaBridge.receiveRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: payload
            )
            onReceived(updated)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
