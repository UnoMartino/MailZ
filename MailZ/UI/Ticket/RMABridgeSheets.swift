import SwiftUI

struct CreateExcelRMASheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let ticket: Ticket?
    let onCreated: (RMABridgeCreateResponse) -> Void

    init(ticket: Ticket? = nil, onCreated: @escaping (RMABridgeCreateResponse) -> Void) {
        self.ticket = ticket
        self.onCreated = onCreated
    }

    @State private var client: String = ""
    @State private var serialsText: String = ""
    @State private var deviceName: String = ""
    @State private var faultDescription: String = ""
    @State private var notesInternal: String = ""
    @State private var externalService: String = ""
    @State private var autoLookupPN: Bool = true
    @State private var pnPreviewMap: [String: String] = [:]
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    private var parsedSerials: [String] {
        serialsText
            .components(separatedBy: CharacterSet(charactersIn: "\n,;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.rectangle.on.folder")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create RMA in Excel")
                        .font(.headline)
                    Text("SERWISOWY2026.xlsm (Serwisy)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Form {
                TextField("Client (Klient)", text: $client)
                TextField("Device / Part Number (Nazwa urzadzenia)", text: $deviceName)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Serial Numbers (one per line or comma-separated)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Lookup PN") {
                            Task { await performLookup() }
                        }
                        .controlSize(.small)
                        .disabled(parsedSerials.isEmpty || isWorking)
                    }
                    TextEditor(text: $serialsText)
                        .font(.caption.monospaced())
                        .frame(height: 68)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    if !pnPreviewMap.isEmpty {
                        Text(pnPreviewMap.map { "\($0.key): \($0.value)" }.joined(separator: " | "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Auto-lookup missing Part Numbers from Numery_seryjne.xlsm", isOn: $autoLookupPN)
                    .font(.caption)

                TextField("Fault Description (Zgloszona usterka)", text: $faultDescription)
                TextField("External Service (optional, e.g. WD / Supermicro)", text: $externalService)
                TextField("Internal Notes (optional)", text: $notesInternal)
            }
            .formStyle(.grouped)
            .frame(maxHeight: 360)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Text("Positions to create: \(max(1, parsedSerials.count))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("action.cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    Task { await submit() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Create in Excel")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isWorking)
            }
        }
        .padding(16)
        .frame(width: 520)
        .onAppear {
            if let ticket {
                client = ticket.customerName ?? ticket.requesterName ?? ""
                deviceName = ticket.partNumber ?? ""
                serialsText = ticket.serialNumber ?? ""
            }
        }
    }

    private func performLookup() async {
        guard !parsedSerials.isEmpty else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let res = try await env.rmaBridge.lookupPN(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeLookupPnRequest(serials: parsedSerials, applyToSheet: false, includeOldWorkbook: false)
            )
            pnPreviewMap = res.matches
            if deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let firstSN = parsedSerials.first,
               let pn = res.matches[firstSN],
               parsedSerials.count == 1 {
                deviceName = pn
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submit() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        let serials = parsedSerials
        let req: RMABridgeCreateRequest
        if serials.count > 1 {
            let items = serials.map { sn in
                RMABridgeCreateItemInput(
                    deviceName: deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? pnPreviewMap[sn] : deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
                    serialIn: sn,
                    faultDescription: faultDescription.nilIfBlank,
                    notesInternal: notesInternal.nilIfBlank
                )
            }
            req = RMABridgeCreateRequest(
                count: items.count,
                client: client.nilIfBlank,
                deviceName: deviceName.nilIfBlank,
                faultDescription: faultDescription.nilIfBlank,
                notesInternal: notesInternal.nilIfBlank,
                externalService: externalService.nilIfBlank,
                autoLookupPn: autoLookupPN,
                items: items
            )
        } else {
            req = RMABridgeCreateRequest(
                count: 1,
                client: client.nilIfBlank,
                deviceName: deviceName.nilIfBlank,
                serialIn: serials.first,
                faultDescription: faultDescription.nilIfBlank,
                notesInternal: notesInternal.nilIfBlank,
                externalService: externalService.nilIfBlank,
                autoLookupPn: autoLookupPN,
                items: nil
            )
        }

        do {
            let created = try await env.rmaBridge.createRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: req
            )
            onCreated(created)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct EditExcelRMASheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let record: RMABridgeRecord
    let onSaved: (RMABridgeRecord) -> Void

    @State private var status: String = ""
    @State private var client: String = ""
    @State private var deviceName: String = ""
    @State private var serialIn: String = ""
    @State private var serialOut: String = ""
    @State private var externalService: String = ""
    @State private var externalRma: String = ""
    @State private var sentExternalDate: String = ""
    @State private var trackingToExternal: String = ""
    @State private var returnedExternalDate: String = ""
    @State private var trackingToClient: String = ""
    @State private var faultDescription: String = ""
    @State private var faultConfirmed: String = ""
    @State private var notesInternal: String = ""
    @State private var notesCrs: String = ""
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Edit Excel RMA \(record.rmaNumber)")
                    .font(.headline)
                Spacer()
                Text("Row \(record.rowNumber)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()

            Form {
                Section("Core") {
                    Picker("Status", selection: $status) {
                        ForEach(RMABridgeStatusCatalog.allowedStatuses, id: \.self) { st in
                            Text(st).tag(st)
                        }
                    }
                    TextField("Client", text: $client)
                    TextField("Device / PN", text: $deviceName)
                    TextField("Serial In", text: $serialIn)
                    TextField("Serial Out", text: $serialOut)
                }

                Section("External Service") {
                    TextField("External Service (N)", text: $externalService)
                    TextField("External RMA (O)", text: $externalRma)
                    TextField("Sent Date YYYY-MM-DD (P)", text: $sentExternalDate)
                    TextField("Tracking To External (Q)", text: $trackingToExternal)
                    TextField("Returned Date YYYY-MM-DD (R)", text: $returnedExternalDate)
                }

                Section("Delivery & Notes") {
                    TextField("Tracking To Client (I)", text: $trackingToClient)
                    TextField("Fault Description (L)", text: $faultDescription)
                    TextField("Fault Confirmed TAK/NIE (M)", text: $faultConfirmed)
                    TextField("Notes Internal (J)", text: $notesInternal)
                    TextField("Notes CRS (K)", text: $notesCrs)
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 420)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Spacer()
                Button("action.cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    Task { await save() }
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Save to Excel")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
            }
        }
        .padding(16)
        .frame(width: 520)
        .onAppear {
            status = record.status.isEmpty ? RMABridgeStatusCatalog.allowedStatuses[0] : record.status
            client = record.client
            deviceName = record.deviceName
            serialIn = record.serialIn
            serialOut = record.serialOut
            externalService = record.externalService
            externalRma = record.externalRma
            sentExternalDate = record.sentExternalDate ?? ""
            trackingToExternal = record.trackingToExternal
            returnedExternalDate = record.returnedExternalDate ?? ""
            trackingToClient = record.trackingToClient
            faultDescription = record.faultDescription
            faultConfirmed = record.faultConfirmed
            notesInternal = record.notesInternal
            notesCrs = record.notesCrs
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let patch = RMABridgeUpdateRequest(
            status: status,
            client: client,
            deviceName: deviceName,
            serialIn: serialIn,
            serialOut: serialOut,
            trackingToClient: trackingToClient,
            notesInternal: notesInternal,
            notesCrs: notesCrs,
            faultDescription: faultDescription,
            faultConfirmed: faultConfirmed,
            externalService: externalService,
            externalRma: externalRma,
            sentExternalDate: sentExternalDate,
            trackingToExternal: trackingToExternal,
            returnedExternalDate: returnedExternalDate
        )

        do {
            let updated = try await env.rmaBridge.updateRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                rmaNumber: record.rmaNumber,
                patch: patch
            )
            onSaved(updated)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ReceiveExternalRMASheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let record: RMABridgeRecord?
    let onUpdated: (RMABridgeRecord) -> Void

    private enum ScanField: Hashable {
        case rmaQuery
        case serialOut
    }

    @State private var rmaQuery: String = ""
    @State private var serialOut: String = ""
    @State private var keepOpenForNextScan: Bool = false
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?
    @State private var lastSuccessMessage: String?
    @FocusState private var focusedField: ScanField?

    init(record: RMABridgeRecord? = nil, onUpdated: @escaping (RMABridgeRecord) -> Void) {
        self.record = record
        self.onUpdated = onUpdated
    }

    private var previewMatches: (best: RMABridgeRecord?, pendingCount: Int, totalCount: Int) {
        if let record {
            return (record, 1, 1)
        }
        let needle = rmaQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return (nil, 0, 0) }
        let all = env.excelRMAController.allRecords
        var matched = all.filter { !$0.externalRma.isEmpty && $0.externalRma.lowercased() == needle }
        if matched.isEmpty {
            matched = all.filter { !$0.externalRma.isEmpty && $0.externalRma.lowercased().contains(needle) }
        }
        if matched.isEmpty {
            matched = all.filter { $0.rmaNumber.lowercased() == needle }
        }
        guard !matched.isEmpty else { return (nil, 0, 0) }

        let sorted = matched.sorted { lhs, rhs in
            priorityScore(for: lhs) < priorityScore(for: rhs)
        }
        let pendingCount = matched.filter { $0.status != "Gotowe do odbioru" && $0.status != "Zakonczone" }.count
        return (sorted.first, pendingCount, matched.count)
    }

    private func priorityScore(for rec: RMABridgeRecord) -> Int {
        let hasSerialOut = !rec.serialOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isDone = (rec.status == "Gotowe do odbioru" || rec.status == "Zakonczone")
        if rec.status == "Wysłane do serwisu zewnętrznego" && !hasSerialOut { return 0 }
        if !isDone && !hasSerialOut { return 1 }
        if !isDone { return 2 }
        if !hasSerialOut { return 3 }
        return 4
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(record.map { "Przyjmij z RMA zewnętrznego (\($0.rmaNumber))" } ?? "Przyjmij z RMA zewnętrznego")
                .font(.headline)

            Text("Zeskanuj najpierw Nr RMA zewnętrznego (lub Nr RMA) i naciśnij Enter, a następnie zeskanuj Nr seryjny nowego produktu i naciśnij Enter.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text("1. Nr RMA zewnętrznego (kol. O) lub Nr RMA (kol. A)")
                    .font(.caption.weight(.medium))
                TextField("Zeskanuj lub wpisz Nr RMA...", text: $rmaQuery)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .rmaQuery)
                    .disabled(record != nil || isWorking)
                    .onSubmit {
                        let trimmed = rmaQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        errorMessage = nil
                        focusedField = .serialOut
                    }
            }

            let preview = previewMatches
            if let matched = preview.best {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(matched.rmaNumber)
                                .font(.caption.monospaced().weight(.semibold))
                            if !matched.client.isEmpty {
                                Text(matched.client)
                                    .font(.caption.weight(.medium))
                            }
                            if preview.totalCount > 1 {
                                Text("pozostało \(preview.pendingCount) z \(preview.totalCount) do przyjęcia")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        let details = [matched.deviceName, matched.serialIn.isEmpty ? nil : "SN wej.: \(matched.serialIn)"]
                            .compactMap { $0 }
                            .filter { !$0.isEmpty }
                            .joined(separator: " | ")
                        if !details.isEmpty {
                            Text(details)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("2. Nr seryjny nowego / zwróconego produktu (kol. F)")
                    .font(.caption.weight(.medium))
                TextField("Zeskanuj lub wpisz Nr seryjny...", text: $serialOut)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .serialOut)
                    .disabled(isWorking)
                    .onSubmit {
                        let trimmedQuery = rmaQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedQuery.isEmpty else {
                            focusedField = .rmaQuery
                            return
                        }
                        Task { await submit() }
                    }
            }

            if record == nil {
                Toggle("Tryb ciągłego skanowania (nie zamykaj po zapisie)", isOn: $keepOpenForNextScan)
                    .font(.caption)
            }

            if let lastSuccessMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(lastSuccessMessage)
                        .font(.caption)
                        .foregroundStyle(.green)
                }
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

                Button {
                    Task { await submit() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Przyjmij z RMA zewn.")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(rmaQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(16)
        .frame(width: 470)
        .onAppear {
            if let record {
                rmaQuery = record.externalRma.isEmpty ? record.rmaNumber : record.externalRma
                serialOut = record.serialOut
                DispatchQueue.main.async {
                    focusedField = .serialOut
                }
            } else {
                DispatchQueue.main.async {
                    focusedField = .rmaQuery
                }
            }
        }
    }

    private func submit() async {
        let trimmedQuery = rmaQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            focusedField = .rmaQuery
            return
        }

        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        let payload: RMABridgeReceiveExternalRequest
        if let record {
            payload = RMABridgeReceiveExternalRequest(
                rmaNumber: record.rmaNumber,
                serialOut: serialOut.nilIfBlank
            )
        } else {
            let looksLikeInternalRMA = trimmedQuery.range(of: "^\\d{10}(-\\d{2})?$", options: .regularExpression) != nil
            if looksLikeInternalRMA {
                payload = RMABridgeReceiveExternalRequest(
                    rmaNumber: trimmedQuery,
                    serialOut: serialOut.nilIfBlank
                )
            } else {
                payload = RMABridgeReceiveExternalRequest(
                    externalRma: trimmedQuery,
                    serialOut: serialOut.nilIfBlank
                )
            }
        }

        do {
            let updated = try await env.rmaBridge.receiveExternalRMA(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: payload
            )
            onUpdated(updated)
            if record == nil && keepOpenForNextScan {
                let snInfo = updated.serialOut.isEmpty ? "" : " (SN: \(updated.serialOut))"
                lastSuccessMessage = "Przyjęto \(updated.rmaNumber)\(snInfo). Gotowy na kolejny skan."
                rmaQuery = ""
                serialOut = ""
                DispatchQueue.main.async {
                    focusedField = .rmaQuery
                }
            } else {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CloseClientRMASheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let clientName: String
    let scopeRmaNumbers: [String]?
    let onCompleted: (RMABridgeCloseClientResponse, RMABridgeSyncExchangesResponse?) -> Void

    @State private var trackingNumber: String = ""
    @State private var syncSerials: Bool = true
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Close Client Positions (\(clientName))")
                .font(.headline)

            Text("Marks matching 'Gotowe do odbioru' rows as 'Zakonczone' with today's shipped date and tracking number.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("FedEx / Courier Tracking Number (col I)", text: $trackingNumber)
                .textFieldStyle(.roundedBorder)

            Toggle("Also update Numery_seryjne.xlsm (Aktualizuj Numery Seryjne)", isOn: $syncSerials)
                .font(.caption)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Close Positions") {
                    Task { await submit() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trackingNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    private func submit() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let closeRes = try await env.rmaBridge.closeClient(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeCloseClientRequest(
                    client: clientName,
                    trackingNumber: trackingNumber.trimmingCharacters(in: .whitespacesAndNewlines),
                    rmaNumbers: scopeRmaNumbers
                )
            )
            var syncRes: RMABridgeSyncExchangesResponse?
            if syncSerials && closeRes.updatedCount > 0 {
                syncRes = try? await env.rmaBridge.syncExchanges(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    payload: RMABridgeSyncExchangesRequest(
                        client: clientName,
                        rmaNumbers: closeRes.updated.map(\.rmaNumber),
                        todayOnly: false
                    )
                )
            }
            onCompleted(closeRes, syncRes)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct GenerateCRSSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let clientName: String
    let scopeRmaNumbers: [String]?

    @State private var language: String = "PL"
    @State private var onlyTicketRMAs: Bool = false
    @State private var generatedInfo: RMABridgeCrsInfo?
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "doc.text.fill")
                    .foregroundStyle(Color.accentColor)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CRS Settlement (Rozliczenie serwisowe)")
                        .font(.headline)
                    Text("Client: \(clientName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Picker("Template Language", selection: $language) {
                Text("Polish (Rozliczenie serwisowe.docx)").tag("PL")
                Text("English (ANG Rozliczenie serwisowe.docx)").tag("ANG")
            }
            .pickerStyle(.radioGroup)

            if let scopeRmaNumbers, !scopeRmaNumbers.isEmpty {
                Toggle("Limit CRS to this ticket's RMAs only (\(scopeRmaNumbers.count))", isOn: $onlyTicketRMAs)
                    .font(.caption)
            }

            if let info = generatedInfo {
                let attachFilename = info.preferredAttachmentFilename
                VStack(alignment: .leading, spacing: 6) {
                    Label("Generated: \(attachFilename)", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                    if info.pdfFilename != nil {
                        Text("Zapisano PDF i DOCX w folderze Rozliczenia.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !info.includedRmas.isEmpty {
                        Text("Included RMAs: \(info.includedRmas.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Button("Attach PDF to Quick Reply") {
                            Task { await attachToQuickReply(filename: attachFilename) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Download & Reveal") {
                            Task { await revealInFinder(filename: attachFilename) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 2)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Button("Delete Latest CRS", role: .destructive) {
                    Task { await deleteLatest() }
                }
                .controlSize(.regular)
                .disabled(isWorking)

                Spacer()

                Button("action.close") {
                    dismiss()
                }
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)

                Button {
                    Task { await generate() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Generate CRS")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isWorking)
            }
        }
        .padding(16)
        .frame(width: 500)
    }

    private func generate() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let rmas = onlyTicketRMAs ? scopeRmaNumbers : nil
            generatedInfo = try await env.rmaBridge.generateCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeGenerateCrsRequest(client: clientName, language: language, rmaNumbers: rmas)
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func attachToQuickReply(filename: String) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let localURL = try await env.rmaBridge.downloadCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                filename: filename
            )
            env.pendingQuickReplyAttachmentURLs.append(localURL)
            env.statusBannerMessage = "Dodano \(filename) do Quick Reply."
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revealInFinder(filename: String) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let localURL = try await env.rmaBridge.downloadCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                filename: filename
            )
            NSWorkspace.shared.activateFileViewerSelecting([localURL])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteLatest() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let deleted = try await env.rmaBridge.deleteLatestCRS(baseURL: env.settingsStore.data.rmaBridgeBaseURL)
            generatedInfo = nil
            env.statusBannerMessage = "Usunieto CRS: \(deleted.filename)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct TxtAttachmentSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let rmaNumber: String
    let onChanged: () -> Void

    @State private var filename: String = "rozwiazanie.txt"
    @State private var content: String = ""
    @State private var isLoaded: Bool = false
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("[TXT] Attachment for RMA \(rmaNumber)")
                    .font(.headline)
                Spacer()
            }

            TextField("Filename (e.g. rozwiazanie.txt)", text: $filename)
                .textFieldStyle(.roundedBorder)

            TextEditor(text: $content)
                .font(.caption.monospaced())
                .frame(minHeight: 240)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Remove [TXT]", role: .destructive) {
                    Task { await deleteTxt() }
                }
                .disabled(isWorking)

                Spacer()

                Button("action.cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save to Excel") {
                    Task { await saveTxt() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(16)
        .frame(width: 560, height: 420)
        .task {
            guard !isLoaded else { return }
            isLoaded = true
            if let existing = try? await env.rmaBridge.getTxtAttachment(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                rmaNumber: rmaNumber
            ) {
                filename = existing.filename
                content = existing.content
            }
        }
    }

    private func saveTxt() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            _ = try await env.rmaBridge.putTxtAttachment(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                rmaNumber: rmaNumber,
                payload: RMABridgeTxtUploadRequest(filename: filename, content: content)
            )
            onChanged()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteTxt() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await env.rmaBridge.deleteTxtAttachment(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                rmaNumber: rmaNumber
            )
            onChanged()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
