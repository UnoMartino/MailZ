import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExportThreadSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    enum ExportFormat: String, CaseIterable {
        case pdf = "PDF Document"
        case eml = "Raw Email (.eml - Latest Message)"
    }

    let thread: EmailThread
    let ticket: Ticket?
    let messages: [EmailMessage]
    let attachmentsByMessage: [UUID: [Attachment]]

    @State private var format: ExportFormat = .pdf
    @State private var includeInternalNotes: Bool = false
    @State private var isExporting: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export Conversation", systemImage: "square.and.arrow.up")
                .font(.headline)

            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { fmt in
                    Text(fmt.rawValue).tag(fmt)
                }
            }
            .pickerStyle(.radioGroup)

            if format == .pdf && ticket != nil {
                Toggle("Include internal team notes", isOn: $includeInternalNotes)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                Button {
                    Task { await performExport() }
                } label: {
                    if isExporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Export...", systemImage: "arrow.down.doc")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExporting || messages.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private func performExport() async {
        isExporting = true
        errorMessage = nil
        defer { isExporting = false }

        let panel = NSSavePanel()
        let baseName = AttachmentStorage.sanitizeFilename(ticket?.displayCode ?? thread.displaySubject)
        if format == .pdf {
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "\(baseName).pdf"
        } else {
            panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
            panel.nameFieldStringValue = "\(baseName).eml"
        }

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        do {
            switch format {
            case .pdf:
                let notes: [TicketNote]
                if includeInternalNotes, let ticket {
                    notes = (try? await env.ticketRepository.fetchNotes(ticketId: ticket.id)) ?? []
                } else {
                    notes = []
                }
                let html = ThreadExportService.buildExportHTML(
                    thread: thread,
                    ticket: ticket,
                    messages: messages,
                    notes: notes,
                    includeInternalNotes: includeInternalNotes,
                    attachmentsByMessage: attachmentsByMessage
                )
                try await ThreadExportService.exportToPDF(html: html, to: destinationURL)
            case .eml:
                if let latest = messages.max(by: { $0.date < $1.date }) {
                    try ThreadExportService.exportMessageToEML(
                        message: latest,
                        attachments: attachmentsByMessage[latest.id] ?? [],
                        attachmentStorage: env.attachmentStorage,
                        to: destinationURL
                    )
                }
            }
            env.statusBannerMessage = "Wyeksportowano do pliku \(destinationURL.lastPathComponent)."
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
