import SwiftUI

struct QuickReplyBarView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let account: Account
    let thread: EmailThread
    let latestMessage: EmailMessage
    let ticket: Ticket?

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

    private var hasReplyContent: Bool {
        !MIMEParser.stripHTMLTags(replyHTML).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || replyHTML.localizedCaseInsensitiveContains("<img")
    }

    private var computedRecipients: (to: [EmailAddress], cc: [EmailAddress]) {
        let settings = env.settingsStore.data
        let ownEmail = account.emailAddress.lowercased()
        let isTicket = ticket != nil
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
                        ticket != nil ? "Quick Reply All (Ticket)" : "Quick Reply",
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
                                templateContext: templateContext()
                            ) { _, renderedHTML in
                                let replacingSlash = editorController.activeSlashQuery != nil
                                editorController.insertHTMLAtCursor(renderedHTML, replacingSlashToken: replacingSlash)
                                showTemplatePopover = false
                            }
                        }

                        Picker("", selection: $selectedSignatureId) {
                            Text("composer.no_signature").tag(Optional<UUID>.none)
                            ForEach(signatures) { sig in
                                Text(sig.name).tag(Optional(sig.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 170)

                        if ticket != nil {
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
                            Task { await sendQuickReply() }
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
        .task(id: "\(thread.id.uuidString)-\(ticket?.id.uuidString ?? "none")") {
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
    }

    private func openInFullComposer() {
        Task {
            let latest = await editorController.requestCurrentContent()
            let candidateHTML = latest.html.isEmpty ? replyHTML : latest.html
            let candidatePlain = latest.plain.isEmpty ? MIMEParser.stripHTMLTags(candidateHTML) : latest.plain
            let hasContent = !candidatePlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || candidateHTML.localizedCaseInsensitiveContains("<img")
            let mode: ComposerMode = ticket != nil ? .ticketReply : .replyAll
            openWindow(id: "composer", value: ComposerDraftContext(
                mode: mode,
                accountId: account.id,
                threadId: thread.id,
                referenceMessageId: latestMessage.id,
                ticketId: ticket?.id,
                initialBodyText: hasContent ? candidatePlain : nil,
                initialBodyHTML: hasContent ? candidateHTML : nil,
                includeFullThreadHistory: includeFullThreadHistory,
                rebuildHistory: rebuildHistory
            ))
            replyHTML = "<p><br></p>"
            editorSeedToken = UUID()
            isExpanded = false
        }
    }

    private func templateContext() -> TemplateContext {
        let recipients = computedRecipients
        return TemplateContext(
            senderName: account.displayName,
            senderEmail: account.emailAddress,
            recipientName: recipients.to.first?.displayNameOrEmail ?? "",
            recipientEmail: recipients.to.first?.email ?? "",
            to: recipients.to.map(\.formatted).joined(separator: ", "),
            cc: recipients.cc.map(\.formatted).joined(separator: ", "),
            date: Date(),
            subject: latestMessage.subject,
            ticketId: ticket?.displayCode ?? "",
            agentName: env.settingsStore.data.agentDisplayName
        )
    }

    private func sendQuickReply() async {
        isSending = true
        errorMessage = nil
        defer { isSending = false }

        let settings = env.settingsStore.data
        let recipients = computedRecipients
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
                ticketCode: ticket?.displayCode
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
                ticketCode: ticket?.displayCode
            )
            htmlParts.append("<div id=\"mailz-quote\" data-mailz-quote=\"true\"><br/>\(rebuilt.html)</div>")
            plainParts.append("\n\(rebuilt.plain)")
        } else {
            let attribution = AttributionBuilder.build(
                style: settings.attributionStyle,
                customTemplate: settings.customAttributionTemplate,
                context: AttributionContext(from: latestMessage, ticketCode: ticket?.displayCode)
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
            targetTicketStatus: ticket != nil ? nextTicketStatus : nil,
            attachments: []
        )

        do {
            let reopenCtx = ComposerDraftContext(
                mode: ticket != nil ? .ticketReply : .replyAll,
                accountId: account.id,
                threadId: thread.id,
                referenceMessageId: latestMessage.id,
                ticketId: ticket?.id,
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
            editorSeedToken = UUID()
            isExpanded = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
