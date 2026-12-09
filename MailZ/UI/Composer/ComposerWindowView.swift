import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ComposerWindowView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let context: ComposerDraftContext

    @State private var accounts: [Account] = []
    @State private var selectedAccountId: UUID?
    @State private var toRecipients: [EmailAddress] = []
    @State private var ccRecipients: [EmailAddress] = []
    @State private var bccRecipients: [EmailAddress] = []
    @State private var showBCC: Bool = false
    @State private var subject: String = ""

    @State private var signatures: [HTMLSignature] = []
    @State private var selectedSignatureId: UUID?
    @State private var ticket: Ticket?
    @State private var referenceMessage: EmailMessage?
    @State private var nextTicketStatus: TicketStatus = .open

    @State private var editorController = RichHTMLEditorController()
    @State private var initialEditorHTML: String = "<p><br></p>"
    @State private var editorSeedToken: UUID = UUID()
    @State private var currentHTMLOutput: String = ""
    @State private var forceOriginalColors: Bool = false
    @State private var includeFullThreadHistory: Bool = false
    @State private var rebuildHistory: Bool = false

    private struct PendingTemplatePrompt: Identifiable {
        let id = UUID()
        let template: CannedResponse
        let variables: [String]
    }

    @State private var attachments: [OutgoingAttachmentPayload] = []
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var previewTempDirectory: URL?
    @State private var showTemplatePopover: Bool = false
    @State private var pendingTemplatePrompt: PendingTemplatePrompt?
    @State private var showMissingAttachmentAlert: Bool = false
    @State private var detectedMissingAttachmentPhrase: String = ""
    @State private var templateSearchText: String = ""
    @State private var showLinkSheet: Bool = false
    @State private var linkURLInput: String = "https://"

    @State private var activeDraftId: UUID?
    @State private var draftSaveTask: Task<Void, Never>?
    @State private var draftSavedLabel: String?

    @State private var isSending: Bool = false
    @State private var isDiscarding: Bool = false
    @State private var sendErrorMessage: String?
    @State private var didLoadInitialData: Bool = false
    @State private var didFinishInitialSetup: Bool = false
    @State private var lastAutoCCSelfEmail: String?

    private var selectedAccount: Account? {
        accounts.first(where: { $0.id == selectedAccountId }) ?? accounts.first
    }

    private var isTicketMode: Bool {
        ticket != nil || context.mode == .ticketReply
    }

    var body: some View {
        VStack(spacing: 0) {
            headerFieldsSection
            Divider()
            formattingToolbar
            Divider()
            editorArea
            if !attachments.isEmpty {
                Divider()
                attachmentsStrip
            }
            Divider()
            bottomActionBar
        }
        .frame(minWidth: 680, minHeight: 540)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $showLinkSheet) {
            linkPromptSheet
        }
        .sheet(item: $pendingTemplatePrompt) { prompt in
            TemplateVariablesSheet(
                template: prompt.template,
                variables: prompt.variables,
                ticket: ticket
            ) { renderOverrides, enteredValues, saveToTicket in
                let renderedHTML = TemplateRenderer.renderHTML(
                    prompt.template.htmlContent,
                    context: currentTemplateContext(),
                    overrides: renderOverrides
                )
                let replacingSlash = editorController.activeSlashQuery != nil
                editorController.insertHTMLAtCursor(renderedHTML, replacingSlashToken: replacingSlash)
                if saveToTicket, let currentTicket = ticket {
                    Task {
                        await persistCustomFields(overrides: enteredValues, ticket: currentTicket)
                    }
                }
            }
        }
        .alert("Missing Attachment?", isPresented: $showMissingAttachmentAlert) {
            Button("Send Anyway") {
                Task { await sendMessage() }
            }
            Button("Attach Files...") {
                attachFilesWithPanel()
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("Your message mentions \"\(detectedMissingAttachmentPhrase)\" but no files are attached.")
        }
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .onDisappear {
            cleanupPreviewTempFiles()
        }
        .alert("Send Error", isPresented: Binding(
            get: { sendErrorMessage != nil },
            set: { if !$0 { sendErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendErrorMessage ?? "")
        }
        .task {
            if !didLoadInitialData {
                didLoadInitialData = true
                await loadInitialDraft()
            }
        }
        .onChange(of: editorController.activeSlashQuery) { _, newValue in
            if let newValue {
                templateSearchText = newValue
                showTemplatePopover = true
            } else if showTemplatePopover && templateSearchText.hasPrefix("/") {
                showTemplatePopover = false
            }
        }
        .onChange(of: currentHTMLOutput) { _, _ in scheduleAutoSaveDraft() }
        .onChange(of: subject) { _, _ in scheduleAutoSaveDraft() }
        .onChange(of: toRecipients) { _, _ in scheduleAutoSaveDraft() }
        .onChange(of: ccRecipients) { _, _ in scheduleAutoSaveDraft() }
        .onChange(of: bccRecipients) { _, _ in scheduleAutoSaveDraft() }
        .onChange(of: selectedAccountId) { _, _ in
            guard didFinishInitialSetup, env.settingsStore.data.autoCCSelfForMail else { return }
            applyAutoCCSelfIfNeeded(for: selectedAccount, replacing: lastAutoCCSelfEmail)
        }
        .onChange(of: includeFullThreadHistory) { _, newValue in
            guard didFinishInitialSetup, let ref = referenceMessage, context.mode != .newEmail else { return }
            if newValue && rebuildHistory {
                rebuildHistory = false
                return
            }
            refreshQuotedHistoryInEditor(for: ref, fullThreadHistory: newValue, rebuildHistory: rebuildHistory)
        }
        .onChange(of: rebuildHistory) { _, newValue in
            guard didFinishInitialSetup, let ref = referenceMessage, context.mode != .newEmail else { return }
            if newValue && includeFullThreadHistory {
                includeFullThreadHistory = false
                return
            }
            refreshQuotedHistoryInEditor(for: ref, fullThreadHistory: includeFullThreadHistory, rebuildHistory: newValue)
        }
        .onDisappear {
            draftSaveTask?.cancel()
            draftSaveTask = nil
        }
    }

    // MARK: - Header Fields

    private var headerFieldsSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("composer.from")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)

                Picker("", selection: $selectedAccountId) {
                    ForEach(accounts) { account in
                        Text("\(account.displayName) <\(account.emailAddress)>")
                            .tag(Optional(account.id))
                    }
                }
                .labelsHidden()

                Spacer()

                if let ticket {
                    TicketStatusBadge(status: ticket.status, code: ticket.displayCode)
                }

                if isTicketMode && env.settingsStore.data.autoCCEnabled {
                    Label("composer.auto_cc_badge", systemImage: "person.2.badge.plus")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12), in: Capsule())
                }

                if env.settingsStore.data.autoCCSelfForMail {
                    Label("Auto-CC Self", systemImage: "person.badge.plus")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                }

                Button(showBCC ? "Hide BCC" : "BCC") {
                    showBCC.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()
            RecipientTokenField(labelKey: "composer.to", recipients: $toRecipients)
            Divider()
            RecipientTokenField(labelKey: "composer.cc", recipients: $ccRecipients)

            if showBCC || !bccRecipients.isEmpty {
                Divider()
                RecipientTokenField(labelKey: "composer.bcc", recipients: $bccRecipients)
            }

            Divider()
            HStack(spacing: 8) {
                Text("composer.subject")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)

                TextField("composer.subject", text: $subject)
                    .textFieldStyle(.plain)
                    .font(.subheadline.weight(.medium))

                if let ticket, env.settingsStore.data.ticketTaggingEnabled {
                    let preview = TicketNumberFormatter.applyTagToSubject(
                        subject,
                        displayCode: ticket.displayCode,
                        settings: env.settingsStore.data
                    )
                    if preview != subject {
                        Text("[\(ticket.displayCode)]")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .help("Effective subject: \(preview)")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Formatting Toolbar

    private var formattingToolbar: some View {
        let sel = editorController.selectionState
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu {
                    Button {
                        editorController.setFontFamily("System Font")
                    } label: {
                        HStack {
                            Text("System Font")
                            if sel.fontFamily == "System Font" {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Divider()

                    ForEach(RichHTMLEditorController.pinnedFontFamilies, id: \.self) { family in
                        Button {
                            editorController.setFontFamily(family)
                        } label: {
                            HStack {
                                Text(family)
                                if sel.fontFamily.caseInsensitiveCompare(family) == .orderedSame {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    Divider()

                    ForEach(RichHTMLEditorController.systemFontFamilies, id: \.self) { family in
                        Button {
                            editorController.setFontFamily(family)
                        } label: {
                            HStack {
                                Text(family)
                                if sel.fontFamily.caseInsensitiveCompare(family) == .orderedSame {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "textformat")
                        Text(sel.fontFamily)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.caption)
                    .frame(maxWidth: 130, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Font Family")

                HStack(spacing: 2) {
                    Button {
                        editorController.stepFontSize(by: -1)
                    } label: {
                        Image(systemName: "minus")
                            .font(.caption2)
                            .frame(width: 16, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Decrease Font Size")

                    Menu {
                        ForEach([8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 36, 48, 72], id: \.self) { pt in
                            Button {
                                editorController.setFontSizePoints(Double(pt))
                            } label: {
                                HStack {
                                    Text("\(pt) pt")
                                    if abs(sel.fontSizePt - Double(pt)) < 0.25 {
                                        Spacer()
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(sel.formattedFontSizePt)
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 40)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Font Size (pt)")

                    Button {
                        editorController.stepFontSize(by: 1)
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption2)
                            .frame(width: 16, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Increase Font Size")
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                )

                Menu {
                    styleMenuButton("Normal", tag: "p", current: sel.textStyle)
                    styleMenuButton("Heading 1", tag: "h1", current: sel.textStyle)
                    styleMenuButton("Heading 2", tag: "h2", current: sel.textStyle)
                    styleMenuButton("Heading 3", tag: "h3", current: sel.textStyle)
                    styleMenuButton("Quote", tag: "blockquote", current: sel.textStyle)
                    styleMenuButton("Code Block", tag: "pre", current: sel.textStyle)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "textformat.abc")
                        Text(styleDisplayName(sel.textStyle))
                    }
                    .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Paragraph Style")

                Divider().frame(height: 16)

                HStack(spacing: 2) {
                    toolbarToggleButton(
                        systemImage: "bold",
                        help: "Bold",
                        isActive: sel.isBold
                    ) { editorController.execFormat("bold") }

                    toolbarToggleButton(
                        systemImage: "italic",
                        help: "Italic",
                        isActive: sel.isItalic
                    ) { editorController.execFormat("italic") }

                    toolbarToggleButton(
                        systemImage: "underline",
                        help: "Underline",
                        isActive: sel.isUnderline
                    ) { editorController.execFormat("underline") }

                    toolbarToggleButton(
                        systemImage: "strikethrough",
                        help: "Strikethrough",
                        isActive: sel.isStrikethrough
                    ) { editorController.toggleStrikethrough() }
                }

                Divider().frame(height: 16)

                Menu {
                    Button("Automatic") { editorController.setForeColor("#000000") }
                    Button("Dark Gray") { editorController.setForeColor("#4b5563") }
                    Button("Red") { editorController.setForeColor("#dc2626") }
                    Button("Orange") { editorController.setForeColor("#ea580c") }
                    Button("Green") { editorController.setForeColor("#16a34a") }
                    Button("Blue") { editorController.setForeColor("#2563eb") }
                    Button("Purple") { editorController.setForeColor("#9333ea") }
                } label: {
                    Image(systemName: "paintbrush")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Text Color")

                Menu {
                    Button("None") { editorController.setHighlightColor("transparent") }
                    Button("Yellow") { editorController.setHighlightColor("#fde047") }
                    Button("Green") { editorController.setHighlightColor("#bbf7d0") }
                    Button("Blue") { editorController.setHighlightColor("#bae6fd") }
                    Button("Pink") { editorController.setHighlightColor("#fbcfe8") }
                } label: {
                    Image(systemName: "highlighter")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Highlight Color")

                Menu {
                    alignmentMenuButton("Align Left", systemImage: "text.alignleft", command: "justifyLeft", key: "left", current: sel.alignment)
                    alignmentMenuButton("Center", systemImage: "text.aligncenter", command: "justifyCenter", key: "center", current: sel.alignment)
                    alignmentMenuButton("Align Right", systemImage: "text.alignright", command: "justifyRight", key: "right", current: sel.alignment)
                    alignmentMenuButton("Justify", systemImage: "text.justify", command: "justifyFull", key: "justify", current: sel.alignment)
                } label: {
                    Image(systemName: alignmentIconName(sel.alignment))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Text Alignment")

                Divider().frame(height: 16)

                HStack(spacing: 2) {
                    toolbarToggleButton(
                        systemImage: "list.bullet",
                        help: "Bulleted List",
                        isActive: sel.isUnorderedList
                    ) { editorController.execFormat("insertUnorderedList") }

                    toolbarToggleButton(
                        systemImage: "list.number",
                        help: "Numbered List",
                        isActive: sel.isOrderedList
                    ) { editorController.execFormat("insertOrderedList") }

                    toolbarToggleButton(
                        systemImage: "link",
                        help: "Insert Link",
                        isActive: false
                    ) {
                        linkURLInput = "https://"
                        showLinkSheet = true
                    }

                    toolbarToggleButton(
                        systemImage: "eraser",
                        help: "Clear Formatting",
                        isActive: false
                    ) { editorController.execFormat("removeFormat") }
                }

                Divider().frame(height: 16)

                Menu {
                    Button("Paste with Formatting") {
                        editorController.pasteWithFormatting()
                    }
                    Button("Paste without Formatting (Cmd+Shift+V)") {
                        editorController.pasteWithoutFormatting()
                    }
                    Button("Paste as Quotation") {
                        editorController.pasteAsQuotation()
                    }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Paste Options")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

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
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .popover(isPresented: $showTemplatePopover, arrowEdge: .bottom) {
                    TemplatePickerPopover(
                        searchText: $templateSearchText,
                        templateContext: currentTemplateContext(),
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

                if referenceMessage != nil && context.mode != .newEmail {
                    Toggle(isOn: $includeFullThreadHistory) {
                        Label("Full Thread History", systemImage: "text.alignleft")
                            .font(.caption)
                    }
                    .toggleStyle(.checkbox)
                    .help("Rebuild and include full chronological thread history using attribution settings")

                    Toggle(isOn: $rebuildHistory) {
                        Label("Rebuild History", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .toggleStyle(.checkbox)
                    .help("Rebuild the quoted history attached to this reply cleanly using attribution settings")
                }

                Spacer()

                Toggle(isOn: $forceOriginalColors) {
                    Label("Original Colors", systemImage: forceOriginalColors ? "sun.max.fill" : "moon.stars")
                        .font(.caption)
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(forceOriginalColors ? "Use Adaptive Dark Mode" : "Show Original Email Colors")

                HStack(spacing: 4) {
                    Text("composer.signature")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $selectedSignatureId) {
                        Text("composer.no_signature").tag(Optional<UUID>.none)
                        ForEach(signatures) { sig in
                            Text(sig.name).tag(Optional(sig.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                    .onChange(of: selectedSignatureId) { _, newId in
                        let html = renderedSignatureHTML(for: newId)
                        editorController.updateSignatureHTML(html)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private func toolbarToggleButton(
        systemImage: String,
        help: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.caption)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.18) : Color.clear)
                )
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func styleMenuButton(_ title: String, tag: String, current: String) -> some View {
        Button {
            editorController.setTextStyle(tag)
        } label: {
            HStack {
                Text(title)
                if current == tag {
                    Spacer()
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func styleDisplayName(_ tag: String) -> String {
        switch tag {
        case "h1": "Heading 1"
        case "h2": "Heading 2"
        case "h3": "Heading 3"
        case "blockquote": "Quote"
        case "pre": "Code Block"
        default: "Normal"
        }
    }

    private func alignmentMenuButton(
        _ title: String,
        systemImage: String,
        command: String,
        key: String,
        current: String
    ) -> some View {
        Button {
            editorController.setAlignment(command)
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                if current == key {
                    Spacer()
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func alignmentIconName(_ alignment: String) -> String {
        switch alignment {
        case "center": "text.aligncenter"
        case "right": "text.alignright"
        case "justify": "text.justify"
        default: "text.alignleft"
        }
    }

    // MARK: - Rich HTML Editor Area

    private var editorArea: some View {
        let editorSettings = env.settingsStore.data
        return RichHTMLTextEditor(
            controller: editorController,
            initialHTML: initialEditorHTML,
            seedToken: editorSeedToken,
            forceOriginalColors: forceOriginalColors,
            defaultFontFamily: editorSettings.defaultEditorFontFamily,
            defaultFontSizePt: editorSettings.defaultEditorFontSizePt,
            defaultLineHeight: editorSettings.defaultEditorLineHeight,
            spellCheckEnabled: editorSettings.editorSpellCheckEnabled,
            htmlOutput: $currentHTMLOutput
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Attachments Strip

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
                    .contextMenu {
                        Button {
                            previewAttachment(at: index)
                        } label: {
                            Label("Quick Look (Read-Only)", systemImage: "eye")
                        }
                        Button {
                            openAttachmentReadOnly(at: index)
                        } label: {
                            Label("Open Read-Only", systemImage: "arrow.up.forward.app")
                        }
                        Divider()
                        Button(role: .destructive) {
                            attachments.remove(at: index)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private func ensurePreviewTempDirectory() -> URL? {
        if let dir = previewTempDirectory,
           FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailZComposerPreview-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            previewTempDirectory = dir
            return dir
        } catch {
            return nil
        }
    }

    private func sanitizePreviewFilename(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = cleaned.drop(while: { $0 == "." })
        return stripped.isEmpty ? "attachment" : String(stripped)
    }

    private func writeReadOnlyPreviewFile(for attachment: OutgoingAttachmentPayload, index: Int) -> URL? {
        guard let rootDir = ensurePreviewTempDirectory() else { return nil }
        let slotDir = rootDir.appendingPathComponent("item-\(index)", isDirectory: true)
        try? FileManager.default.createDirectory(at: slotDir, withIntermediateDirectories: true)
        let fileURL = slotDir.appendingPathComponent(sanitizePreviewFilename(attachment.filename))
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

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            if isTicketMode {
                HStack(spacing: 6) {
                    Text("composer.ticket_next_status")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $nextTicketStatus) {
                        ForEach(TicketStatus.allCases, id: \.self) { status in
                            Label(status.localizedTitle, systemImage: status.systemImage).tag(status)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }

            if let draftSavedLabel {
                Text(draftSavedLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("Cmd+Shift+V plain paste · /shortcut template")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if activeDraftId != nil {
                Button("Discard Draft", role: .destructive) {
                    isDiscarding = true
                    draftSaveTask?.cancel()
                    draftSaveTask = nil
                    let discardId = activeDraftId
                    activeDraftId = nil
                    Task {
                        if let discardId {
                            try? await env.draftRepository.delete(id: discardId)
                            env.triggerRefresh([.sidebar, .list])
                        }
                        dismiss()
                    }
                }
                .controlSize(.small)
            }

            Button("action.cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                Task { await attemptSend() }
            } label: {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("action.send", systemImage: "paperplane.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(isSending || selectedAccount == nil || (toRecipients.isEmpty && ccRecipients.isEmpty && bccRecipients.isEmpty))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var linkPromptSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert Link")
                .font(.headline)
            TextField("https://example.com", text: $linkURLInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            HStack {
                Spacer()
                Button("action.cancel") { showLinkSheet = false }
                Button("action.add") {
                    editorController.insertLink(url: linkURLInput)
                    showLinkSheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }

    // MARK: - Draft Loading, Auto-Save & Sending

    private func loadInitialDraft() async {
        defer { didFinishInitialSetup = true }
        includeFullThreadHistory = context.includeFullThreadHistory
        rebuildHistory = context.rebuildHistory && !context.includeFullThreadHistory
        editorController.onRequestTemplatePicker = {
            templateSearchText = ""
            showTemplatePopover = true
        }

        let fetchedAccounts = (try? await env.accountRepository.fetchAll()) ?? []
        accounts = fetchedAccounts
        signatures = (try? await env.assetRepository.fetchAllSignatures()) ?? []

        if let existingId = context.existingDraftId,
           let savedDraft = try? await env.draftRepository.fetch(id: existingId) {
            activeDraftId = savedDraft.id
            selectedAccountId = savedDraft.accountId ?? fetchedAccounts.first?.id
            toRecipients = savedDraft.toAddresses
            ccRecipients = savedDraft.ccAddresses
            bccRecipients = savedDraft.bccAddresses
            showBCC = !bccRecipients.isEmpty
            subject = savedDraft.subject
            selectedSignatureId = savedDraft.signatureId
            nextTicketStatus = savedDraft.nextTicketStatus
            if let tId = savedDraft.ticketId {
                ticket = try? await env.ticketRepository.fetchTicket(id: tId)
            }
            if let refId = savedDraft.referenceMessageId {
                referenceMessage = try? await env.mailRepository.fetchMessage(id: refId)
            }
            initialEditorHTML = savedDraft.bodyHTML.isEmpty ? "<p><br></p>" : savedDraft.bodyHTML
            currentHTMLOutput = initialEditorHTML
            editorSeedToken = UUID()
            return
        }

        activeDraftId = context.draftId

        for path in context.initialAttachmentFilePaths {
            let url = URL(fileURLWithPath: path)
            addAttachment(from: url)
            if url.path.contains("MailZTransfer") {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }

        if let preferredAccountId = context.accountId,
           fetchedAccounts.contains(where: { $0.id == preferredAccountId }) {
            selectedAccountId = preferredAccountId
        } else {
            selectedAccountId = fetchedAccounts.first?.id
        }

        if let tId = context.ticketId {
            ticket = try? await env.ticketRepository.fetchTicket(id: tId)
        } else if let threadId = context.threadId {
            ticket = try? await env.ticketRepository.fetchTicket(threadId: threadId)
        }

        if let refId = context.referenceMessageId {
            referenceMessage = try? await env.mailRepository.fetchMessage(id: refId)
        }

        let settings = env.settingsStore.data
        nextTicketStatus = settings.ticketReplyDefaultNextStatus
        let ownEmail = selectedAccount?.emailAddress.lowercased() ?? ""

        if let ref = referenceMessage {
            switch context.mode {
            case .newEmail:
                break
            case .reply:
                let replyTarget = ref.replyToAddresses.first ?? ref.fromAddress
                toRecipients = [replyTarget]
                subject = ref.subject.lowercased().hasPrefix("re:") ? ref.subject : "Re: \(ref.subject)"
            case .replyAll, .ticketReply:
                let primary: [EmailAddress]
                if ref.isOutgoing {
                    primary = ref.toAddresses
                } else {
                    let replyTarget = ref.replyToAddresses.first ?? ref.fromAddress
                    let otherTo = ref.toAddresses.filter { $0.normalizedEmail != ownEmail && $0.normalizedEmail != replyTarget.normalizedEmail }
                    primary = [replyTarget] + otherTo
                }

                if context.mode == .ticketReply && !settings.ticketDefaultReplyAll {
                    toRecipients = [ref.replyToAddresses.first ?? ref.fromAddress]
                    ccRecipients = []
                } else {
                    toRecipients = EmailAddress.deduplicated(primary)
                    var ccList = ref.ccAddresses.filter { $0.normalizedEmail != ownEmail }
                    if context.mode == .ticketReply && settings.autoCCEnabled,
                       let autoAddr = EmailAddress.parseSingle(settings.autoCCAddress) {
                        if !ccList.contains(where: { $0.normalizedEmail == autoAddr.normalizedEmail }) {
                            ccList.append(autoAddr)
                        }
                    }
                    ccRecipients = EmailAddress.deduplicated(ccList)
                }
                subject = ref.subject.lowercased().hasPrefix("re:") ? ref.subject : "Re: \(ref.subject)"
            case .forward:
                toRecipients = []
                ccRecipients = []
                subject = ref.subject.lowercased().hasPrefix("fwd:") ? ref.subject : "Fwd: \(ref.subject)"
                if context.includeAttachments {
                    await preloadAttachmentsForForward(from: ref)
                }
            }
        }

        if settings.autoCCSelfForMail {
            applyAutoCCSelfIfNeeded(for: selectedAccount, replacing: nil)
        }

        let resolvedSig = try? await env.assetRepository.resolveDefaultSignature(
            for: selectedAccount,
            isTicket: isTicketMode
        )
        selectedSignatureId = resolvedSig?.id

        let bodyIntroHTML: String
        if let initialHTML = context.initialBodyHTML, !initialHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodyIntroHTML = initialHTML
        } else if let initialBody = context.initialBodyText, !initialBody.isEmpty {
            bodyIntroHTML = initialBody
                .components(separatedBy: "\n")
                .map { "<p>\(AttributionBuilder.escapeHTML($0.isEmpty ? " " : $0))</p>" }
                .joined(separator: "\n")
        } else {
            bodyIntroHTML = "<p><br></p>"
        }

        var parts: [String] = ["<div id=\"mailz-body\" style=\"\(settings.editorBodyInlineStyle)\">\(bodyIntroHTML)</div>"]
        let sigHTML = renderedSignatureHTML(for: selectedSignatureId)
        if !sigHTML.isEmpty {
            parts.append("<div id=\"mailz-signature\" data-mailz-signature=\"true\">\(sigHTML)</div>")
        }

        if let ref = referenceMessage, context.mode != .newEmail {
            let quoteInnerHTML = await buildQuoteInnerHTML(
                for: ref,
                fullThreadHistory: includeFullThreadHistory,
                rebuildHistory: rebuildHistory,
                settings: settings
            )
            // Clean attribution + original content without forced coloring or indentation
            parts.append("""
            <div id="mailz-quote" data-mailz-quote="true">
              <br/>
              \(quoteInnerHTML)
            </div>
            """)
        }

        initialEditorHTML = parts.joined(separator: "\n")
        currentHTMLOutput = initialEditorHTML
        editorSeedToken = UUID()
    }

    private func refreshQuotedHistoryInEditor(
        for ref: EmailMessage,
        fullThreadHistory: Bool,
        rebuildHistory: Bool
    ) {
        Task {
            let quoteInner = await buildQuoteInnerHTML(
                for: ref,
                fullThreadHistory: fullThreadHistory,
                rebuildHistory: rebuildHistory,
                settings: env.settingsStore.data
            )
            editorController.updateQuoteHTML(quoteInner)
        }
    }

    private func buildQuoteInnerHTML(
        for ref: EmailMessage,
        fullThreadHistory: Bool,
        rebuildHistory: Bool,
        settings: AppSettingsData
    ) async -> String {
        let threadMessages = (try? await env.mailRepository.fetchMessages(threadId: ref.threadId)) ?? []
        let attMap = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: threadMessages.map(\.id))) ?? [:]

        if fullThreadHistory && !threadMessages.isEmpty {
            return AttributionBuilder.buildFullThreadHistoryQuote(
                messages: threadMessages,
                attachmentsByMessage: attMap,
                attachmentStorage: env.attachmentStorage,
                settings: settings,
                ticketCode: ticket?.displayCode
            ).html
        }

        if rebuildHistory {
            return AttributionBuilder.buildRebuiltReferenceHistoryQuote(
                referenceMessage: ref,
                threadMessages: threadMessages,
                attachmentsByMessage: attMap,
                attachmentStorage: env.attachmentStorage,
                settings: settings,
                ticketCode: ticket?.displayCode
            ).html
        }

        let attribution = AttributionBuilder.build(
            style: settings.attributionStyle,
            customTemplate: settings.customAttributionTemplate,
            context: AttributionContext(from: ref, ticketCode: ticket?.displayCode)
        )
        let rawRefHTML = ref.bodyHTML ?? "<pre style=\"white-space:pre-wrap;\">\(AttributionBuilder.escapeHTML(ref.bodyPlain))</pre>"
        let refAtts = attMap[ref.id] ?? []
        let otherAtts = attMap.filter { $0.key != ref.id }.values.joined()
        let refHTML = MIMEBuilder.inlineCIDImagesAsDataURLs(
            in: rawRefHTML,
            attachments: refAtts + otherAtts,
            attachmentStorage: env.attachmentStorage
        )
        return "\(attribution.html)\n\(refHTML)"
    }

    private func preloadAttachmentsForForward(from ref: EmailMessage) async {
        let fetched = (try? await env.mailRepository.fetchAttachments(messageId: ref.id)) ?? []
        let files = fetched.filter { !Attachment.isEffectivelyInline($0, inHTML: ref.bodyHTML) }
        guard !files.isEmpty else { return }

        let targetAccount = accounts.first(where: { $0.id == ref.accountId }) ?? selectedAccount
        let folders = (try? await env.accountRepository.fetchFolders(accountId: ref.accountId)) ?? []
        let folder = folders.first(where: { $0.id == ref.folderId })

        for att in files {
            var resolvedRelPath = att.localRelativePath
            if resolvedRelPath == nil || !env.attachmentStorage.fileExists(forRelativePath: resolvedRelPath ?? "") {
                if let targetAccount, let folder,
                   let downloaded = try? await env.syncCoordinator.downloadAttachment(
                       att,
                       account: targetAccount,
                       folder: folder,
                       message: ref
                   ) {
                    resolvedRelPath = downloaded.localRelativePath
                }
            }
            guard let rel = resolvedRelPath else { continue }
            let url = env.attachmentStorage.fileURL(forRelativePath: rel)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            attachments.append(OutgoingAttachmentPayload(
                filename: att.filename,
                mimeType: att.mimeType,
                data: data
            ))
        }
    }

    private func applyAutoCCSelfIfNeeded(for account: Account?, replacing previousEmail: String?) {
        if let previousEmail {
            ccRecipients.removeAll { $0.normalizedEmail == previousEmail }
        }
        guard let account else {
            lastAutoCCSelfEmail = nil
            return
        }
        let ownAddr = account.senderAddress
        if !ccRecipients.contains(where: { $0.normalizedEmail == ownAddr.normalizedEmail }) {
            ccRecipients = EmailAddress.deduplicated(ccRecipients + [ownAddr])
        }
        lastAutoCCSelfEmail = ownAddr.normalizedEmail
    }

    private func scheduleAutoSaveDraft() {
        guard didLoadInitialData, didFinishInitialSetup, !isDiscarding, !isSending else { return }
        draftSaveTask?.cancel()
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, !isSending, !isDiscarding else { return }
            let hasContent = !toRecipients.isEmpty
                || !ccRecipients.isEmpty
                || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !MIMEParser.stripHTMLTags(currentHTMLOutput).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasContent else { return }

            let draftId = activeDraftId ?? UUID()
            activeDraftId = draftId
            let draft = EmailDraft(
                id: draftId,
                accountId: selectedAccountId,
                mode: context.mode,
                threadId: context.threadId ?? referenceMessage?.threadId,
                referenceMessageId: context.referenceMessageId,
                ticketId: ticket?.id,
                to: toRecipients,
                cc: ccRecipients,
                bcc: bccRecipients,
                subject: subject,
                bodyHTML: currentHTMLOutput,
                signatureId: selectedSignatureId,
                nextTicketStatus: nextTicketStatus,
                updatedAt: Date()
            )
            guard !Task.isCancelled, !isDiscarding else { return }
            try? await env.draftRepository.save(draft)
            guard !Task.isCancelled, !isDiscarding else { return }
            draftSavedLabel = "Draft saved"
            env.triggerRefresh([.sidebar, .list])
        }
    }

    private func renderedSignatureHTML(for signatureId: UUID?) -> String {
        guard let signatureId,
              let sig = signatures.first(where: { $0.id == signatureId }) else {
            return ""
        }
        return TemplateRenderer.renderHTML(sig.htmlContent, context: currentTemplateContext())
    }

    private func currentTemplateContext() -> TemplateContext {
        let primaryTo = toRecipients.first
        return TemplateContext(
            senderName: selectedAccount?.displayName ?? env.settingsStore.data.agentDisplayName,
            senderEmail: selectedAccount?.emailAddress ?? "",
            recipientName: primaryTo?.displayNameOrEmail ?? ticket?.requesterName ?? "",
            recipientEmail: primaryTo?.email ?? ticket?.requesterEmail ?? "",
            to: toRecipients.map(\.formatted).joined(separator: ", "),
            cc: ccRecipients.map(\.formatted).joined(separator: ", "),
            date: Date(),
            subject: subject,
            ticketId: ticket?.displayCode ?? "",
            agentName: env.settingsStore.data.agentDisplayName,
            serialNumber: ticket?.serialNumber ?? "",
            partNumber: ticket?.partNumber ?? "",
            customerName: ticket?.customerName ?? "",
            rmaNumber: ticket?.rmaNumber ?? ""
        )
    }

    private func persistCustomFields(overrides: [String: String], ticket currentTicket: Ticket) async {
        var nextSN = currentTicket.serialNumber
        var nextPN = currentTicket.partNumber
        var nextCustomer = currentTicket.customerName
        var nextRMA = currentTicket.rmaNumber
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
               ticketId: currentTicket.id,
               serialNumber: nextSN,
               partNumber: nextPN,
               customerName: nextCustomer,
               rmaNumber: nextRMA
           ) {
            ticket = updated
            env.triggerRefresh([.list, .inspector])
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

    private func attemptSend() async {
        if env.settingsStore.data.warnMissingAttachmentOnSend && attachments.isEmpty {
            let latestContent = await editorController.requestCurrentContent()
            let rawHTML = latestContent.html.isEmpty ? currentHTMLOutput : latestContent.html
            let authoredPlain = MissingAttachmentDetector.extractAuthoredPlainText(fromHTML: rawHTML)
            if let phrase = MissingAttachmentDetector.detectAttachmentMention(in: authoredPlain) {
                detectedMissingAttachmentPhrase = phrase
                showMissingAttachmentAlert = true
                return
            }
        }
        await sendMessage()
    }

    private func sendMessage() async {
        guard let account = selectedAccount else { return }
        draftSaveTask?.cancel()
        isSending = true
        defer { isSending = false }

        let latestContent = await editorController.requestCurrentContent()
        let rawHTML = latestContent.html.isEmpty ? currentHTMLOutput : latestContent.html
        let finalHTML: String
        if !rawHTML.contains("id=\"mailz-body\"") && !rawHTML.contains("font-family:") {
            finalHTML = "<div style=\"\(env.settingsStore.data.editorBodyInlineStyle)\">\(rawHTML)</div>"
        } else {
            finalHTML = rawHTML
        }
        let finalPlain = latestContent.plain.isEmpty ? MIMEParser.stripHTMLTags(finalHTML) : latestContent.plain

        var refs = referenceMessage?.references ?? []
        if let refMsgId = referenceMessage?.rfcMessageId, !refs.contains(refMsgId) {
            refs.append(refMsgId)
        }

        let resolvedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(No Subject)" : subject

        // Persist draft before queuing if Undo Send is enabled so user can undo & reopen cleanly
        var reopenContext: ComposerDraftContext?
        if env.settingsStore.data.undoSendDelaySeconds > 0 {
            let draftId = activeDraftId ?? UUID()
            let draft = EmailDraft(
                id: draftId,
                accountId: account.id,
                mode: context.mode,
                threadId: context.threadId ?? referenceMessage?.threadId,
                referenceMessageId: context.referenceMessageId,
                ticketId: ticket?.id,
                to: toRecipients,
                cc: ccRecipients,
                bcc: bccRecipients,
                subject: resolvedSubject,
                bodyHTML: finalHTML,
                signatureId: selectedSignatureId,
                nextTicketStatus: nextTicketStatus,
                updatedAt: Date()
            )
            try? await env.draftRepository.save(draft)
            activeDraftId = draftId
            reopenContext = ComposerDraftContext(existingDraftId: draftId, mode: context.mode)
        }

        do {
            try await env.queueOutgoingMessage(
                request: OutgoingComposeRequest(
                    account: account,
                    to: toRecipients,
                    cc: ccRecipients,
                    bcc: bccRecipients,
                    subject: resolvedSubject,
                    bodyHTML: finalHTML,
                    bodyPlain: finalPlain,
                    inReplyTo: referenceMessage?.rfcMessageId,
                    references: refs,
                    existingThreadId: context.threadId ?? referenceMessage?.threadId,
                    ticket: ticket,
                    targetTicketStatus: isTicketMode ? nextTicketStatus : nil,
                    attachments: attachments
                ),
                draftIdToDelete: activeDraftId,
                reopenContext: reopenContext
            )
            dismiss()
        } catch {
            sendErrorMessage = error.localizedDescription
        }
    }
}
