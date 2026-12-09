import SwiftUI

struct TemplatesSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    @State private var templates: [CannedResponse] = []
    @State private var selectedId: UUID?

    private static let sampleDate = Date()

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(templates, selection: $selectedId) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(item.shortcut)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(item.id)
                    }
                    .listStyle(.inset)

                    Divider()
                    HStack(spacing: 8) {
                        Button {
                            Task { await createTemplate() }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 14, height: 14)
                        }
                        .controlSize(.small)
                        Button {
                            if let id = selectedId {
                                Task {
                                    try? await env.assetRepository.deleteCannedResponse(id: id)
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
                        .disabled(selectedId == nil)
                        Spacer()
                    }
                    .padding(8)
                    .background(.bar, ignoresSafeAreaEdges: [])
                }
                .frame(width: 240)

                Divider()

                Group {
                    if let index = templates.firstIndex(where: { $0.id == selectedId }) {
                        templateEditor(item: $templates[index])
                    } else {
                        ContentUnavailableView(
                            "Select a Template",
                            systemImage: "text.badge.plus",
                            description: Text("Create reusable HTML canned responses triggered with /shortcut or Cmd+Shift+T.")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: env.refreshToken) {
            await reload()
        }
    }

    @ViewBuilder
    private func templateEditor(item: Binding<CannedResponse>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Title")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)
                        TextField("Template Title", text: item.title)
                            .textFieldStyle(.roundedBorder)
                    }

                    GridRow {
                        Text("Shortcut")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)
                        HStack(spacing: 12) {
                            TextField("/keyword", text: item.shortcut)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)
                            Text("Category")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("Category", text: item.category)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Variables:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(TemplateRenderer.supportedVariables, id: \.self) { variable in
                            Button(variable) {
                                item.htmlContent.wrappedValue += variable
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), ignoresSafeAreaEdges: [])

            Divider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Template HTML")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: item.htmlContent)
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

                VStack(alignment: .leading, spacing: 6) {
                    Text("Rendered Preview")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    let sampleContext = TemplateContext(
                        senderName: "Acme Support",
                        senderEmail: "support@acme.example",
                        recipientName: "Anna Nowak",
                        recipientEmail: "anna.nowak@client.example",
                        to: "anna.nowak@client.example",
                        cc: "support@acme.example",
                        date: Self.sampleDate,
                        subject: "Błąd certyfikatu TLS",
                        ticketId: "TICKET - 001",
                        agentName: env.settingsStore.data.agentDisplayName
                    )
                    let rendered = TemplateRenderer.renderHTML(item.wrappedValue.htmlContent, context: sampleContext)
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
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("action.save") {
                    var updated = item.wrappedValue
                    let rawShortcut = updated.shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.shortcut = rawShortcut.hasPrefix("/") ? rawShortcut : "/\(rawShortcut)"
                    updated.plainFallback = MIMEParser.stripHTMLTags(updated.htmlContent)
                    updated.updatedAt = Date()
                    Task {
                        try? await env.assetRepository.saveCannedResponse(updated)
                        await reload()
                        env.triggerRefresh()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar, ignoresSafeAreaEdges: [])
        }
    }

    private func reload() async {
        templates = (try? await env.assetRepository.fetchAllCannedResponses()) ?? []
        if selectedId == nil || !templates.contains(where: { $0.id == selectedId }) {
            selectedId = templates.first?.id
        }
    }

    private func createTemplate() async {
        let newResp = CannedResponse(
            title: "New Template",
            shortcut: "/template\(templates.count + 1)",
            category: "General",
            htmlContent: "<p>Dzień dobry {{recipient_name}},</p><p>W sprawie zgłoszenia <strong>{{ticket_id}}</strong>:</p>"
        )
        try? await env.assetRepository.saveCannedResponse(newResp)
        await reload()
        selectedId = newResp.id
        env.triggerRefresh()
    }
}
