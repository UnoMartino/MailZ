import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct QuickReplyBarView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let account: Account
    let thread: EmailThread
    let latestMessage: EmailMessage
    let ticket: Ticket?

    private struct PendingTemplatePrompt: Identifiable {
        let id = UUID()
        let template: CannedResponse
        let variables: [String]
    }

    @State private var isExpanded: Bool = false
    @State private var editorController = RichHTMLEditorController()
    @State private var replyHTML: String = "<p><br></p>"
    @State private var editorSeedToken: UUID = UUID()
    @State private var signatures: [HTMLSignature] = []
    @State private var selectedSignatureId: UUID?
    @State private var nextTicketStatus: TicketStatus = .open
    @State private var showTemplatePopover: Bool = false
    @State private var templateSearchText: String = ""
    @State private var isSending: Bool = false
    @State private var errorMessage: String?
    @State private var includeFullThreadHistory: Bool = false
    @State private var rebuildHistory: Bool = false

    @State private var attachments: [OutgoingAttachmentPayload] = []
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var previewTempDirectory: URL?
    @State private var activeTicket: Ticket?
    @State private var pendingTemplatePrompt: PendingTemplatePrompt?
    @State private var showMissingAttachmentAlert: Bool = false
    @State private var detectedAttachmentPhrase: String = ""

    private var effectiveTicket: Ticket? {
        activeTicket ?? ticket
    }

    private var hasReplyContent: Bool {
        !MIMEParser.stripHTMLTags(replyHTML).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || replyHTML.localizedCaseInsensitiveContains("<img")
            || !attachments.isEmpty
    }

    private var computedRecipients: (to: [EmailAddress], cc: [EmailAddress]) {
        let settings = env.settingsStore.data
        let ownEmail = account.emailAddress.lowercased()
        let isTicket = effectiveTicket != nil
        let useReplyAll = isTicket ? settings.ticketDefaultReplyAll : true

        if !useReplyAll {
            let target = latestMessage.replyToAddresses.first ?? latestMessage.fromAddress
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
            return ([target], EmailAddress.deduplicated(cc))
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
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Label(
                        effectiveTicket != nil ? "Quick Reply All (Ticket)" : "Quick Reply",
                        systemImage: isExpanded ? "chevron.down.circle.fill" : "arrowshape.turn.up.left.2.circle"
                    )
                    .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)

                if !isExpanded {
                    Text(computedRecipients.to.map(\.displayNameOrEmail).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    openInFullComposer()
                } label: {
                    Label("Open in Window", systemImage: "macwindow.badge.plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("To:")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(computedRecipients.to.map(\.formatted).joined(separator: ", "))
                            .font(.caption)
                            .lineLimit(1)
                        if !computedRecipients.cc.isEmpty {
                            Text("CC:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(computedRecipients.cc.map(\.formatted).joined(separator: ", "))
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }

                    let editorSettings = env.settingsStore.data
                    RichHTMLTextEditor(
                        controller: editorController,
                        initialHTML: "<p><br></p>",
                        seedToken: editorSeedToken,
                        defaultFontFamily: editorSettings.defaultEditorFontFamily,
                        defaultFontSizePt: editorSettings.defaultEditorFontSizePt,
                        defaultLineHeight: editorSettings.defaultEditorLineHeight,
                        spellCheckEnabled: editorSettings.editorSpellCheckEnabled,
                        htmlOutput: $replyHTML
                    )
                    .frame(minHeight: 110, maxHeight: 180)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )

                    if !attachments.isEmpty {
                        attachmentsStrip
                    }

                    HStack(spacing: 8) {
                        Button {
                            templateSearchText = ""
                            showTemplatePopover.toggle()
                        } label: {
                            Label("composer.insert_template", systemImage: "text.badge.plus")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .popover(isPresented: $showTemplatePopover) {
                            TemplatePickerPopover(
                                searchText: $templateSearchText,
                                templateContext: templateContext(),
                                onSelect: { _, renderedHTML in
                                    let replacingSlash = editorController.activeSlashQuery != nil
                                    editorController.insertHTMLAtCursor(renderedHTML, replacingSlashToken: replacingSlash)
                                    showTemplatePopover = false
                                },
                                onSelectWithUnresolved: { template, variables in
                                    showTemplatePopover = false
                                    pendingTemplatePrompt = PendingTemplatePrompt(template: template, variables: variables)
                                }
                            )
                        }

                        Button {
                            attachFilesWithPanel()
                        } label: {
                            Label("composer.attach", systemImage: "paperclip")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Picker("", selection: $selectedSignatureId) {
                            Text("composer.no_signature").tag(Optional<UUID>.none)
                            ForEach(signatures) { sig in
                                Text(sig.name).tag(Optional(sig.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 170)

                        if effectiveTicket != nil {
                            Picker("", selection: $nextTicketStatus) {
                                ForEach(TicketStatus.allCases, id: \.self) { st in
                                    Label(st.localizedTitle, systemImage: st.systemImage).tag(st)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 125)
                        }

                        Toggle("Full history", isOn: $includeFullThreadHistory)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .help("Include full chronological thread history using attribution settings")

                        Toggle("Rebuild history", isOn: $rebuildHistory)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .help("Rebuild the quoted history attached to this reply using attribution settings")

                        Spacer()

                        Button {
                            Task { await attemptSendQuickReply() }
                        } label: {
                            if isSending {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("action.send", systemImage: "paperplane.fill")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSending || !hasReplyContent)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .onDisappear {
            cleanupPreviewTempFiles()
        }
        .sheet(item: $pendingTemplatePrompt) { prompt in
            TemplateVariablesSheet(
                template: prompt.template,
                variables: prompt.variables,
                ticket: effectiveTicket
            ) { renderOverrides, enteredValues, saveToTicket in
                let renderedHTML = TemplateRenderer.renderHTML(
                    prompt.template.htmlContent,
                    context: templateContext(),
                    overrides: renderOverrides
                )
                let replacingSlash = editorController.activeSlashQuery != nil
                editorController.insertHTMLAtCursor(renderedHTML, replacingSlashToken: replacingSlash)
                if saveToTicket, let current = effectiveTicket {
                    Task {
                        await persistCustomFields(overrides: enteredValues, ticket: current)
                    }
                }
            }
        }
        .alert("Missing Attachment?", isPresented: $showMissingAttachmentAlert) {
            Button("Send Anyway") {
                Task { await sendQuickReply() }
            }
            Button("Attach Files...") {
                attachFilesWithPanel()
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("Your message mentions \"\(detectedAttachmentPhrase)\" but no files are attached.")
        }
        .task(id: "\(thread.id.uuidString)-\(ticket?.id.uuidString ?? "none")") {
            activeTicket = ticket
            editorController.onRequestTemplatePicker = {
                templateSearchText = ""
                showTemplatePopover = true
            }
            signatures = (try? await env.assetRepository.fetchAllSignatures()) ?? []
            let resolved = try? await env.assetRepository.resolveDefaultSignature(for: account, isTicket: ticket != nil)
            selectedSignatureId = resolved?.id
            nextTicketStatus = env.settingsStore.data.ticketReplyDefaultNextStatus
        }
        .onChange(of: editorController.activeSlashQuery) { _, newValue in
            if let newValue {
                templateSearchText = newValue
                showTemplatePopover = true
            } else if showTemplatePopover && templateSearchText.hasPrefix("/") {
                showTemplatePopover = false
            }
        }
        .onChange(of: includeFullThreadHistory) { _, newValue in
            if newValue { rebuildHistory = false }
        }
        .onChange(of: rebuildHistory) { _, newValue in
            if newValue { includeFullThreadHistory = false }
        }
        .onAppear {
            drainPendingQuickReplyAttachments()
        }
        .onChange(of: env.pendingQuickReplyAttachmentURLs) { _, _ in
            drainPendingQuickReplyAttachments()
        }
    }

    private func drainPendingQuickReplyAttachments() {
        let urls = env.pendingQuickReplyAttachmentURLs
        guard !urls.isEmpty else { return }
        isExpanded = true
        for url in urls {
            addAttachment(from: url)
        }
        env.pendingQuickReplyAttachmentURLs.removeAll()
    }

    private var attachmentsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.offset) { index, att in
                    HStack(spacing: 6) {
                        Button {
                            previewAttachment(at: index)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(att.filename)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(att.data.count), countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Quick Look (Read-Only)")

                        Button {
                            previewAttachment(at: index)
                        } label: {
                            Image(systemName: "eye")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Quick Look (Read-Only)")

                        Button {
                            openAttachmentReadOnly(at: index)
                        } label: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Open Read-Only")

                        Button {
                            attachments.remove(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove Attachment")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func attachFilesWithPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            for url in panel.urls {
                addAttachment(from: url)
            }
            if !attachments.isEmpty && !isExpanded {
                isExpanded = true
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    addAttachment(from: url)
                    if !isExpanded {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isExpanded = true
                        }
                    }
                }
            }
        }
        return handled
    }

    private func addAttachment(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer {
            if access { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url) else { return }
        let utType = UTType(filenameExtension: url.pathExtension)
        let mime = utType?.preferredMIMEType ?? "application/octet-stream"
        attachments.append(OutgoingAttachmentPayload(
            filename: url.lastPathComponent,
            mimeType: mime,
            data: data
        ))
    }

    private func ensurePreviewTempDirectory() -> URL? {
        if let dir = previewTempDirectory, FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailZQuickReplyPreview-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            previewTempDirectory = dir
            return dir
        } catch {
            return nil
        }
    }

    private func writeReadOnlyPreviewFile(for attachment: OutgoingAttachmentPayload, index: Int) -> URL? {
        guard let rootDir = ensurePreviewTempDirectory() else { return nil }
        let slotDir = rootDir.appendingPathComponent("item-\(index)", isDirectory: true)
        try? FileManager.default.createDirectory(at: slotDir, withIntermediateDirectories: true)
        let cleanName = AttachmentStorage.sanitizeFilename(attachment.filename)
        let fileURL = slotDir.appendingPathComponent(cleanName, isDirectory: false)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
            try? FileManager.default.removeItem(at: fileURL)
        }
        do {
            try attachment.data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fileURL.path)
            return fileURL
        } catch {
            return nil
        }
    }

    private func previewAttachment(at index: Int) {
        guard attachments.indices.contains(index) else { return }
        var urls: [URL] = []
        var targetURL: URL?
        for (idx, item) in attachments.enumerated() {
            if let url = writeReadOnlyPreviewFile(for: item, index: idx) {
                urls.append(url)
                if idx == index {
                    targetURL = url
                }
            }
        }
        guard let targetURL else { return }
        quickLookURLs = urls
        quickLookURL = targetURL
    }

    private func openAttachmentReadOnly(at index: Int) {
        guard attachments.indices.contains(index),
              let url = writeReadOnlyPreviewFile(for: attachments[index], index: index) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func cleanupPreviewTempFiles() {
        quickLookURL = nil
        quickLookURLs = []
        if let dir = previewTempDirectory {
            try? FileManager.default.removeItem(at: dir)
            previewTempDirectory = nil
        }
    }

    private func persistCustomFields(overrides: [String: String], ticket: Ticket) async {
        var nextSN = ticket.serialNumber
        var nextPN = ticket.partNumber
        var nextCustomer = ticket.customerName
        var nextRMA = ticket.rmaNumber
        var changed = false

        for (token, rawValue) in overrides {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let kind = TemplateVariablesSheet.customFieldKind(for: token) else { continue }
            switch kind {
            case .serialNumber:
                nextSN = trimmed
                changed = true
            case .partNumber:
                nextPN = trimmed
                changed = true
            case .customer:
                nextCustomer = trimmed
                changed = true
            case .rmaNumber:
                nextRMA = trimmed
                changed = true
            }
        }

        if changed,
           let updated = try? await env.ticketWorkflow.updateCustomFields(
               ticketId: ticket.id,
               serialNumber: nextSN,
               partNumber: nextPN,
               customerName: nextCustomer,
               rmaNumber: nextRMA
           ) {
            activeTicket = updated
            env.triggerRefresh([.list, .inspector])
        }
    }

    private func openInFullComposer() {
        Task {
            let latest = await editorController.requestCurrentContent()
            let candidateHTML = latest.html.isEmpty ? replyHTML : latest.html
            let candidatePlain = latest.plain.isEmpty ? MIMEParser.stripHTMLTags(candidateHTML) : latest.plain
            let hasContent = !candidatePlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || candidateHTML.localizedCaseInsensitiveContains("<img")
            let mode: ComposerMode = effectiveTicket != nil ? .ticketReply : .replyAll
            let transferPaths = attachments.compactMap { payload in
                AttachmentStorage.writeTemporaryTransferFile(filename: payload.filename, data: payload.data)?.path
            }
            openWindow(id: "composer", value: ComposerDraftContext(
                mode: mode,
                accountId: account.id,
                threadId: thread.id,
                referenceMessageId: latestMessage.id,
                ticketId: effectiveTicket?.id,
                initialBodyText: hasContent ? candidatePlain : nil,
                initialBodyHTML: hasContent ? candidateHTML : nil,
                includeFullThreadHistory: includeFullThreadHistory,
                rebuildHistory: rebuildHistory,
                initialAttachmentFilePaths: transferPaths
            ))
            replyHTML = "<p><br></p>"
            attachments.removeAll()
            editorSeedToken = UUID()
            isExpanded = false
        }
    }

    private func templateContext() -> TemplateContext {
        let recipients = computedRecipients
        let current = effectiveTicket
        return TemplateContext(
            senderName: account.displayName,
            senderEmail: account.emailAddress,
            recipientName: recipients.to.first?.displayNameOrEmail ?? current?.requesterName ?? "",
            recipientEmail: recipients.to.first?.email ?? current?.requesterEmail ?? "",
            to: recipients.to.map(\.formatted).joined(separator: ", "),
            cc: recipients.cc.map(\.formatted).joined(separator: ", "),
            date: Date(),
            subject: latestMessage.subject,
            ticketId: current?.displayCode ?? "",
            agentName: env.settingsStore.data.agentDisplayName,
            serialNumber: current?.serialNumber ?? "",
            partNumber: current?.partNumber ?? "",
            customerName: current?.customerName ?? "",
            rmaNumber: current?.rmaNumber ?? "",
            trackingNumber: env.activeExcelTrackingNumber
        )
    }

    private func attemptSendQuickReply() async {
        if env.settingsStore.data.warnMissingAttachmentOnSend && attachments.isEmpty {
            let latest = await editorController.requestCurrentContent()
            let raw = latest.html.isEmpty ? replyHTML : latest.html
            let authoredPlain = MissingAttachmentDetector.extractAuthoredPlainText(fromHTML: raw)
            if let phrase = MissingAttachmentDetector.detectAttachmentMention(in: authoredPlain) {
                detectedAttachmentPhrase = phrase
                showMissingAttachmentAlert = true
                return
            }
        }
        await sendQuickReply()
    }

    private func sendQuickReply() async {
        isSending = true
        errorMessage = nil
        defer { isSending = false }

        let settings = env.settingsStore.data
        let recipients = computedRecipients
        let current = effectiveTicket
        let latest = await editorController.requestCurrentContent()
        let rawBodyHTML = latest.html.isEmpty ? replyHTML : latest.html
        let plainBodyText = latest.plain.isEmpty ? MIMEParser.stripHTMLTags(rawBodyHTML) : latest.plain

        let bodyHTML = "<div id=\"mailz-body\" style=\"\(settings.editorBodyInlineStyle)\">\(rawBodyHTML)</div>"
        var htmlParts = [bodyHTML]
        var plainParts = [plainBodyText]

        if let sigId = selectedSignatureId,
           let sig = signatures.first(where: { $0.id == sigId }) {
            let sigHTML = TemplateRenderer.renderHTML(sig.htmlContent, context: templateContext())
            htmlParts.append("<div id=\"mailz-signature\" data-mailz-signature=\"true\">\(sigHTML)</div>")
            plainParts.append(MIMEParser.stripHTMLTags(sigHTML))
        }

        let threadMessages = (try? await env.mailRepository.fetchMessages(threadId: thread.id)) ?? []
        let attMap = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: threadMessages.map(\.id))) ?? [:]

        if includeFullThreadHistory && !threadMessages.isEmpty {
            let fullHistory = AttributionBuilder.buildFullThreadHistoryQuote(
                messages: threadMessages,
                attachmentsByMessage: attMap,
                attachmentStorage: env.attachmentStorage,
                settings: settings,
                ticketCode: current?.displayCode
            )
            htmlParts.append("<div id=\"mailz-quote\" data-mailz-quote=\"true\"><br/>\(fullHistory.html)</div>")
            plainParts.append("\n\(fullHistory.plain)")
        } else if rebuildHistory {
            let rebuilt = AttributionBuilder.buildRebuiltReferenceHistoryQuote(
                referenceMessage: latestMessage,
                threadMessages: threadMessages,
                attachmentsByMessage: attMap,
                attachmentStorage: env.attachmentStorage,
                settings: settings,
                ticketCode: current?.displayCode
            )
            htmlParts.append("<div id=\"mailz-quote\" data-mailz-quote=\"true\"><br/>\(rebuilt.html)</div>")
            plainParts.append("\n\(rebuilt.plain)")
        } else {
            let attribution = AttributionBuilder.build(
                style: settings.attributionStyle,
                customTemplate: settings.customAttributionTemplate,
                context: AttributionContext(from: latestMessage, ticketCode: current?.displayCode)
            )
            let rawRefHTML = latestMessage.bodyHTML ?? "<pre style=\"white-space:pre-wrap;\">\(AttributionBuilder.escapeHTML(latestMessage.bodyPlain))</pre>"
            let latestAtts = attMap[latestMessage.id] ?? []
            let otherAtts = attMap.filter { $0.key != latestMessage.id }.values.joined()
            let orderedAttachments = latestAtts + otherAtts
            let refHTML = MIMEBuilder.inlineCIDImagesAsDataURLs(
                in: rawRefHTML,
                attachments: orderedAttachments,
                attachmentStorage: env.attachmentStorage
            )
            htmlParts.append("<div id=\"mailz-quote\" data-mailz-quote=\"true\"><br/>\(attribution.html)\(refHTML)</div>")
            plainParts.append("\n\(attribution.plain)\n\(latestMessage.bodyPlain)")
        }

        var refs = latestMessage.references
        if !refs.contains(latestMessage.rfcMessageId) {
            refs.append(latestMessage.rfcMessageId)
        }

        let subj = latestMessage.subject.lowercased().hasPrefix("re:") ? latestMessage.subject : "Re: \(latestMessage.subject)"
        let currentAttachments = attachments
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
            ticket: current,
            targetTicketStatus: current != nil ? nextTicketStatus : nil,
            attachments: currentAttachments
        )

        do {
            let reopenCtx = ComposerDraftContext(
                mode: current != nil ? .ticketReply : .replyAll,
                accountId: account.id,
                threadId: thread.id,
                referenceMessageId: latestMessage.id,
                ticketId: current?.id,
                initialBodyText: plainBodyText,
                initialBodyHTML: rawBodyHTML,
                includeFullThreadHistory: includeFullThreadHistory,
                rebuildHistory: rebuildHistory
            )
            try await env.queueOutgoingMessage(
                request: request,
                draftIdToDelete: nil,
                reopenContext: reopenCtx
            )
            replyHTML = "<p><br></p>"
            attachments.removeAll()
            editorSeedToken = UUID()
            isExpanded = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
