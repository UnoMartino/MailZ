import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct SingleMessageWindowView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let messageId: UUID

    @State private var message: EmailMessage?
    @State private var account: Account?
    @State private var ticket: Ticket?
    @State private var attachments: [Attachment] = []
    @State private var threadAttachments: [Attachment] = []
    @State private var allowRemoteImages: Bool = false
    @State private var forceOriginalColors: Bool = false
    @State private var contentHeight: CGFloat = 320
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var isProcessingBulkAttachments: Bool = false

    private static let messageDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd.MM.yyyy, HH:mm"
        return df
    }()

    private static let messageDateWithSecondsFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd.MM.yyyy, HH:mm:ss"
        return df
    }()

    var body: some View {
        Group {
            if let message {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.subject)
                                    .font(.title3.weight(.semibold))
                                    .textSelection(.enabled)
                                Text("From: \(message.fromAddress.formatted)")
                                    .font(.caption)
                                if !message.toAddresses.isEmpty {
                                    Text("To: \(message.toAddresses.map(\.formatted).joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if !message.ccAddresses.isEmpty {
                                    Text("CC: \(message.ccAddresses.map(\.formatted).joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if message.isOutgoing && !message.bccAddresses.isEmpty {
                                    Text("BCC: \(message.bccAddresses.map(\.formatted).joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: Self.messageDateFormatter.string(from: message.date))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.primary.opacity(0.8))
                                        .lineLimit(1)
                                }
                                .help(Self.messageDateWithSecondsFormatter.string(from: message.date))
                                if let ticket {
                                    TicketStatusBadge(status: ticket.status, code: ticket.displayCode)
                                }
                            }
                            .layoutPriority(1)
                        }

                        HStack(spacing: 8) {
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: ticket != nil ? .ticketReply : .reply,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: ticket?.id
                                ))
                            } label: {
                                Label("action.reply", systemImage: "arrowshape.turn.up.left")
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: ticket != nil ? .ticketReply : .replyAll,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: ticket?.id
                                ))
                            } label: {
                                Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2")
                            }

                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .forward,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: ticket?.id
                                ))
                            } label: {
                                Label("action.forward", systemImage: "arrowshape.turn.up.right")
                            }

                            let forwardFiles = attachments.filter {
                                !Attachment.isEffectivelyInline($0, inHTML: message.bodyHTML)
                            }
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .forward,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: ticket?.id,
                                    includeAttachments: true
                                ))
                            } label: {
                                Label("Forward with Attachments", systemImage: "paperclip")
                            }
                            .disabled(forwardFiles.isEmpty)

                            Spacer()

                            Toggle(isOn: $forceOriginalColors) {
                                Label("Original Colors", systemImage: forceOriginalColors ? "sun.max.fill" : "moon.stars")
                                    .font(.caption)
                            }
                            .toggleStyle(.button)
                            .controlSize(.small)

                            Button {
                                exportEML(message)
                            } label: {
                                Label("Export .eml", systemImage: "square.and.arrow.up")
                                    .font(.caption)
                            }
                            .controlSize(.small)
                        }

                        Divider()

                        let files = attachments.filter {
                            !Attachment.isEffectivelyInline($0, inHTML: message.bodyHTML)
                        }
                        if !files.isEmpty {
                            HStack(spacing: 8) {
                                Label("Attachments (\(files.count))", systemImage: "paperclip")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if isProcessingBulkAttachments {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Button {
                                    Task { await previewAllFiles(files, message: message) }
                                } label: {
                                    Label("Preview All", systemImage: "eye")
                                        .font(.caption2)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(isProcessingBulkAttachments)

                                Button {
                                    Task { await downloadAllFiles(files, message: message) }
                                } label: {
                                    Label("Download All", systemImage: "arrow.down.to.line")
                                        .font(.caption2)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(isProcessingBulkAttachments)
                            }

                            ForEach(files) { att in
                                HStack {
                                    Image(systemName: "doc.fill")
                                        .foregroundStyle(Color.accentColor)
                                    Text(att.filename)
                                        .font(.caption.weight(.medium))
                                    Text(ByteCountFormatter.string(fromByteCount: att.sizeBytes, countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if att.downloadState == .downloaded, let rel = att.localRelativePath {
                                        Button {
                                            let urls = files.compactMap { item -> URL? in
                                                guard item.downloadState == .downloaded, let p = item.localRelativePath else { return nil }
                                                return env.attachmentStorage.fileURL(forRelativePath: p)
                                            }
                                            let clickedURL = env.attachmentStorage.fileURL(forRelativePath: rel)
                                            quickLookURLs = urls.isEmpty ? [clickedURL] : urls
                                            quickLookURL = clickedURL
                                        } label: {
                                            Image(systemName: "eye")
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            let panel = NSSavePanel()
                                            panel.nameFieldStringValue = att.filename
                                            if panel.runModal() == .OK, let url = panel.url {
                                                try? env.attachmentStorage.exportAttachment(relativePath: rel, to: url)
                                            }
                                        } label: {
                                            Image(systemName: "arrow.down.to.line")
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Button {
                                            Task {
                                                _ = await ensureDownloaded(files: [att], message: message)
                                            }
                                        } label: {
                                            Image(systemName: "icloud.and.arrow.down")
                                        }
                                        .buttonStyle(.plain)
                                        .help("action.download")
                                    }
                                }
                                .padding(6)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                .onDrag {
                                    if let dragURL = env.attachmentStorage.dragFileURL(for: att) {
                                        return NSItemProvider(contentsOf: dragURL) ?? NSItemProvider()
                                    }
                                    return NSItemProvider()
                                }
                            }

                            Divider()
                        }

                        let html = message.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>"
                        let cidMap = buildCIDMap()

                        if MessageWebView.containsRemoteImageReferences(in: html) && !allowRemoteImages && env.settingsStore.data.blockRemoteImagesByDefault {
                            HStack {
                                Image(systemName: "shield.lefthalf.filled")
                                    .foregroundStyle(.orange)
                                Text("Remote images are blocked to protect privacy.")
                                    .font(.caption)
                                Spacer()
                                Button("action.load_remote_images") {
                                    allowRemoteImages = true
                                }
                                .controlSize(.small)
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }

                        MessageWebView(
                            htmlBody: html,
                            attachmentsByCID: cidMap,
                            allowRemoteImages: !env.settingsStore.data.blockRemoteImagesByDefault || allowRemoteImages,
                            forceOriginalColors: forceOriginalColors,
                            contentHeight: $contentHeight
                        )
                        .frame(height: max(220, contentHeight))
                    }
                    .padding(18)
                }
            } else {
                ContentUnavailableView("Message Not Found", systemImage: "envelope.open")
            }
        }
        .frame(minWidth: 640, minHeight: 500)
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .task(id: messageId) {
            message = try? await env.mailRepository.fetchMessage(id: messageId)
            if let message {
                account = try? await env.accountRepository.fetchAccount(id: message.accountId)
                ticket = try? await env.ticketRepository.fetchTicket(threadId: message.threadId)
                attachments = (try? await env.mailRepository.fetchAttachments(messageId: message.id)) ?? []
                let threadMessages = (try? await env.mailRepository.fetchMessages(threadId: message.threadId)) ?? []
                let attMap = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: threadMessages.map(\.id))) ?? [:]
                threadAttachments = Array(attMap.values.joined())
            }
        }
    }

    private func buildCIDMap() -> [String: CIDAttachmentResource] {
        let toPairs: ([Attachment]) -> [(String, CIDAttachmentResource)] = { items in
            items.compactMap { att in
                guard let rawCID = att.contentId,
                      let cid = Attachment.normalizeContentId(rawCID)?.lowercased(),
                      !cid.isEmpty,
                      let rel = att.localRelativePath else {
                    return nil
                }
                let resource = CIDAttachmentResource(
                    url: env.attachmentStorage.fileURL(forRelativePath: rel),
                    mimeType: att.mimeType,
                    filename: att.filename
                )
                return (cid, resource)
            }
        }

        let threadCIDMap = Dictionary(toPairs(threadAttachments), uniquingKeysWith: { first, _ in first })
        let msgCIDMap = Dictionary(toPairs(attachments), uniquingKeysWith: { first, _ in first })
        return threadCIDMap.merging(msgCIDMap) { _, msgVal in msgVal }
    }

    private func ensureDownloaded(files: [Attachment], message: EmailMessage) async -> [Attachment] {
        var resolved: [Attachment] = []
        var didDownload = false
        let folders = account.map { _ in } != nil ? ((try? await env.accountRepository.fetchFolders(accountId: message.accountId)) ?? []) : []
        let folder = folders.first(where: { $0.id == message.folderId })

        for att in files {
            if att.downloadState == .downloaded, let rel = att.localRelativePath,
               env.attachmentStorage.fileExists(forRelativePath: rel) {
                resolved.append(att)
            } else if let account, let folder,
                      let fetched = try? await env.syncCoordinator.downloadAttachment(
                          att,
                          account: account,
                          folder: folder,
                          message: message
                      ) {
                resolved.append(fetched)
                didDownload = true
            }
        }
        if didDownload {
            attachments = (try? await env.mailRepository.fetchAttachments(messageId: message.id)) ?? attachments
        }
        return resolved
    }

    private func previewAllFiles(_ files: [Attachment], message: EmailMessage) async {
        isProcessingBulkAttachments = true
        defer { isProcessingBulkAttachments = false }

        let downloaded = await ensureDownloaded(files: files, message: message)
        let urls = downloaded.compactMap { att -> URL? in
            guard let rel = att.localRelativePath else { return nil }
            return env.attachmentStorage.fileURL(forRelativePath: rel)
        }
        guard !urls.isEmpty else { return }
        quickLookURLs = urls
        quickLookURL = urls.first
    }

    private func downloadAllFiles(_ files: [Attachment], message: EmailMessage) async {
        isProcessingBulkAttachments = true
        defer { isProcessingBulkAttachments = false }

        let downloaded = await ensureDownloaded(files: files, message: message)
        let items: [(filename: String, relativePath: String)] = downloaded.compactMap { att in
            guard let rel = att.localRelativePath else { return nil }
            return (att.filename, rel)
        }
        guard !items.isEmpty else { return }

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

    private func exportEML(_ message: EmailMessage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        panel.nameFieldStringValue = "\(AttachmentStorage.sanitizeFilename(message.subject)).eml"
        if panel.runModal() == .OK, let url = panel.url {
            try? ThreadExportService.exportMessageToEML(
                message: message,
                attachments: attachments,
                attachmentStorage: env.attachmentStorage,
                to: url
            )
        }
    }
}
