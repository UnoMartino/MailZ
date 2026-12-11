import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

private struct DispatchMatchedThread: Identifiable, Hashable {
    var id: UUID { thread.id }
    let ticket: Ticket?
    let thread: EmailThread
    let matchedRMAs: [String]
}

private struct PreparedDispatchEmail: Identifiable {
    let id = UUID()
    let targetTicket: Ticket?
    let targetThread: EmailThread
    let request: OutgoingComposeRequest
    let renderedHTMLBody: String
    let renderedPlainBody: String
    let localAttachmentURLs: [URL]
    let reopenContext: ComposerDraftContext
    let excelSummaryLines: [String]
}

struct DispatchRMAWindowView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    let context: DispatchWindowContext

    @State private var selectedClient: String = ""
    @State private var selectedRmaNumbers: Set<String> = []
    @State private var crsMode: DispatchCRSMode = .pl
    @State private var printCopies: Int = 1
    @State private var existingCRSList: [RMABridgeCrsInfo] = []
    @State private var activeCRS: RMABridgeCrsInfo?

    @State private var trackingNumber: String = ""
    @State private var closeExcelRows: Bool = true
    @State private var syncSerials: Bool = true
    @State private var closeMailZTickets: Bool = true

    @State private var templates: [CannedResponse] = []
    @State private var selectedTemplateShortcut: String = ""
    @State private var attachCRSForEmail: Bool = true
    @State private var matchedThreads: [DispatchMatchedThread] = []
    @State private var selectedTargetThreadId: UUID?

    @State private var preparedEmailPreview: PreparedDispatchEmail?
    @State private var quickLookURL: URL?

    @State private var isLoadingCRS: Bool = false
    @State private var isLoadingThreads: Bool = false
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?
    @State private var hasInitialized: Bool = false

    private var readyRecordsAll: [RMABridgeRecord] {
        env.excelRMAController.allRecords.filter { $0.status == "Gotowe do odbioru" }
    }

    private var readyClients: [(client: String, count: Int)] {
        var counts: [String: Int] = [:]
        for rec in readyRecordsAll where !rec.client.isEmpty {
            counts[rec.client, default: 0] += 1
        }
        return counts
            .map { (client: $0.key, count: $0.value) }
            .sorted { $0.client.localizedCaseInsensitiveCompare($1.client) == .orderedAscending }
    }

    private var readyRecordsForClient: [RMABridgeRecord] {
        guard !selectedClient.isEmpty else { return [] }
        return readyRecordsAll.filter { $0.client.localizedCaseInsensitiveCompare(selectedClient) == .orderedSame }
    }

    private var selectedRecords: [RMABridgeRecord] {
        readyRecordsForClient.filter { selectedRmaNumbers.contains($0.rmaNumber) }
    }

    private var selectedTemplate: CannedResponse? {
        guard !selectedTemplateShortcut.isEmpty else { return nil }
        return templates.first { $0.shortcut == selectedTemplateShortcut }
    }

    private var activePrinterName: String {
        let configured = env.settingsStore.data.rmaDefaultPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? "RICOH" : configured
    }

    private var templateUsesTrackingVar: Bool {
        guard let tpl = selectedTemplate else { return false }
        return tpl.htmlContent.contains("{{tracking_number}}") || tpl.plainFallback.contains("{{tracking_number}}")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if !env.settingsStore.data.rmaBridgeEnabled {
                ContentUnavailableView(
                    "Integracja Excel RMA jest wyłączona",
                    systemImage: "tablecells.badge.ellipsis",
                    description: Text("Włącz połączenie z Bridge w Settings -> RMA Bridge.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        readyItemsSection
                        crsAndPrintSection
                        trackingAndExcelSection
                        emailNotificationSection
                    }
                    .padding(16)
                }
            }

            if let errorMessage {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.08))
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 740, minHeight: 620)
        .quickLookPreview($quickLookURL)
        .sheet(item: $preparedEmailPreview) { prepared in
            DispatchEmailConfirmationSheet(
                prepared: prepared,
                isWorking: isWorking,
                onCancel: {
                    preparedEmailPreview = nil
                },
                onOpenComposer: {
                    let reopen = prepared.reopenContext
                    preparedEmailPreview = nil
                    openWindow(id: "composer", value: reopen)
                },
                onConfirmAndSend: {
                    Task { await commitDispatch(preparedEmail: prepared) }
                }
            )
            .environment(env)
        }
        .task {
            await initializeWindow()
        }
        .onChange(of: selectedClient) { oldVal, newVal in
            guard hasInitialized, oldVal != newVal, !newVal.isEmpty else { return }
            Task { await handleClientChanged(to: newVal, preselectRMAs: []) }
        }
        .onChange(of: selectedRmaNumbers) { _, _ in
            guard hasInitialized else { return }
            Task { await refreshMatchedThreads() }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("Wydanie i wysyłka RMA")
                    .font(.headline)
                Text("CRS i druk na \(activePrinterName) · list przewozowy, zamknięcie w Excelu i wysyłka maila")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            HStack(spacing: 6) {
                Text("Klient:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Picker("Klient", selection: $selectedClient) {
                    if readyClients.isEmpty {
                        Text("Brak pozycji Gotowe do odbioru").tag("")
                    }
                    ForEach(readyClients, id: \.client) { item in
                        Text("\(item.client) (\(item.count))").tag(item.client)
                    }
                    if !selectedClient.isEmpty && !readyClients.contains(where: { $0.client.caseInsensitiveCompare(selectedClient) == .orderedSame }) {
                        Text("\(selectedClient) (0)").tag(selectedClient)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
            }

            Button {
                Task {
                    await env.excelRMAController.reloadData(env: env, fresh: true)
                    await reloadCRSList()
                    await refreshMatchedThreads()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help("Odśwież dane z Excela i listy CRS")
            .disabled(isWorking)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Section 1: Ready Items Checklist

    private var readyItemsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("1. Pozycje gotowe do odbioru (\(selectedRecords.count) / \(readyRecordsForClient.count) zaznaczonych)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !readyRecordsForClient.isEmpty {
                        Button("Zaznacz wszystkie") {
                            selectedRmaNumbers = Set(readyRecordsForClient.map(\.rmaNumber))
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)

                        Button("Odznacz") {
                            selectedRmaNumbers.removeAll()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }

                if readyRecordsForClient.isEmpty {
                    Text("Wybrany klient nie ma obecnie wierszy ze statusem 'Gotowe do odbioru'.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 4) {
                        ForEach(readyRecordsForClient) { rec in
                            let isChecked = selectedRmaNumbers.contains(rec.rmaNumber)
                            HStack(spacing: 10) {
                                Toggle(isOn: Binding(
                                    get: { isChecked },
                                    set: { val in
                                        if val { selectedRmaNumbers.insert(rec.rmaNumber) }
                                        else { selectedRmaNumbers.remove(rec.rmaNumber) }
                                    }
                                )) {
                                    HStack(spacing: 10) {
                                        Text(rec.rmaNumber)
                                            .font(.caption.monospaced().weight(.semibold))
                                            .frame(width: 112, alignment: .leading)
                                        Text(rec.deviceName.isEmpty ? "-" : rec.deviceName)
                                            .font(.caption)
                                            .frame(width: 140, alignment: .leading)
                                            .lineLimit(1)
                                        let snFlow = rec.serialOut.isEmpty
                                            ? rec.serialIn
                                            : "\(rec.serialIn) -> \(rec.serialOut)"
                                        Text(snFlow)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        if !rec.notesCrs.isEmpty {
                                            Text(rec.notesCrs)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                isChecked ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.025),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Section 2: CRS & RICOH Printing

    private var crsAndPrintSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("2. Rozliczenie CRS i wydruk na \(activePrinterName) (Faza A — przed pakowaniem)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if isLoadingCRS {
                        ProgressView().controlSize(.small)
                    }
                }

                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Text("CRS:")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()

                        Picker("Szablon CRS", selection: $crsMode) {
                            ForEach(DispatchCRSMode.allCases) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 225)
                    }

                    Stepper("Kopie: \(printCopies)", value: $printCopies, in: 1...10)
                        .fixedSize()

                    Spacer()

                    Button {
                        Task { await generateCRS(andPrint: false) }
                    } label: {
                        Label("Generuj CRS", systemImage: "doc.badge.plus")
                    }
                    .controlSize(.regular)
                    .disabled(crsMode == .none || selectedRecords.isEmpty || isWorking)

                    Button {
                        Task { await generateCRS(andPrint: true) }
                    } label: {
                        Label("Generuj i drukuj", systemImage: "printer.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(crsMode == .none || selectedRecords.isEmpty || isWorking)
                }

                if !existingCRSList.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ostatnie CRS klienta (dopasowanie po numerach RMA):")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        ForEach(existingCRSList.prefix(5), id: \.filename) { crs in
                            let crsSet = Set(crs.includedRmas)
                            let isExactRMAMatch = !selectedRmaNumbers.isEmpty && crsSet == selectedRmaNumbers
                            let isSelected = activeCRS?.filename == crs.filename

                            HStack(spacing: 8) {
                                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(crs.crsNumber.isEmpty ? crs.filename : crs.crsNumber)
                                            .font(.caption.monospaced().weight(.semibold))
                                        Text("(\(crs.language))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        if crs.pdfFilename != nil {
                                            Text("PDF")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.15), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                        if isExactRMAMatch {
                                            Text("Dopasowany do wybranych RMA")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }

                                    if !crs.includedRmas.isEmpty {
                                        Text("RMA: \(crs.includedRmas.joined(separator: ", "))")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                if !crs.includedRmas.isEmpty && !isExactRMAMatch {
                                    Button("Zaznacz te RMA") {
                                        let available = Set(readyRecordsForClient.map(\.rmaNumber))
                                        let overlap = available.intersection(crsSet)
                                        if !overlap.isEmpty {
                                            selectedRmaNumbers = overlap
                                        }
                                        activeCRS = crs
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.caption2)
                                }
                            }
                            .padding(8)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.025),
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                activeCRS = (activeCRS?.filename == crs.filename) ? nil : crs
                            }
                        }
                    }
                }

                if let activeCRS {
                    HStack(spacing: 8) {
                        Label("Aktywny CRS: \(activeCRS.preferredAttachmentFilename)", systemImage: "doc.text.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await previewCRS(activeCRS) }
                        } label: {
                            Label("Podgląd PDF", systemImage: "eye")
                        }
                        .controlSize(.small)
                        .disabled(isWorking)

                        Button {
                            Task { await printCRS(activeCRS) }
                        } label: {
                            Label("Drukuj na \(activePrinterName)", systemImage: "printer")
                        }
                        .controlSize(.small)
                        .disabled(isWorking)
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Section 3: Tracking & Excel Closing

    private var trackingAndExcelSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("3. List przewozowy i zamknięcie w Excelu (Faza B)")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    TextField("Nr listu przewozowego (opcjonalny — np. z skanera lub pusty)", text: $trackingNumber)
                        .textFieldStyle(.roundedBorder)

                    Button("Odbiór osobisty") {
                        trackingNumber = "Odbiór osobisty"
                    }
                    .controlSize(.regular)

                    if !trackingNumber.isEmpty {
                        Button("Wyczyść") {
                            trackingNumber = ""
                        }
                        .controlSize(.regular)
                    }
                }

                HStack(spacing: 18) {
                    Toggle("Zamknij w Excelu (Zakończone + dzisiejsza data)", isOn: $closeExcelRows)
                        .fixedSize()
                    Toggle("Aktualizuj Numery_seryjne.xlsm", isOn: $syncSerials)
                        .fixedSize()
                        .disabled(!closeExcelRows)
                    Toggle("Oznacz tickety w MailZ jako Closed", isOn: $closeMailZTickets)
                        .fixedSize()
                }
                .font(.caption)
            }
            .padding(6)
        }
    }

    // MARK: - Section 4: Mail Notification

    private var emailNotificationSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("4. Powiadomienie mailowe (opcjonalnie, 1 wybrany wątek)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if isLoadingThreads {
                        ProgressView().controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    Text("Szablon:")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)

                    Picker("Szablon wiadomości", selection: $selectedTemplateShortcut) {
                        Text("Bez maila").tag("")
                        ForEach(templates) { tpl in
                            Text("\(tpl.shortcut) — \(tpl.title)").tag(tpl.shortcut)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if selectedTemplate != nil && activeCRS != nil {
                        Toggle("Dołącz PDF CRS", isOn: $attachCRSForEmail)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                    }
                }

                if selectedTemplate != nil {
                    if matchedThreads.isEmpty {
                        Text("Nie znaleziono pasującego wątku w MailZ dla zaznaczonych RMA/SN. Wybierz inny szablon lub utwórz wiadomość ręcznie.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        HStack(spacing: 10) {
                            Text("Wątek odpowiedzi:")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 120, alignment: .leading)

                            Picker("Docelowy wątek odpowiedzi (1 mail)", selection: $selectedTargetThreadId) {
                                ForEach(matchedThreads) { item in
                                    let ticketCode = item.ticket.map { "\($0.displayCode): " } ?? ""
                                    let rmaHint = item.matchedRMAs.isEmpty ? "" : " [\(item.matchedRMAs.joined(separator: ", "))]"
                                    Text("\(ticketCode)\(item.thread.displaySubject)\(rmaHint)")
                                        .tag(Optional(item.thread.id))
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        let uniqueTicketCount = Set(matchedThreads.compactMap { $0.ticket?.id }).count
                        if uniqueTicketCount > 0 && closeMailZTickets {
                            Text("Wysłana zostanie 1 odpowiedź do wybranego wątku, a wszystkie powiązane tickety (\(uniqueTicketCount)) otrzymają status Closed.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if templateUsesTrackingVar && trackingNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Uwaga: wybrany szablon używa zmiennej {{tracking_number}}, a pole listu przewozowego jest puste.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Button("Zamknij okno") {
                dismiss()
            }
            .controlSize(.regular)
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button {
                Task { await handlePrimaryAction() }
            } label: {
                if isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Text(selectedTemplate != nil ? "Podgląd i potwierdź wysyłkę..." : "Zatwierdź wydanie")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(
                isWorking
                || selectedClient.isEmpty
                || selectedRecords.isEmpty
                || (selectedTemplate != nil && selectedTargetThreadId == nil)
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Lifecycle & Data Loading

    private func initializeWindow() async {
        templates = (try? await env.assetRepository.fetchAllCannedResponses()) ?? []
        if env.settingsStore.data.rmaBridgeEnabled {
            await env.excelRMAController.reloadData(env: env, fresh: false)
        }

        if let preferredClient = context.clientName, !preferredClient.isEmpty {
            selectedClient = preferredClient
        } else if let first = readyClients.first {
            selectedClient = first.client
        }

        hasInitialized = true
        if !selectedClient.isEmpty {
            await handleClientChanged(to: selectedClient, preselectRMAs: context.preselectedRmaNumbers)
        }
    }

    private func handleClientChanged(to client: String, preselectRMAs: [String]) async {
        errorMessage = nil
        activeCRS = nil
        applyProfile(for: client)

        let available = readyRecordsForClient.map(\.rmaNumber)
        let preSet = Set(preselectRMAs)
        let overlap = Set(available).intersection(preSet)
        selectedRmaNumbers = overlap.isEmpty ? Set(available) : overlap

        await reloadCRSList()
        await refreshMatchedThreads()
    }

    private func applyProfile(for client: String) {
        if let profile = env.settingsStore.data.dispatchProfile(forClient: client) {
            crsMode = profile.crsMode
            printCopies = max(1, profile.printCopies)
            syncSerials = profile.syncSerialsOnClose
            closeMailZTickets = profile.closeMailZTickets
            if !profile.emailTemplateShortcut.isEmpty,
               templates.contains(where: { $0.shortcut == profile.emailTemplateShortcut }) {
                selectedTemplateShortcut = profile.emailTemplateShortcut
            } else {
                selectedTemplateShortcut = ""
            }
            attachCRSForEmail = (profile.crsMode != .none)
        } else {
            crsMode = .pl
            printCopies = 1
            syncSerials = true
            closeMailZTickets = true
            selectedTemplateShortcut = ""
            attachCRSForEmail = true
        }
    }

    private func reloadCRSList() async {
        guard !selectedClient.isEmpty, env.settingsStore.data.rmaBridgeEnabled else {
            existingCRSList = []
            return
        }
        isLoadingCRS = true
        defer { isLoadingCRS = false }
        if let res = try? await env.rmaBridge.listCRS(
            baseURL: env.settingsStore.data.rmaBridgeBaseURL,
            client: selectedClient,
            limit: 15
        ) {
            existingCRSList = res.items
            if let exact = res.items.first(where: { !$0.includedRmas.isEmpty && Set($0.includedRmas) == selectedRmaNumbers }) {
                activeCRS = exact
            } else if activeCRS == nil, let latestToday = res.items.first {
                if !latestToday.includedRmas.isEmpty && !Set(latestToday.includedRmas).isDisjoint(with: selectedRmaNumbers) {
                    activeCRS = latestToday
                }
            }
        }
    }

    private func refreshMatchedThreads() async {
        isLoadingThreads = true
        defer { isLoadingThreads = false }

        var byThreadId: [UUID: (ticket: Ticket?, thread: EmailThread, rmas: Set<String>)] = [:]

        // Include preferred thread/ticket from context if present.
        if let prefThreadId = context.preferredThreadId,
           let prefThread = try? await env.mailRepository.fetchThread(id: prefThreadId) {
            let prefTicket: Ticket?
            if let tid = context.preferredTicketId {
                prefTicket = try? await env.ticketRepository.fetchTicket(id: tid)
            } else {
                prefTicket = try? await env.ticketRepository.fetchTicket(threadId: prefThreadId)
            }
            byThreadId[prefThread.id] = (prefTicket, prefThread, [])
        }

        var cachedThreads: [UUID: EmailThread] = [:]
        for rec in selectedRecords {
            let queries = Array(Set([rec.rmaBase, rec.rmaNumber, rec.serialIn].filter { !$0.isEmpty }))
            for q in queries {
                if let items = try? await env.ticketRepository.fetchTicketListItems(searchQuery: q, limit: 3) {
                    for item in items {
                        let tId = item.ticket.threadId
                        let thread: EmailThread?
                        if let cached = cachedThreads[tId] {
                            thread = cached
                        } else if let fetched = try? await env.mailRepository.fetchThread(id: tId) {
                            cachedThreads[tId] = fetched
                            thread = fetched
                        } else {
                            thread = nil
                        }
                        guard let thread else { continue }
                        var entry = byThreadId[tId] ?? (item.ticket, thread, [])
                        entry.rmas.insert(rec.rmaNumber)
                        byThreadId[tId] = entry
                    }
                }
            }
        }

        let sorted = byThreadId.values.map { entry in
            DispatchMatchedThread(
                ticket: entry.ticket,
                thread: entry.thread,
                matchedRMAs: entry.rmas.sorted()
            )
        }.sorted { lhs, rhs in
            if lhs.matchedRMAs.count != rhs.matchedRMAs.count {
                return lhs.matchedRMAs.count > rhs.matchedRMAs.count
            }
            return lhs.thread.lastMessageAt > rhs.thread.lastMessageAt
        }

        matchedThreads = sorted
        if let currentId = selectedTargetThreadId, sorted.contains(where: { $0.thread.id == currentId }) {
            return
        }
        selectedTargetThreadId = context.preferredThreadId ?? sorted.first?.thread.id
    }

    // MARK: - Phase A Actions

    private func generateCRS(andPrint: Bool) async {
        guard !selectedClient.isEmpty, !selectedRecords.isEmpty, crsMode != .none else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        let lang = (crsMode == .ang) ? "ANG" : "PL"
        do {
            let created = try await env.rmaBridge.generateCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                payload: RMABridgeGenerateCrsRequest(
                    client: selectedClient,
                    language: lang,
                    rmaNumbers: selectedRecords.map(\.rmaNumber)
                )
            )
            activeCRS = created
            await reloadCRSList()
            if andPrint {
                let printRes = try await env.rmaBridge.printCRS(
                    baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                    filename: created.filename,
                    printerName: activePrinterName,
                    copies: printCopies
                )
                env.statusBannerMessage = "Wygenerowano \(created.preferredAttachmentFilename) i wydrukowano na \(printRes.printerName) (\(printRes.copies)x)."
            } else {
                env.statusBannerMessage = "Wygenerowano \(created.preferredAttachmentFilename) (DOCX + PDF)."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func printCRS(_ crs: RMABridgeCrsInfo) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let printRes = try await env.rmaBridge.printCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                filename: crs.filename,
                printerName: activePrinterName,
                copies: printCopies
            )
            env.statusBannerMessage = "Wysłano \(crs.filename) na drukarkę \(printRes.printerName) (\(printRes.copies)x)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func previewCRS(_ crs: RMABridgeCrsInfo) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let localURL = try await env.rmaBridge.downloadCRS(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                filename: crs.preferredAttachmentFilename
            )
            quickLookURL = localURL
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Phase B Primary Action (Variant A)

    private func handlePrimaryAction() async {
        guard let template = selectedTemplate else {
            await commitDispatch(preparedEmail: nil)
            return
        }

        guard let targetMatch = matchedThreads.first(where: { $0.thread.id == selectedTargetThreadId }) else {
            errorMessage = "Wybierz docelowy wątek odpowiedzi dla wiadomości."
            return
        }

        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        do {
            let prepared = try await buildPreparedEmail(template: template, target: targetMatch)
            preparedEmailPreview = prepared
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func buildPreparedEmail(template: CannedResponse, target: DispatchMatchedThread) async throws -> PreparedDispatchEmail {
        let thread = target.thread
        let ticket = target.ticket
        let settings = env.settingsStore.data

        guard let account = try await env.accountRepository.fetchAccount(id: thread.accountId) else {
            throw NSError(domain: "DispatchRMA", code: 1, userInfo: [NSLocalizedDescriptionKey: "Nie znaleziono konta pocztowego dla wątku."])
        }

        let threadMessages = try await env.mailRepository.fetchMessages(threadId: thread.id)
        guard let latestMessage = threadMessages.max(by: { $0.date < $1.date }) else {
            throw NSError(domain: "DispatchRMA", code: 2, userInfo: [NSLocalizedDescriptionKey: "Wybrany wątek nie zawiera wiadomości."])
        }
        let attMap = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: threadMessages.map(\.id))) ?? [:]

        // Compute Reply / Reply All recipients matching QuickReplyBarView.
        let ownEmail = account.emailAddress.lowercased()
        let isTicket = ticket != nil
        let useReplyAll = isTicket ? settings.ticketDefaultReplyAll : true
        let recipients: (to: [EmailAddress], cc: [EmailAddress]) = {
            if !useReplyAll {
                let targetAddr = latestMessage.replyToAddresses.first ?? latestMessage.fromAddress
                var cc: [EmailAddress] = []
                if isTicket && settings.autoCCEnabled, let autoAddr = EmailAddress.parseSingle(settings.autoCCAddress) {
                    cc.append(autoAddr)
                }
                if settings.autoCCSelfForMail {
                    let selfAddr = account.senderAddress
                    if !cc.contains(where: { $0.normalizedEmail == selfAddr.normalizedEmail }) {
                        cc.append(selfAddr)
                    }
                }
                return ([targetAddr], EmailAddress.deduplicated(cc))
            }

            let primary: [EmailAddress]
            if latestMessage.isOutgoing {
                primary = latestMessage.toAddresses
            } else {
                let replyTarget = latestMessage.replyToAddresses.first ?? latestMessage.fromAddress
                let otherTo = latestMessage.toAddresses.filter {
                    $0.normalizedEmail != ownEmail && $0.normalizedEmail != replyTarget.normalizedEmail
                }
                primary = [replyTarget] + otherTo
            }
            var ccList = latestMessage.ccAddresses.filter { $0.normalizedEmail != ownEmail }
            if isTicket && settings.autoCCEnabled, let autoAddr = EmailAddress.parseSingle(settings.autoCCAddress) {
                if !ccList.contains(where: { $0.normalizedEmail == autoAddr.normalizedEmail }) {
                    ccList.append(autoAddr)
                }
            }
            if settings.autoCCSelfForMail {
                let selfAddr = account.senderAddress
                if !ccList.contains(where: { $0.normalizedEmail == selfAddr.normalizedEmail }) {
                    ccList.append(selfAddr)
                }
            }
            return (EmailAddress.deduplicated(primary), EmailAddress.deduplicated(ccList))
        }()

        let trimmedTracking = trackingNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let tplCtx = TemplateContext(
            senderName: account.displayName,
            senderEmail: account.emailAddress,
            recipientName: recipients.to.first?.displayNameOrEmail ?? ticket?.requesterName ?? "",
            recipientEmail: recipients.to.first?.email ?? ticket?.requesterEmail ?? "",
            to: recipients.to.map(\.formatted).joined(separator: ", "),
            cc: recipients.cc.map(\.formatted).joined(separator: ", "),
            date: Date(),
            subject: latestMessage.subject,
            ticketId: ticket?.displayCode ?? "",
            agentName: settings.agentDisplayName,
            serialNumber: selectedRecords.map(\.serialIn).filter { !$0.isEmpty }.joined(separator: ", "),
            partNumber: selectedRecords.map(\.deviceName).filter { !$0.isEmpty }.joined(separator: ", "),
            customerName: selectedClient,
            rmaNumber: selectedRecords.map(\.rmaNumber).joined(separator: ", "),
            trackingNumber: trimmedTracking
        )

        let renderedBody = TemplateRenderer.renderHTML(template.htmlContent, context: tplCtx)
        let bodyHTML = "<div id=\"mailz-body\" style=\"\(settings.editorBodyInlineStyle)\">\(renderedBody)</div>"
        let plainBody = MIMEParser.stripHTMLTags(renderedBody)

        var htmlParts = [bodyHTML]
        var plainParts = [plainBody]

        if let sig = try? await env.assetRepository.resolveDefaultSignature(for: account, isTicket: isTicket) {
            let sigHTML = TemplateRenderer.renderHTML(sig.htmlContent, context: tplCtx)
            htmlParts.append("<div id=\"mailz-signature\" data-mailz-signature=\"true\">\(sigHTML)</div>")
            plainParts.append(MIMEParser.stripHTMLTags(sigHTML))
        }

        let attribution = AttributionBuilder.build(
            style: settings.attributionStyle,
            customTemplate: settings.customAttributionTemplate,
            context: AttributionContext(from: latestMessage, ticketCode: ticket?.displayCode)
        )
        let rawRefHTML = latestMessage.bodyHTML ?? "<pre style=\"white-space:pre-wrap;\">\(AttributionBuilder.escapeHTML(latestMessage.bodyPlain))</pre>"
        let latestAtts = attMap[latestMessage.id] ?? []
        let otherAtts = attMap.filter { $0.key != latestMessage.id }.values.joined()
        let refHTML = MIMEBuilder.inlineCIDImagesAsDataURLs(
            in: rawRefHTML,
            attachments: latestAtts + otherAtts,
            attachmentStorage: env.attachmentStorage
        )
        htmlParts.append("<div id=\"mailz-quote\" data-mailz-quote=\"true\"><br/>\(attribution.html)\(refHTML)</div>")
        plainParts.append("\n\(attribution.plain)\n\(latestMessage.bodyPlain)")

        var outgoingAttachments: [OutgoingAttachmentPayload] = []
        var localURLs: [URL] = []
        if attachCRSForEmail, let crs = activeCRS {
            let pdfURL = try await env.rmaBridge.downloadCRS(
                baseURL: settings.rmaBridgeBaseURL,
                filename: crs.preferredAttachmentFilename
            )
            let data = try Data(contentsOf: pdfURL)
            let utType = UTType(filenameExtension: pdfURL.pathExtension)
            outgoingAttachments.append(OutgoingAttachmentPayload(
                filename: pdfURL.lastPathComponent,
                mimeType: utType?.preferredMIMEType ?? "application/pdf",
                data: data
            ))
            localURLs.append(pdfURL)
        }

        var refs = latestMessage.references
        if !refs.contains(latestMessage.rfcMessageId) {
            refs.append(latestMessage.rfcMessageId)
        }
        let subj = latestMessage.subject.lowercased().hasPrefix("re:")
            ? latestMessage.subject
            : "Re: \(latestMessage.subject)"

        let request = OutgoingComposeRequest(
            account: account,
            to: recipients.to,
            cc: recipients.cc,
            bcc: [],
            subject: subj,
            bodyHTML: htmlParts.joined(separator: "\n"),
            bodyPlain: plainParts.joined(separator: "\n"),
            inReplyTo: latestMessage.rfcMessageId,
            references: refs,
            existingThreadId: thread.id,
            ticket: ticket,
            targetTicketStatus: (closeMailZTickets && ticket != nil) ? .closed : nil,
            attachments: outgoingAttachments
        )

        let reopenCtx = ComposerDraftContext(
            mode: ticket != nil ? .ticketReply : .replyAll,
            accountId: account.id,
            threadId: thread.id,
            referenceMessageId: latestMessage.id,
            ticketId: ticket?.id,
            initialBodyText: plainBody,
            initialBodyHTML: renderedBody,
            initialAttachmentFilePaths: localURLs.map(\.path)
        )

        var excelLines: [String] = []
        if closeExcelRows {
            let trackDisplay = trimmedTracking.isEmpty ? "(brak)" : trimmedTracking
            excelLines.append("Excel SERWISOWY2026: zamknięcie \(selectedRecords.count) poz. -> Zakończone, list: \(trackDisplay)")
            if syncSerials {
                excelLines.append("Numery_seryjne.xlsm: aktualizacja SN dla zamkniętych pozycji")
            }
        } else {
            excelLines.append("Excel: bez zmian (wyłączono zamykanie wierszy)")
        }
        let allMatchedTicketIds = Set(matchedThreads.compactMap { $0.ticket?.id })
        if closeMailZTickets && !allMatchedTicketIds.isEmpty {
            excelLines.append("MailZ: ustawienie statusu Closed dla \(allMatchedTicketIds.count) powiązanych ticketów")
        }

        return PreparedDispatchEmail(
            targetTicket: ticket,
            targetThread: thread,
            request: request,
            renderedHTMLBody: renderedBody,
            renderedPlainBody: plainBody,
            localAttachmentURLs: localURLs,
            reopenContext: reopenCtx,
            excelSummaryLines: excelLines
        )
    }

    private func commitDispatch(preparedEmail: PreparedDispatchEmail?) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        let settings = env.settingsStore.data
        let trimmedTracking = trackingNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let rmasToClose = selectedRecords.map(\.rmaNumber)

        do {
            var closedCount = 0
            var syncedSerialCount: Int?

            if closeExcelRows && !rmasToClose.isEmpty {
                let beforeRows = env.excelRMAController.allRecords.filter { rmasToClose.contains($0.rmaNumber) }
                let closeRes = try await env.rmaBridge.closeClient(
                    baseURL: settings.rmaBridgeBaseURL,
                    payload: RMABridgeCloseClientRequest(
                        client: selectedClient,
                        trackingNumber: trimmedTracking,
                        rmaNumbers: rmasToClose
                    )
                )
                closedCount = closeRes.updatedCount
                env.excelRMAController.replaceRecordsInMemory(closeRes.updated)
                env.excelRMAController.recordUndo(
                    title: "Wydanie \(selectedClient) (\(closeRes.updatedCount))",
                    before: beforeRows,
                    after: closeRes.updated
                )

                if syncSerials && closeRes.updatedCount > 0 {
                    let syncRes = try? await env.rmaBridge.syncExchanges(
                        baseURL: settings.rmaBridgeBaseURL,
                        payload: RMABridgeSyncExchangesRequest(
                            client: selectedClient,
                            rmaNumbers: closeRes.updated.map(\.rmaNumber),
                            todayOnly: false
                        )
                    )
                    syncedSerialCount = syncRes?.updatedCount
                }
            }

            if let preparedEmail {
                try await env.queueOutgoingMessage(
                    request: preparedEmail.request,
                    draftIdToDelete: nil,
                    reopenContext: preparedEmail.reopenContext
                )
                env.activeExcelTrackingNumber = trimmedTracking
            }

            if closeMailZTickets {
                let uniqueTicketIds = Set(matchedThreads.compactMap { $0.ticket?.id })
                for ticketId in uniqueTicketIds {
                    _ = try? await env.ticketWorkflow.updateStatus(ticketId: ticketId, to: .closed)
                }
            }

            var statusParts: [String] = []
            if closedCount > 0 {
                statusParts.append("Zamknięto \(closedCount) poz. w Excelu")
            }
            if let syncedSerialCount {
                statusParts.append("SN: \(syncedSerialCount)")
            }
            if preparedEmail != nil {
                statusParts.append("Wysłano wiadomość")
            }
            env.statusBannerMessage = statusParts.isEmpty
                ? "Zakończono obsługę wydania."
                : statusParts.joined(separator: " · ")

            preparedEmailPreview = nil
            env.triggerRefresh([.sidebar, .list, .thread, .inspector])
            await env.excelRMAController.reloadData(env: env, fresh: true)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct DispatchEmailConfirmationSheet: View {
    @Environment(\.dismiss) private var dismiss

    let prepared: PreparedDispatchEmail
    let isWorking: Bool
    let onCancel: () -> Void
    let onOpenComposer: () -> Void
    let onConfirmAndSend: () -> Void

    @State private var quickLookURL: URL?
    @State private var showOriginalColors: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "paperplane.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Podgląd i potwierdzenie wysyłki")
                        .font(.headline)
                    Text("Sprawdź ostateczny wygląd wiadomości oraz zmiany przed wysłaniem do klienta.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(prepared.excelSummaryLines, id: \.self) { line in
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                        Text(line)
                            .font(.caption)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 5) {
                metadataRow("From", prepared.request.account.senderAddress.formatted)
                metadataRow("To", prepared.request.to.map(\.formatted).joined(separator: ", "))
                if !prepared.request.cc.isEmpty {
                    metadataRow("CC", prepared.request.cc.map(\.formatted).joined(separator: ", "))
                }
                metadataRow("Subject", prepared.request.subject)
                if !prepared.request.attachments.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Text("Attachments:")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 82, alignment: .leading)
                        HStack(spacing: 6) {
                            ForEach(Array(prepared.localAttachmentURLs.enumerated()), id: \.offset) { _, url in
                                Button {
                                    quickLookURL = url
                                } label: {
                                    Label(url.lastPathComponent, systemImage: "doc.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Podgląd wiadomości")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Oryginalne kolory", isOn: $showOriginalColors)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption)
                }

                HTMLPreviewWebView(htmlBody: prepared.request.bodyHTML, forceOriginalColors: showOriginalColors)
                    .frame(minHeight: 320, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            HStack {
                Button("Anuluj") {
                    onCancel()
                    dismiss()
                }
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)

                Spacer()

                Button("Otwórz w Composerze") {
                    onOpenComposer()
                }
                .controlSize(.regular)
                .disabled(isWorking)

                Button {
                    onConfirmAndSend()
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Potwierdź i wyślij", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isWorking)
            }
        }
        .padding(16)
        .frame(width: 760)
        .quickLookPreview($quickLookURL)
    }

    @ViewBuilder
    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(label):")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
