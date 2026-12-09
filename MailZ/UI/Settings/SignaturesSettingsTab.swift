import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SignaturesSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    enum EditorMode: String, CaseIterable {
        case visual = "Visual"
        case code = "HTML"
        case split = "Split"
    }

    @State private var signatures: [HTMLSignature] = []
    @State private var accounts: [Account] = []
    @State private var selectedSignatureId: UUID?

    @State private var editorMode: EditorMode = .visual
    @State private var editorController = RichHTMLEditorController()
    @State private var editorSeedToken: UUID = UUID()
    @State private var pickedColor: Color = .primary
    @State private var showLinkSheet: Bool = false
    @State private var linkURL: String = "https://"

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(signatures, selection: $selectedSignatureId) { sig in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(sig.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Text(sig.scope.localizedTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if sig.isDefaultForMail {
                                    Text("Mail")
                                        .font(.caption2)
                                        .padding(.horizontal, 4)
                                        .background(Color.blue.opacity(0.14), in: Capsule())
                                }
                                if sig.isDefaultForTicket {
                                    Text("Ticket")
                                        .font(.caption2)
                                        .padding(.horizontal, 4)
                                        .background(Color.orange.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(sig.id)
                    }
                    .listStyle(.inset)
                    .onChange(of: selectedSignatureId) { _, _ in
                        editorSeedToken = UUID()
                    }

                    Divider()
                    HStack(spacing: 8) {
                        Button {
                            Task { await createNewSignature() }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 14, height: 14)
                        }
                        .controlSize(.small)
                        Button {
                            if let id = selectedSignatureId {
                                Task {
                                    try? await env.assetRepository.deleteSignature(id: id)
                                    await reload()
                                    env.triggerRefresh()
                                }
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 14, height: 14)
                        }
                        .controlSize(.small)
                        .disabled(selectedSignatureId == nil)
                        Spacer()
                    }
                    .padding(8)
                    .background(.bar, ignoresSafeAreaEdges: [])
                }
                .frame(width: 235)

                Divider()

                Group {
                    if let index = signatures.firstIndex(where: { $0.id == selectedSignatureId }) {
                        signatureEditor(signature: $signatures[index])
                    } else {
                        ContentUnavailableView(
                            "Select a Signature",
                            systemImage: "signature",
                            description: Text("Create HTML signatures for standard email or helpdesk ticket replies.")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showLinkSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Insert Link")
                    .font(.headline)
                TextField("https://example.com", text: $linkURL)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
                HStack {
                    Spacer()
                    Button("action.cancel") { showLinkSheet = false }
                    Button("action.add") {
                        editorController.insertLink(url: linkURL)
                        showLinkSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
        }
        .task(id: env.refreshToken) {
            await reload()
        }
    }

    @ViewBuilder
    private func signatureEditor(signature: Binding<HTMLSignature>) -> some View {
        VStack(spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Name")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                    TextField("Signature Name", text: signature.name)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Scope")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                    HStack(spacing: 12) {
                        Picker("", selection: signature.scope) {
                            ForEach(SignatureScope.allCases, id: \.self) { scope in
                                Text(scope.localizedTitle).tag(scope)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)

                        Picker("", selection: signature.accountId) {
                            Text("All Accounts").tag(Optional<UUID>.none)
                            ForEach(accounts) { acc in
                                Text(acc.displayName).tag(Optional(acc.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 190)

                        Spacer()

                        Picker("", selection: $editorMode) {
                            ForEach(EditorMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 195)
                        .onChange(of: editorMode) { _, newMode in
                            if newMode != .code {
                                editorSeedToken = UUID()
                            }
                        }
                    }
                }

                GridRow {
                    Text("Defaults")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                    HStack(spacing: 16) {
                        Toggle("Default for Mail", isOn: signature.isDefaultForMail)
                        Toggle("Default for Tickets", isOn: signature.isDefaultForTicket)
                        Spacer()
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), ignoresSafeAreaEdges: [])

            Divider()

            if editorMode != .code {
                wysiwygToolbar(signature: signature)
                Divider()
            }

            HStack(spacing: 12) {
                if editorMode == .visual || editorMode == .split {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Visual WYSIWYG Editor")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        RichHTMLTextEditor(
                            controller: editorController,
                            initialHTML: signature.wrappedValue.htmlContent,
                            seedToken: editorSeedToken,
                            defaultFontFamily: env.settingsStore.data.defaultEditorFontFamily,
                            defaultFontSizePt: env.settingsStore.data.defaultEditorFontSizePt,
                            defaultLineHeight: env.settingsStore.data.defaultEditorLineHeight,
                            spellCheckEnabled: env.settingsStore.data.editorSpellCheckEnabled,
                            htmlOutput: signature.htmlContent
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if editorMode == .code || editorMode == .split {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Raw HTML")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: Binding(
                            get: { signature.wrappedValue.htmlContent },
                            set: { newVal in
                                signature.wrappedValue.htmlContent = newVal
                                if editorMode == .split {
                                    editorController.replaceFullHTML(newVal)
                                }
                            }
                        ))
                        .font(.system(.caption, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if editorMode == .code {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Live Preview")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        let rendered = TemplateRenderer.renderHTML(
                            signature.wrappedValue.htmlContent,
                            context: TemplateContext(agentName: env.settingsStore.data.agentDisplayName)
                        )
                        HTMLPreviewWebView(htmlBody: rendered)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text("Supports variables such as {{agent_name}}, {{sender_name}}, {{sender_email}}")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("action.save") {
                    Task {
                        if editorMode != .code {
                            let latest = await editorController.requestCurrentContent()
                            if !latest.html.isEmpty {
                                signature.wrappedValue.htmlContent = latest.html
                            }
                        }
                        var updated = signature.wrappedValue
                        updated.updatedAt = Date()
                        try? await env.assetRepository.saveSignature(updated)
                        await reload()
                        env.triggerRefresh()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar, ignoresSafeAreaEdges: [])
        }
    }

    @ViewBuilder
    private func wysiwygToolbar(signature: Binding<HTMLSignature>) -> some View {
        HStack(spacing: 6) {
            Group {
                Button { editorController.execFormat("bold") } label: { Image(systemName: "bold") }
                Button { editorController.execFormat("italic") } label: { Image(systemName: "italic") }
                Button { editorController.execFormat("underline") } label: { Image(systemName: "underline") }
                Divider().frame(height: 14)

                Menu {
                    Button("Small") { editorController.setFontSize("2") }
                    Button("Normal") { editorController.setFontSize("3") }
                    Button("Large") { editorController.setFontSize("4") }
                    Button("Heading") { editorController.setFontSize("5") }
                } label: {
                    Image(systemName: "textformat.size")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                ColorPicker("", selection: $pickedColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 26)
                    .onChange(of: pickedColor) { _, newColor in
                        editorController.setForeColor(newColor.toHexString())
                    }

                Divider().frame(height: 14)

                Button { editorController.setAlignment("justifyLeft") } label: { Image(systemName: "text.alignleft") }
                Button { editorController.setAlignment("justifyCenter") } label: { Image(systemName: "text.aligncenter") }
                Button { editorController.setAlignment("justifyRight") } label: { Image(systemName: "text.alignright") }
                Button { editorController.execFormat("insertUnorderedList") } label: { Image(systemName: "list.bullet") }

                Divider().frame(height: 14)

                Button {
                    linkURL = "https://"
                    showLinkSheet = true
                } label: {
                    Image(systemName: "link")
                }

                Button {
                    insertImageFromDisk()
                } label: {
                    Image(systemName: "photo.badge.plus")
                }
                .help("Insert Image into Signature")

                Button { editorController.execFormat("removeFormat") } label: { Image(systemName: "eraser") }
            }
            .buttonStyle(.borderless)

            Spacer()

            Menu("Insert Variable") {
                Button("{{agent_name}}") { editorController.insertHTMLAtCursor("{{agent_name}}", replacingSlashToken: false) }
                Button("{{sender_name}}") { editorController.insertHTMLAtCursor("{{sender_name}}", replacingSlashToken: false) }
                Button("{{sender_email}}") { editorController.insertHTMLAtCursor("{{sender_email}}", replacingSlashToken: false) }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar, ignoresSafeAreaEdges: [])
    }

    private func insertImageFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            let dataURL = "data:\(mime);base64,\(data.base64EncodedString())"
            editorController.insertImageDataURL(dataURL)
        }
    }

    private func reload() async {
        signatures = (try? await env.assetRepository.fetchAllSignatures()) ?? []
        accounts = (try? await env.accountRepository.fetchAll()) ?? []
        if selectedSignatureId == nil || !signatures.contains(where: { $0.id == selectedSignatureId }) {
            selectedSignatureId = signatures.first?.id
        }
    }

    private func createNewSignature() async {
        let newSig = HTMLSignature(
            name: "New HTML Signature",
            htmlContent: """
            <div style="font-family:-apple-system,Helvetica,Arial,sans-serif; font-size:13px;">
              <strong>{{agent_name}}</strong><br/>
              <span style="color:#666;">Customer Support</span>
            </div>
            """,
            scope: .global
        )
        try? await env.assetRepository.saveSignature(newSig)
        await reload()
        selectedSignatureId = newSig.id
        editorSeedToken = UUID()
        env.triggerRefresh()
    }
}
