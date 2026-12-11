import SwiftUI

struct RMABridgeInspectorSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let ticket: Ticket
    let notes: [TicketNote]

    @State private var records: [RMABridgeRecord] = []
    @State private var loadedTicketId: UUID?
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var isExpandedList: Bool = true
    @State private var selectedRecordId: String?

    @State private var showCreateSheet: Bool = false
    @State private var editingRecord: RMABridgeRecord?
    @State private var receivingExternalRecord: RMABridgeRecord?
    @State private var txtRecord: RMABridgeRecord?
    @State private var showCloseClientSheet: Bool = false
    @State private var showCRSSheet: Bool = false

    private var ticketNotes: [TicketNote] {
        notes.filter { $0.ticketId == ticket.id }
    }

    private var noteRmaHint: String? {
        for note in ticketNotes {
            let trimmed = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if let extracted = TicketCustomFieldsExtractor.extract(subject: "", bodyPlain: trimmed).rmaNumber {
                return extracted
            }
        }
        return nil
    }

    private var visibleRecords: [RMABridgeRecord] {
        if loadedTicketId == ticket.id {
            return records
        }
        return env.rmaBridgeRecordsCache[ticket.id] ?? []
    }

    private var baseRMALabel: String {
        let fromTicket = ticket.rmaNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromTicket.isEmpty {
            return fromTicket
        }
        if let hint = noteRmaHint, !hint.isEmpty {
            return hint
        }
        return visibleRecords.first?.rmaBase ?? ""
    }

    private var activeClientName: String {
        if let firstClient = visibleRecords.first(where: { !$0.client.isEmpty })?.client {
            return firstClient
        }
        return ticket.customerName ?? ticket.requesterName ?? ""
    }

    private var hasLookupCandidate: Bool {
        if effectiveRmaQuery() != nil { return true }
        let sn = ticket.serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return sn.count >= 4
    }

    var body: some View {
        let activeRecords = visibleRecords

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Excel RMA", systemImage: "tablecells")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if !activeRecords.isEmpty {
                    Text("\(activeRecords.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.mini)
                }
                Button {
                    Task { await fetchRecords(fresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh from SERWISOWY2026.xlsm")
            }

            if let errorMessage, loadedTicketId == ticket.id {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if activeRecords.isEmpty {
                if (isLoading && loadedTicketId == ticket.id) || (loadedTicketId != ticket.id && hasLookupCandidate) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading Excel RMA...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(baseRMALabel.isEmpty ? "No linked Excel RMA record yet." : "No Excel rows matched '\(baseRMALabel)'.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button {
                            showCreateSheet = true
                        } label: {
                            Label("Create RMA in Excel", systemImage: "plus.circle")
                                .font(.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            } else {
                DisclosureGroup(isExpanded: $isExpandedList) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(activeRecords) { rec in
                            recordCard(rec, totalCount: activeRecords.count)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack(spacing: 6) {
                        Text(baseRMALabel.isEmpty ? activeRecords[0].rmaBase : baseRMALabel)
                            .font(.caption.monospaced().weight(.semibold))
                        if let first = activeRecords.first {
                            statusPill(first.status)
                        }
                    }
                }

                // Batch actions for client / CRS / Serial sync
                HStack(spacing: 6) {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("New RMA", systemImage: "plus")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !activeClientName.isEmpty {
                        Button {
                            let readyRMAs = activeRecords
                                .filter { $0.status == "Gotowe do odbioru" }
                                .map(\.rmaNumber)
                            openWindow(
                                id: "dispatch-rma",
                                value: DispatchWindowContext(
                                    clientName: activeClientName,
                                    preselectedRmaNumbers: readyRMAs,
                                    preferredTicketId: ticket.id,
                                    preferredThreadId: ticket.threadId
                                )
                            )
                        } label: {
                            Label("Wydanie", systemImage: "shippingbox")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("Otwórz okno Wydanie / Wysyłka dla \(activeClientName)")

                        Button {
                            showCRSSheet = true
                        } label: {
                            Label("CRS", systemImage: "doc.text")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Generate CRS settlement for \(activeClientName)")

                        Button {
                            showCloseClientSheet = true
                        } label: {
                            Label("Close", systemImage: "checkmark.circle")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Close 'Gotowe do odbioru' rows with tracking number")
                    }
                }
            }
        }
        .task(id: "\(ticket.id.uuidString)-\(ticket.rmaNumber ?? "")-\(ticket.serialNumber ?? "")-\(noteRmaHint ?? "")-\(env.inspectorRefreshToken.uuidString)") {
            await fetchRecords(fresh: false)
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateExcelRMASheet(ticket: ticket) { res in
                Task {
                    _ = try? await env.ticketWorkflow.updateCustomFields(
                        ticketId: ticket.id,
                        serialNumber: ticket.serialNumber,
                        partNumber: ticket.partNumber,
                        customerName: ticket.customerName,
                        rmaNumber: res.rmaBase
                    )
                    env.statusBannerMessage = "Utworzono RMA \(res.rmaBase) w Excelu (\(res.created.count) poz.)."
                    await fetchRecords(fresh: true)
                    env.triggerRefresh([.list, .inspector])
                }
            }
            .environment(env)
        }
        .sheet(item: $editingRecord) { rec in
            EditExcelRMASheet(record: rec) { _ in
                Task { await fetchRecords(fresh: true) }
            }
            .environment(env)
        }
        .sheet(item: $receivingExternalRecord) { rec in
            ReceiveExternalRMASheet(record: rec) { _ in
                Task { await fetchRecords(fresh: true) }
            }
            .environment(env)
        }
        .sheet(item: $txtRecord) { rec in
            TxtAttachmentSheet(rmaNumber: rec.rmaNumber) {
                Task { await fetchRecords(fresh: true) }
            }
            .environment(env)
        }
        .sheet(isPresented: $showCloseClientSheet) {
            CloseClientRMASheet(
                clientName: activeClientName,
                scopeRmaNumbers: visibleRecords.map(\.rmaNumber)
            ) { closeRes, syncRes in
                var msg = "Zamknieto \(closeRes.updatedCount) poz. (list: \(closeRes.trackingNumber))."
                if let syncRes {
                    msg += " Zaktualizowano SN: \(syncRes.updatedCount)."
                }
                env.statusBannerMessage = msg
                Task { await fetchRecords(fresh: true) }
            }
            .environment(env)
        }
        .sheet(isPresented: $showCRSSheet) {
            GenerateCRSSheet(
                clientName: activeClientName,
                scopeRmaNumbers: visibleRecords.map(\.rmaNumber)
            )
            .environment(env)
        }
    }

    @ViewBuilder
    private func recordCard(_ rec: RMABridgeRecord, totalCount: Int) -> some View {
        let isSelected = selectedRecordId == rec.id || totalCount == 1
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    selectedRecordId = (selectedRecordId == rec.id) ? nil : rec.id
                } label: {
                    HStack(spacing: 6) {
                        Text(rec.rmaNumber)
                            .font(.caption.monospaced().weight(.semibold))
                        statusPill(rec.status)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    editingRecord = rec
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("Edit row")
            }

            if !rec.deviceName.isEmpty || !rec.serialIn.isEmpty {
                Text([rec.deviceName, rec.serialIn.isEmpty ? nil : "SN: \(rec.serialIn)"].compactMap { $0 }.joined(separator: " | "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if isSelected {
                VStack(alignment: .leading, spacing: 3) {
                    if !rec.client.isEmpty {
                        detailLine("Client", rec.client)
                    }
                    if !rec.serialOut.isEmpty {
                        detailLine("SN Out", rec.serialOut)
                    }
                    if let d = rec.receivedDate {
                        detailLine("Received", d)
                    }
                    if !rec.externalService.isEmpty || !rec.externalRma.isEmpty {
                        detailLine("External", [rec.externalService, rec.externalRma].filter { !$0.isEmpty }.joined(separator: " / "))
                    }
                    if let d = rec.returnedExternalDate {
                        detailLine("Ext Return", d)
                    }
                    if !rec.trackingToClient.isEmpty {
                        detailLine("Tracking", rec.trackingToClient)
                    }
                    if let d = rec.shippedToClientDate {
                        detailLine("Shipped", d)
                    }
                    if !rec.faultDescription.isEmpty {
                        detailLine("Fault", rec.faultDescription)
                    }
                    if !rec.notesCrs.isEmpty {
                        detailLine("CRS Note", rec.notesCrs)
                    }
                    if let txtName = rec.txtFilename, !txtName.isEmpty {
                        Button {
                            txtRecord = rec
                        } label: {
                            Label("[TXT] \(txtName)", systemImage: "doc.plaintext")
                                .font(.caption2)
                        }
                        .buttonStyle(.link)
                    } else if !rec.notesInternal.isEmpty {
                        detailLine("Internal", rec.notesInternal)
                    }

                    HStack(spacing: 6) {
                        if rec.status == "Oczekuje na przyjecie" || rec.status == "Oczekuje na przyjecie (CS)" {
                            Button("Receive") {
                                Task { await markReceived(rec) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        if rec.status == "Wysłane do serwisu zewnętrznego" || (!rec.externalRma.isEmpty && rec.status != "Gotowe do odbioru" && rec.status != "Zakonczone") {
                            Button("Return Ext") {
                                receivingExternalRecord = rec
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Button("[TXT]") {
                            txtRecord = rec
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.top, 3)
                }
                .padding(.top, 2)
            }
        }
        .padding(7)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("\(label):")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func statusPill(_ status: String) -> some View {
        let color = RMABridgeStatusCatalog.badgeColor(for: status)
        Text(status)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func fetchRecords(fresh: Bool) async {
        let requestTicketId = ticket.id
        if loadedTicketId != requestTicketId {
            loadedTicketId = requestTicketId
            errorMessage = nil
            selectedRecordId = nil
            let cached = env.rmaBridgeRecordsCache[requestTicketId] ?? []
            records = cached
            isExpandedList = (cached.count == 1)
            let cachedTracking = cached.first(where: { !$0.trackingToClient.isEmpty })?.trackingToClient ?? ""
            if env.activeExcelTrackingNumber != cachedTracking {
                env.activeExcelTrackingNumber = cachedTracking
            }
        }

        guard env.settingsStore.data.rmaBridgeEnabled else {
            records = []
            if !env.activeExcelTrackingNumber.isEmpty {
                env.activeExcelTrackingNumber = ""
            }
            return
        }

        let rmaQuery = effectiveRmaQuery()
        let serials: [String] = {
            guard let snRaw = ticket.serialNumber else { return [] }
            return snRaw
                .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 4 }
        }()

        if (rmaQuery == nil || rmaQuery?.isEmpty == true) && serials.isEmpty {
            records = []
            env.rmaBridgeRecordsCache[requestTicketId] = []
            isExpandedList = false
            if !env.activeExcelTrackingNumber.isEmpty {
                env.activeExcelTrackingNumber = ""
            }
            return
        }

        isLoading = true
        errorMessage = nil
        defer {
            if ticket.id == requestTicketId {
                isLoading = false
            }
        }

        do {
            let baseURL = env.settingsStore.data.rmaBridgeBaseURL
            var collected: [RMABridgeRecord] = []

            if let rmaQuery, !rmaQuery.isEmpty {
                let res = try await env.rmaBridge.listRMA(baseURL: baseURL, rma: rmaQuery, limit: 100, fresh: fresh)
                guard !Task.isCancelled, ticket.id == requestTicketId else { return }
                collected.append(contentsOf: res.items)
            }

            if collected.isEmpty, !serials.isEmpty {
                var seenIds: Set<String> = []
                for sn in serials.prefix(4) {
                    let res = try await env.rmaBridge.listRMA(baseURL: baseURL, sn: sn, limit: 25, fresh: fresh)
                    guard !Task.isCancelled, ticket.id == requestTicketId else { return }
                    for item in res.items where seenIds.insert(item.id).inserted {
                        collected.append(item)
                    }
                }
            }

            guard !Task.isCancelled, ticket.id == requestTicketId else { return }
            let sorted = collected.sorted {
                if $0.rmaBase != $1.rmaBase { return $0.rmaBase > $1.rmaBase }
                return $0.rmaSuffix < $1.rmaSuffix
            }
            let hadRecordsBefore = !records.isEmpty
            records = sorted
            env.rmaBridgeRecordsCache[requestTicketId] = sorted
            if !hadRecordsBefore {
                isExpandedList = (sorted.count == 1)
            }
            let nextTracking = sorted.first(where: { !$0.trackingToClient.isEmpty })?.trackingToClient ?? ""
            if env.activeExcelTrackingNumber != nextTracking {
                env.activeExcelTrackingNumber = nextTracking
            }
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled, ticket.id == requestTicketId else { return }
            errorMessage = error.localizedDescription
            if !env.activeExcelTrackingNumber.isEmpty {
                env.activeExcelTrackingNumber = ""
            }
        }
    }

    private func effectiveRmaQuery() -> String? {
        if let rma = ticket.rmaNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !rma.isEmpty {
            return rma
        }
        return noteRmaHint
    }

    private func markReceived(_ rec: RMABridgeRecord) async {
        do {
            _ = try await env.rmaBridge.receiveRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeReceiveRequest(rmaNumber: rec.rmaNumber)
            )
            await fetchRecords(fresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
