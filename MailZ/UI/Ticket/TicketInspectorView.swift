import AppKit
import QuickLook
import SwiftUI

struct TicketInspectorView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    let ticket: Ticket?
    let threadId: UUID?
    let account: Account?
    var onTicketUpdated: ((Ticket) -> Void)? = nil

    @State private var notes: [TicketNote] = []
    @State private var links: [TicketMessageLink] = []
    @State private var linkedThreads: [TicketLinkedThreadSummary] = []
    @State private var allAttachments: [ThreadAttachmentEntry] = []
    @State private var showInlineAttachments: Bool = false
    @State private var assignedLabels: [MailLabel] = []
    @State private var allLabels: [MailLabel] = []
    @State private var lastMessageDate: Date = Date()
    @State private var lastMessageIsOutgoing: Bool = true
    @State private var foldersById: [UUID: Folder] = [:]

    @State private var newNoteBody: String = ""
    @State private var editingNoteId: UUID?
    @State private var editingNoteBody: String = ""
    @State private var isSaving: Bool = false
    @State private var showRemoveTicketConfirmation: Bool = false
    @State private var showMergeSheet: Bool = false
    @State private var showLinkThreadSheet: Bool = false
    @State private var renamingLinkId: UUID?
    @State private var renamingLinkLabel: String = ""
    @State private var suggestedLinkThreads: [EmailThread] = []
    @State private var customSerialNumber: String = ""
    @State private var customPartNumber: String = ""
    @State private var customCustomerName: String = ""
    @State private var customRMANumber: String = ""
    @State private var isSavingCustomFields: Bool = false
    @State private var previewSuggestedThread: EmailThread?
    @State private var showExportSheet: Bool = false
    @State private var isPreparingExport: Bool = false
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var isBulkAttachmentWorking: Bool = false

    @State private var threadForExport: EmailThread?
    @State private var messagesForExport: [EmailMessage] = []
    @State private var attachmentsMapForExport: [UUID: [Attachment]] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let ticket {
                    headerSection(ticket)
                    Divider()
                    controlsSection(ticket)
                    Divider()
                    customFieldsSection(ticket)
                    if env.settingsStore.data.rmaBridgeEnabled {
                        Divider()
                        RMABridgeInspectorSection(
                            ticket: ticket,
                            notes: notes.filter { $0.ticketId == ticket.id }
                        )
                    }
                    Divider()
                    slaSection(ticket)
                    Divider()
                    labelsSection
                    Divider()
                    internalNotesSection(ticket)
                    Divider()
                    attachmentsSection
                    Divider()
                    linkedThreadsSection(ticket)
                    Divider()
                    rulesSummarySection(ticket)
                    if !links.isEmpty {
                        Divider()
                        matchingAuditSection
                    }
                    Divider()
                    ticketActionsSection(ticket)
                } else {
                    nonTicketState
                    if let threadId {
                        Divider()
                        labelsSection
                        if !allAttachments.isEmpty {
                            Divider()
                            attachmentsSection
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(minWidth: 270)
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .sheet(isPresented: $showMergeSheet) {
            if let threadId {
                MergeThreadSheet(
                    sourceThreadId: threadId,
                    sourceTitle: ticket?.subject ?? threadForExport?.displaySubject ?? "Thread"
                ) { targetThreadId in
                    env.selectedThreadId = targetThreadId
                }
                .environment(env)
            }
        }
        .sheet(isPresented: $showLinkThreadSheet) {
            if let ticket {
                LinkThreadToTicketSheet(
                    ticket: ticket,
                    existingLinkedThreadIds: Set(linkedThreads.map(\.link.threadId))
                ) { _ in
                    Task {
                        await loadTicketDetails()
                        env.triggerRefresh([.list, .thread, .inspector])
                    }
                }
                .environment(env)
            }
        }
        .sheet(isPresented: $showExportSheet) {
            if let threadForExport {
                ExportThreadSheet(
                    thread: threadForExport,
                    ticket: ticket,
                    messages: messagesForExport,
                    attachmentsByMessage: attachmentsMapForExport
                )
                .environment(env)
            }
        }
        .sheet(item: $previewSuggestedThread) { candidate in
            if let ticket {
                let defaultLabel = env.settingsStore.data.linkedThreadLabelPresets.first(where: {
                    $0.caseInsensitiveCompare("RMA") == .orderedSame
                }) ?? env.settingsStore.data.linkedThreadLabelPresets.first ?? "RMA"
                SuggestedLinkPreviewSheet(
                    candidate: candidate,
                    linkLabel: defaultLabel,
                    onLink: {
                        Task {
                            _ = try? await env.ticketWorkflow.linkThreadToTicket(
                                ticketId: ticket.id,
                                threadId: candidate.id,
                                label: defaultLabel
                            )
                            await loadTicketDetails()
                            env.triggerRefresh([.list, .thread, .inspector])
                        }
                    },
                    onDismissSuggestion: {
                        Task {
                            try? await env.ticketRepository.dismissLinkSuggestion(
                                ticketId: ticket.id,
                                threadId: candidate.id
                            )
                            await loadTicketDetails()
                        }
                    },
                    onOpenWindow: {
                        openWindow(id: "thread-window", value: ThreadWindowContext(
                            threadId: candidate.id,
                            ticketId: nil
                        ))
                    }
                )
                .environment(env)
            }
        }
        .confirmationDialog(
            "Remove Ticket Designation?",
            isPresented: $showRemoveTicketConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove Ticket Designation", role: .destructive) {
                if let ticket {
                    Task {
                        try? await env.ticketWorkflow.removeTicketDesignation(ticketId: ticket.id)
                        env.selectedTicketId = nil
                        env.statusBannerMessage = "Usunięto oznaczenie ticketu. Wątek pozostał w poczcie."
                        env.triggerRefresh()
                    }
                }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("The ticket record and its internal notes will be removed. The email thread stays in Mail and will not be auto-converted again.")
        }
        .task(id: "\(ticket?.id.uuidString ?? "none")-\(threadId?.uuidString ?? "none")-\(env.inspectorRefreshToken.uuidString)") {
            await loadTicketDetails()
        }
        .onChange(of: ticket?.id) { _, _ in
            editingNoteId = nil
            editingNoteBody = ""
            renamingLinkId = nil
            renamingLinkLabel = ""
            notes = []
        }
        .onChange(of: ticket) { _, updatedTicket in
            guard !isSavingCustomFields else { return }
            customSerialNumber = updatedTicket?.serialNumber ?? ""
            customPartNumber = updatedTicket?.partNumber ?? ""
            customCustomerName = updatedTicket?.customerName ?? ""
            customRMANumber = updatedTicket?.rmaNumber ?? ""
        }
    }

    @ViewBuilder
    private func headerSection(_ ticket: Ticket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(ticket.displayCode, systemImage: "ticket")
                    .font(.headline.monospacedDigit())
                    .symbolRenderingMode(.hierarchical)
                Spacer()
                TicketStatusBadge(status: ticket.status, compact: true)
            }
            Text(ticket.subject)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    if let name = ticket.requesterName, !name.isEmpty {
                        Text(name)
                            .font(.caption.weight(.medium))
                    }
                    Text(ticket.requesterEmail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func controlsSection(_ ticket: Ticket) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Status")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { ticket.status },
                    set: { newStatus in
                        Task {
                            _ = try? await env.ticketWorkflow.updateStatus(ticketId: ticket.id, to: newStatus)
                            env.triggerRefresh([.sidebar, .list, .inspector])
                        }
                    }
                )) {
                    ForEach(TicketStatus.allCases, id: \.self) { status in
                        Label(status.localizedTitle, systemImage: status.systemImage).tag(status)
                    }
                }
                .labelsHidden()
                .frame(width: 145)
            }

            HStack {
                Text("Priority")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { ticket.priority },
                    set: { newPriority in
                        Task {
                            _ = try? await env.ticketWorkflow.updatePriority(ticketId: ticket.id, to: newPriority)
                            env.triggerRefresh([.sidebar, .list, .inspector])
                        }
                    }
                )) {
                    ForEach(TicketPriority.allCases, id: \.self) { priority in
                        Label(priority.localizedTitle, systemImage: priority.systemImage).tag(priority)
                    }
                }
                .labelsHidden()
                .frame(width: 145)
            }

            HStack {
                Text("Updated")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ticket.updatedAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func slaSection(_ ticket: Ticket) -> some View {
        let defaultMinutes = env.settingsStore.data.defaultSLAMinutes
        let evaluation = TicketSLAEvaluator.evaluate(
            ticket: ticket,
            lastMessageDate: lastMessageDate,
            lastMessageIsOutgoing: lastMessageIsOutgoing,
            defaultSLAMinutes: defaultMinutes,
            businessHours: env.settingsStore.data.slaBusinessHoursConfig
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SLA Response Target")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                SLABadge(evaluation: evaluation)
            }

            Picker("", selection: Binding(
                get: { ticket.slaThresholdMinutes ?? -1 },
                set: { newVal in
                    let threshold: Int? = newVal < 0 ? nil : newVal
                    Task {
                        _ = try? await env.ticketWorkflow.updateSLAThreshold(ticketId: ticket.id, minutes: threshold)
                        env.triggerRefresh([.sidebar, .list, .inspector])
                    }
                }
            )) {
                Text("Global Default (\(SLAEvaluation.formatDuration(minutes: defaultMinutes)))").tag(-1)
                Text("1 hour").tag(60)
                Text("2 hours").tag(120)
                Text("3 hours").tag(180)
                Text("4 hours").tag(240)
                Text("8 hours").tag(480)
                Text("24 hours").tag(1440)
            }
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var labelsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Labels", systemImage: "tag")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let threadId {
                    Menu {
                        ForEach(allLabels) { lbl in
                            let isAssigned = assignedLabels.contains(where: { $0.id == lbl.id })
                            Button {
                                Task {
                                    if isAssigned {
                                        try? await env.labelRepository.removeLabel(threadId: threadId, labelId: lbl.id)
                                    } else {
                                        try? await env.labelRepository.assignLabel(threadId: threadId, labelId: lbl.id)
                                    }
                                    await loadTicketDetails()
                                    env.triggerRefresh()
                                }
                            } label: {
                                Label(lbl.name, systemImage: isAssigned ? "checkmark.circle.fill" : lbl.symbolName)
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            if assignedLabels.isEmpty {
                Text("No labels assigned.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(assignedLabels) { lbl in
                        MailLabelPill(label: lbl) {
                            if let threadId {
                                Task {
                                    try? await env.labelRepository.removeLabel(threadId: threadId, labelId: lbl.id)
                                    await loadTicketDetails()
                                    env.triggerRefresh()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var attachmentsSection: some View {
        let hasInline = allAttachments.contains(where: {
            Attachment.isEffectivelyInline($0.attachment, inHTML: $0.message.bodyHTML)
        })
        let displayed = showInlineAttachments
            ? allAttachments
            : allAttachments.filter { !Attachment.isEffectivelyInline($0.attachment, inHTML: $0.message.bodyHTML) }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Attachments (\(displayed.count))", systemImage: "paperclip")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasInline {
                    Button(showInlineAttachments ? "Hide inline" : "Show inline") {
                        showInlineAttachments.toggle()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                }
            }

            if displayed.isEmpty {
                Text("No file attachments in this conversation.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    Button {
                        Task { await previewAllEntries(displayed) }
                    } label: {
                        Label("Preview All", systemImage: "eye")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBulkAttachmentWorking)

                    Button {
                        Task { await downloadAllEntries(displayed) }
                    } label: {
                        Label("Download All", systemImage: "arrow.down.to.line")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBulkAttachmentWorking)

                    if isBulkAttachmentWorking {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                }

                ForEach(displayed) { entry in
                    HStack(spacing: 6) {
                        Image(systemName: entry.attachment.isInline ? "photo" : "doc.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.attachment.filename)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Text(ByteCountFormatter.string(fromByteCount: entry.attachment.sizeBytes, countStyle: .file))
                                Text("·")
                                Text(entry.message.date, format: .dateTime.day().month().hour().minute())
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if entry.attachment.downloadState == .downloaded, let rel = entry.attachment.localRelativePath {
                            Button {
                                let urls = displayed.compactMap { item -> URL? in
                                    guard item.attachment.downloadState == .downloaded,
                                          let path = item.attachment.localRelativePath else { return nil }
                                    return env.attachmentStorage.fileURL(forRelativePath: path)
                                }
                                let clickedURL = env.attachmentStorage.fileURL(forRelativePath: rel)
                                quickLookURLs = urls.isEmpty ? [clickedURL] : urls
                                quickLookURL = clickedURL
                            } label: {
                                Image(systemName: "eye")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help("action.quick_look")

                            Button {
                                let panel = NSSavePanel()
                                panel.nameFieldStringValue = entry.attachment.filename
                                panel.canCreateDirectories = true
                                if panel.runModal() == .OK, let url = panel.url {
                                    try? env.attachmentStorage.exportAttachment(relativePath: rel, to: url)
                                }
                            } label: {
                                Image(systemName: "arrow.down.to.line")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help("action.save_as")
                        } else if let account, let folder = foldersById[entry.message.folderId] {
                            Button {
                                Task {
                                    _ = try? await env.syncCoordinator.downloadAttachment(
                                        entry.attachment,
                                        account: account,
                                        folder: folder,
                                        message: entry.message
                                    )
                                    await loadTicketDetails()
                                }
                            } label: {
                                Image(systemName: "icloud.and.arrow.down")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help("action.download")
                        }
                    }
                    .padding(6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .onDrag {
                        if let dragURL = env.attachmentStorage.dragFileURL(for: entry.attachment) {
                            return NSItemProvider(contentsOf: dragURL) ?? NSItemProvider()
                        }
                        return NSItemProvider()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rulesSummarySection(_ ticket: Ticket) -> some View {
        let settings = env.settingsStore.data
        VStack(alignment: .leading, spacing: 6) {
            Text("Helpdesk Rules")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Image(systemName: settings.ticketDefaultReplyAll ? "arrowshape.turn.up.left.2.fill" : "arrowshape.turn.up.left")
                    .foregroundStyle(.blue)
                Text(settings.ticketDefaultReplyAll ? "Reply All active" : "Single Reply active")
                    .font(.caption)
            }

            HStack(spacing: 6) {
                Image(systemName: settings.autoCCEnabled ? "person.2.badge.plus" : "person.2.slash")
                    .foregroundStyle(settings.autoCCEnabled ? .green : .secondary)
                if settings.autoCCEnabled {
                    Text("Auto-CC: \(settings.autoCCAddress)")
                        .font(.caption)
                        .lineLimit(1)
                } else {
                    Text("Auto-CC disabled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: settings.ticketTaggingEnabled ? "tag.fill" : "tag.slash")
                    .foregroundStyle(settings.ticketTaggingEnabled ? .orange : .secondary)
                Text(settings.ticketTaggingEnabled ? "Subject tag: [\(ticket.displayCode)]" : "Subject tag disabled (RFC headers)")
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func customFieldsSection(_ ticket: Ticket) -> some View {
        let currentSN = ticket.serialNumber ?? ""
        let currentPN = ticket.partNumber ?? ""
        let currentCust = ticket.customerName ?? ""
        let currentRMA = ticket.rmaNumber ?? ""
        let isDirty = customSerialNumber.trimmingCharacters(in: .whitespacesAndNewlines) != currentSN
            || customPartNumber.trimmingCharacters(in: .whitespacesAndNewlines) != currentPN
            || customCustomerName.trimmingCharacters(in: .whitespacesAndNewlines) != currentCust
            || customRMANumber.trimmingCharacters(in: .whitespacesAndNewlines) != currentRMA

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Custom Fields", systemImage: "list.bullet.rectangle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task {
                        let msgs = (try? await env.mailRepository.fetchMessages(threadId: ticket.threadId)) ?? []
                        let notesText = notes.map(\.body).joined(separator: "\n")
                        let extracted = TicketCustomFieldsExtractor.extract(
                            from: msgs,
                            fallbackSubject: "\(ticket.subject)\n\(notesText)"
                        )
                        if let sn = extracted.serialNumber, customSerialNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            customSerialNumber = sn
                        }
                        if let pn = extracted.partNumber, customPartNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            customPartNumber = pn
                        }
                        if let cust = extracted.customerName ?? ticket.requesterName,
                           customCustomerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            customCustomerName = cust
                        }
                        if let rma = extracted.rmaNumber, customRMANumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            customRMANumber = rma
                        }
                    }
                } label: {
                    Label("Auto-detect", systemImage: "wand.and.stars")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Extract Serial Number, Part Number, RMA Number, and Customer from messages")
            }

            VStack(alignment: .leading, spacing: 8) {
                customFieldRow("Serial Number", text: $customSerialNumber)
                customFieldRow("Part Number", text: $customPartNumber)
                customFieldRow("RMA Number", text: $customRMANumber)
                customFieldRow("Customer", text: $customCustomerName)
            }

            if isDirty {
                HStack {
                    Spacer()
                    Button {
                        guard !isSavingCustomFields else { return }
                        isSavingCustomFields = true
                        Task {
                            defer { isSavingCustomFields = false }
                            if let updated = try? await env.ticketWorkflow.updateCustomFields(
                                ticketId: ticket.id,
                                serialNumber: customSerialNumber,
                                partNumber: customPartNumber,
                                customerName: customCustomerName,
                                rmaNumber: customRMANumber
                            ) {
                                customSerialNumber = updated.serialNumber ?? ""
                                customPartNumber = updated.partNumber ?? ""
                                customCustomerName = updated.customerName ?? ""
                                customRMANumber = updated.rmaNumber ?? ""
                                onTicketUpdated?(updated)
                                suggestedLinkThreads = (try? await env.ticketRepository.fetchSerialNumberLinkSuggestions(for: updated)) ?? []
                                env.statusBannerMessage = "Zapisano pola własne."
                                env.triggerRefresh([.list, .thread, .inspector])
                            }
                        }
                    } label: {
                        if isSavingCustomFields {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("Save Fields")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSavingCustomFields)
                }
            }
        }
    }

    @ViewBuilder
    private func customFieldRow(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("", text: text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.caption)
        }
    }

    @ViewBuilder
    private func internalNotesSection(_ ticket: Ticket) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("inspector.internal_notes", systemImage: "note.text")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)

            if notes.isEmpty {
                Text("No internal notes yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(note.authorName)
                                .font(.caption2.weight(.semibold))
                            Spacer()
                            Text(note.createdAt, format: .dateTime.day().month().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if note.updatedAt.timeIntervalSince(note.createdAt) > 2 {
                                Text("(edited)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if editingNoteId != note.id {
                                Button {
                                    editingNoteId = note.id
                                    editingNoteBody = note.body
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .help("Edit Note")
                            }
                            Button(role: .destructive) {
                                if editingNoteId == note.id {
                                    editingNoteId = nil
                                    editingNoteBody = ""
                                }
                                Task {
                                    try? await env.ticketWorkflow.deleteNote(id: note.id)
                                    await loadTicketDetails()
                                    env.triggerRefresh([.sidebar, .list, .inspector])
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        if editingNoteId == note.id {
                            VStack(alignment: .trailing, spacing: 6) {
                                TextEditor(text: $editingNoteBody)
                                    .font(.caption)
                                    .scrollContentBackground(.hidden)
                                    .frame(minHeight: 54, maxHeight: 120)
                                    .padding(6)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                    )

                                HStack(spacing: 6) {
                                    Button("action.cancel") {
                                        editingNoteId = nil
                                        editingNoteBody = ""
                                    }
                                    .controlSize(.small)

                                    Button("Save") {
                                        let trimmed = editingNoteBody.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !trimmed.isEmpty else { return }
                                        isSaving = true
                                        Task {
                                            _ = try? await env.ticketWorkflow.updateNote(note: note, newBody: trimmed)
                                            editingNoteId = nil
                                            editingNoteBody = ""
                                            isSaving = false
                                            await loadTicketDetails()
                                            env.triggerRefresh([.sidebar, .list, .inspector])
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(isSaving || editingNoteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        } else {
                            Text(note.body)
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.orange.opacity(0.22), lineWidth: 1)
                    )
                }
            }

            VStack(alignment: .trailing, spacing: 6) {
                TextEditor(text: $newNoteBody)
                    .font(.caption)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 62, maxHeight: 110)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )

                Button {
                    let trimmed = newNoteBody.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    isSaving = true
                    Task {
                        _ = try? await env.ticketWorkflow.addNote(
                            ticketId: ticket.id,
                            authorName: env.settingsStore.data.agentDisplayName,
                            body: trimmed
                        )
                        newNoteBody = ""
                        isSaving = false
                        await loadTicketDetails()
                        env.triggerRefresh([.sidebar, .list, .inspector])
                    }
                } label: {
                    Label("Add Note", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSaving || newNoteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var matchingAuditSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Thread Matching Audit")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(links) { link in
                HStack {
                    Image(systemName: "link")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(link.matchedBy.rawValue)
                        .font(.caption2.monospaced())
                    Spacer()
                    Text(link.createdAt, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func ticketActionsSection(_ ticket: Ticket) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ticket Actions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    showMergeSheet = true
                } label: {
                    Label("Merge", systemImage: "arrow.triangle.merge")
                }
                .controlSize(.small)

                Button {
                    guard !isPreparingExport else { return }
                    let resolvedThreadId = threadId ?? ticket.threadId
                    isPreparingExport = true
                    Task {
                        let msgs = (try? await env.mailRepository.fetchMessages(threadId: resolvedThreadId)) ?? []
                        let attsMap = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: msgs.map(\.id))) ?? [:]
                        messagesForExport = msgs
                        attachmentsMapForExport = attsMap
                        isPreparingExport = false
                        showExportSheet = true
                    }
                } label: {
                    if isPreparingExport {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                .controlSize(.small)
                .disabled(isPreparingExport)
            }

            Button(role: .destructive) {
                showRemoveTicketConfirmation = true
            } label: {
                Label("Remove Ticket Designation", systemImage: "xmark.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.red)
        }
    }

    private var nonTicketState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Standard Email Thread", systemImage: "envelope")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("This conversation is not linked to a helpdesk ticket yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let threadId, let account {
                Button {
                    Task {
                        let ticket = try? await env.ticketWorkflow.convertThreadToTicketManually(
                            threadId: threadId,
                            account: account,
                            settings: env.settingsStore.data
                        )
                        if let ticket {
                            env.selectedTicketId = ticket.id
                        }
                        env.triggerRefresh()
                    }
                } label: {
                    Label("action.create_ticket", systemImage: "ticket")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func linkedThreadsSection(_ ticket: Ticket) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Linked Threads", systemImage: "link")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if !linkedThreads.isEmpty {
                    Text("\(linkedThreads.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                Button {
                    showLinkThreadSheet = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Link Thread to Ticket")
            }

            if linkedThreads.isEmpty {
                Text("No linked threads (e.g. Vendor, RMA).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(linkedThreads) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(entry.link.label)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.indigo)

                            Spacer()

                            Button {
                                openWindow(id: "thread-window", value: ThreadWindowContext(
                                    threadId: entry.link.threadId,
                                    ticketId: nil
                                ))
                            } label: {
                                Image(systemName: "macwindow.badge.plus")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .help("Open Linked Thread in New Window")

                            Button {
                                renamingLinkId = entry.link.id
                                renamingLinkLabel = entry.link.label
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .help("Rename Link Label")

                            Button(role: .destructive) {
                                Task {
                                    try? await env.ticketWorkflow.unlinkThreadFromTicket(
                                        linkId: entry.link.id,
                                        ticketId: ticket.id
                                    )
                                    await loadTicketDetails()
                                    env.triggerRefresh([.list, .thread, .inspector])
                                }
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .help("Unlink Thread")
                        }

                        if renamingLinkId == entry.link.id {
                            HStack(spacing: 4) {
                                TextField("Link label", text: $renamingLinkLabel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                Button("Save") {
                                    let trimmed = renamingLinkLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty else { return }
                                    Task {
                                        try? await env.ticketWorkflow.updateLinkedThreadLabel(
                                            linkId: entry.link.id,
                                            ticketId: ticket.id,
                                            label: trimmed
                                        )
                                        renamingLinkId = nil
                                        renamingLinkLabel = ""
                                        await loadTicketDetails()
                                        env.triggerRefresh([.list, .thread, .inspector])
                                    }
                                }
                                .controlSize(.small)
                                Button("action.cancel") {
                                    renamingLinkId = nil
                                    renamingLinkLabel = ""
                                }
                                .controlSize(.small)
                            }
                        }

                        Text(entry.thread.displaySubject)
                            .font(.caption.weight(.medium))
                            .lineLimit(2)

                        Text("\(entry.thread.participantSummary) · \(entry.thread.messageCount) msgs")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(8)
                    .background(Color.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.indigo.opacity(0.18), lineWidth: 1)
                    )
                }
            }

            if !suggestedLinkThreads.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Suggested Links (SN match)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(suggestedLinkThreads) { candidate in
                        let defaultLabel = env.settingsStore.data.linkedThreadLabelPresets.first(where: {
                            $0.caseInsensitiveCompare("RMA") == .orderedSame
                        }) ?? env.settingsStore.data.linkedThreadLabelPresets.first ?? "RMA"
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(candidate.displaySubject)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(2)
                                Spacer()
                                Button {
                                    openWindow(id: "thread-window", value: ThreadWindowContext(
                                        threadId: candidate.id,
                                        ticketId: nil
                                    ))
                                } label: {
                                    Image(systemName: "macwindow.badge.plus")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .help("Open Thread in New Window")
                            }
                            Text("\(candidate.participantSummary) · \(candidate.messageCount) msgs")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Button {
                                    previewSuggestedThread = candidate
                                } label: {
                                    Label("Preview", systemImage: "eye")
                                        .font(.caption2)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    Task {
                                        _ = try? await env.ticketWorkflow.linkThreadToTicket(
                                            ticketId: ticket.id,
                                            threadId: candidate.id,
                                            label: defaultLabel
                                        )
                                        await loadTicketDetails()
                                        env.triggerRefresh([.list, .thread, .inspector])
                                    }
                                } label: {
                                    Label("Link (\(defaultLabel))", systemImage: "link.badge.plus")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("Dismiss") {
                                    Task {
                                        try? await env.ticketRepository.dismissLinkSuggestion(
                                            ticketId: ticket.id,
                                            threadId: candidate.id
                                        )
                                        await loadTicketDetails()
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Spacer()
                            }
                        }
                        .padding(8)
                        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.orange.opacity(0.22), lineWidth: 1)
                        )
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func ensureDownloadedEntries(_ entries: [ThreadAttachmentEntry]) async -> [ThreadAttachmentEntry] {
        var resolved: [ThreadAttachmentEntry] = []
        var didDownload = false
        for entry in entries {
            if entry.attachment.downloadState == .downloaded,
               let rel = entry.attachment.localRelativePath,
               env.attachmentStorage.fileExists(forRelativePath: rel) {
                resolved.append(entry)
            } else if let account,
                      let folder = foldersById[entry.message.folderId],
                      let fetched = try? await env.syncCoordinator.downloadAttachment(
                          entry.attachment,
                          account: account,
                          folder: folder,
                          message: entry.message
                      ) {
                resolved.append(ThreadAttachmentEntry(attachment: fetched, message: entry.message))
                didDownload = true
            }
        }
        if didDownload {
            await loadTicketDetails()
        }
        return resolved
    }

    private func previewAllEntries(_ entries: [ThreadAttachmentEntry]) async {
        isBulkAttachmentWorking = true
        defer { isBulkAttachmentWorking = false }

        let downloaded = await ensureDownloadedEntries(entries)
        let urls = downloaded.compactMap { entry -> URL? in
            guard let rel = entry.attachment.localRelativePath else { return nil }
            return env.attachmentStorage.fileURL(forRelativePath: rel)
        }
        guard !urls.isEmpty else {
            env.statusBannerMessage = "Brak pobranych załączników do podglądu."
            return
        }
        quickLookURLs = urls
        quickLookURL = urls.first
    }

    private func downloadAllEntries(_ entries: [ThreadAttachmentEntry]) async {
        isBulkAttachmentWorking = true
        defer { isBulkAttachmentWorking = false }

        let downloaded = await ensureDownloadedEntries(entries)
        let items: [(filename: String, relativePath: String)] = downloaded.compactMap { entry in
            guard let rel = entry.attachment.localRelativePath else { return nil }
            return (entry.attachment.filename, rel)
        }
        guard !items.isEmpty else {
            env.statusBannerMessage = "Brak załączników do zapisania."
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Save All"
        if panel.runModal() == .OK, let dirURL = panel.url {
            if let count = try? env.attachmentStorage.exportAttachments(items, toDirectory: dirURL) {
                env.statusBannerMessage = "Zapisano \(count) załączników do „\(dirURL.lastPathComponent)”."
            }
        }
    }

    private func loadTicketDetails() async {
        allLabels = (try? await env.labelRepository.fetchAll()) ?? []

        let resolvedThreadId = threadId ?? ticket?.threadId
        messagesForExport = []
        attachmentsMapForExport = [:]
        if let resolvedThreadId {
            assignedLabels = (try? await env.labelRepository.fetchLabels(forThreadId: resolvedThreadId)) ?? []
            allAttachments = (try? await env.mailRepository.fetchAllAttachmentsForThread(threadId: resolvedThreadId)) ?? []
            threadForExport = try? await env.mailRepository.fetchThread(id: resolvedThreadId)
            if let meta = try? await env.mailRepository.fetchLatestMessageMeta(threadId: resolvedThreadId) {
                lastMessageDate = meta.date
                lastMessageIsOutgoing = meta.isOutgoing
            }
        } else {
            assignedLabels = []
            allAttachments = []
            threadForExport = nil
        }

        if let account {
            let folders = (try? await env.accountRepository.fetchFolders(accountId: account.id)) ?? []
            foldersById = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        }

        guard let ticket else {
            notes = []
            links = []
            linkedThreads = []
            suggestedLinkThreads = []
            customSerialNumber = ""
            customPartNumber = ""
            customCustomerName = ""
            customRMANumber = ""
            return
        }
        let freshTicket = (try? await env.ticketRepository.fetchTicket(id: ticket.id)) ?? ticket
        if !isSavingCustomFields {
            customSerialNumber = freshTicket.serialNumber ?? ""
            customPartNumber = freshTicket.partNumber ?? ""
            customCustomerName = freshTicket.customerName ?? ""
            customRMANumber = freshTicket.rmaNumber ?? ""
        }
        if freshTicket != ticket {
            onTicketUpdated?(freshTicket)
        }
        notes = (try? await env.ticketRepository.fetchNotes(ticketId: freshTicket.id)) ?? []
        links = (try? await env.ticketRepository.fetchMessageLinks(ticketId: freshTicket.id)) ?? []
        linkedThreads = (try? await env.ticketRepository.fetchLinkedThreads(ticketId: freshTicket.id)) ?? []
        suggestedLinkThreads = (try? await env.ticketRepository.fetchSerialNumberLinkSuggestions(for: freshTicket)) ?? []
    }
}

private struct SuggestedLinkPreviewSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let candidate: EmailThread
    let linkLabel: String
    let onLink: () -> Void
    let onDismissSuggestion: () -> Void
    let onOpenWindow: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "eye")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.displaySubject)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(candidate.participantSummary) · \(candidate.messageCount) msgs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    onOpenWindow()
                } label: {
                    Label("Open in Window", systemImage: "macwindow.badge.plus")
                }
                .buttonStyle(.bordered)
            }
            .padding(14)

            Divider()

            ThreadDetailView(
                threadId: candidate.id,
                ticketId: nil,
                searchQuery: ""
            )
            .environment(env)

            Divider()

            HStack {
                Button("Dismiss Suggestion", role: .destructive) {
                    onDismissSuggestion()
                    dismiss()
                }

                Spacer()

                Button("action.close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    onLink()
                    dismiss()
                } label: {
                    Label("Link (\(linkLabel))", systemImage: "link.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 780, height: 600)
    }
}
