import AppKit
import Foundation
import WebKit

@MainActor
enum ThreadExportService {
    static func buildExportHTML(
        thread: EmailThread,
        ticket: Ticket?,
        messages: [EmailMessage],
        notes: [TicketNote],
        includeInternalNotes: Bool,
        attachmentsByMessage: [UUID: [Attachment]]
    ) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short

        var sections: [String] = []
        sections.append("""
        <div style="border-bottom:2px solid #0969da; padding-bottom:12px; margin-bottom:18px;">
          <h1 style="margin:0 0 6px 0; font-size:20px;">\(AttributionBuilder.escapeHTML(thread.displaySubject))</h1>
          <div style="font-size:12px; color:#57606a;">
            \(ticket.map { "Ticket: <strong>\(AttributionBuilder.escapeHTML($0.displayCode))</strong> | Status: \(AttributionBuilder.escapeHTML($0.status.localizedTitle)) | Priority: \(AttributionBuilder.escapeHTML($0.priority.localizedTitle))" } ?? "Email Thread")
          </div>
        </div>
        """)

        let chronological = messages.sorted { $0.date < $1.date }
        for msg in chronological {
            let msgAttachments = (attachmentsByMessage[msg.id] ?? []).filter { !$0.isInline }
            let attNames = msgAttachments.map(\.filename).joined(separator: ", ")
            let body = msg.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(msg.bodyPlain))</pre>"
            let ccLine = msg.ccAddresses.isEmpty ? "" : "<div><strong>CC:</strong> \(AttributionBuilder.escapeHTML(msg.ccAddresses.map(\.formatted).joined(separator: ", ")))</div>"
            let attLine = attNames.isEmpty ? "" : "<div style=\"margin-top:8px; font-size:11px; color:#57606a;\"><strong>Attachments:</strong> \(AttributionBuilder.escapeHTML(attNames))</div>"

            sections.append("""
            <div style="border:1px solid #d0d7de; border-radius:8px; padding:12px 14px; margin-bottom:14px;">
              <div style="font-size:12px; margin-bottom:8px; border-bottom:1px solid #eaeef2; padding-bottom:6px;">
                <div><strong>From:</strong> \(AttributionBuilder.escapeHTML(msg.fromAddress.formatted))</div>
                <div><strong>To:</strong> \(AttributionBuilder.escapeHTML(msg.toAddresses.map(\.formatted).joined(separator: ", ")))</div>
                \(ccLine)
                <div><strong>Date:</strong> \(AttributionBuilder.escapeHTML(df.string(from: msg.date)))</div>
              </div>
              <div>\(body)</div>
              \(attLine)
            </div>
            """)
        }

        if includeInternalNotes && !notes.isEmpty {
            var noteCards = ""
            for note in notes {
                noteCards += """
                <div style="border:1px solid #d4a72c; background:#fff8c5; border-radius:6px; padding:8px 10px; margin-bottom:8px;">
                  <div style="font-size:11px; font-weight:bold; margin-bottom:4px;">\(AttributionBuilder.escapeHTML(note.authorName)) - \(AttributionBuilder.escapeHTML(df.string(from: note.createdAt)))</div>
                  <div style="font-size:12px; white-space:pre-wrap;">\(AttributionBuilder.escapeHTML(note.body))</div>
                </div>
                """
            }
            sections.append("""
            <div style="margin-top:18px;">
              <h2 style="font-size:15px; margin-bottom:8px;">Internal Team Notes</h2>
              \(noteCards)
            </div>
            """)
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8"/>
        <style>
          body {
            font-family: -apple-system, BlinkMacSystemFont, Helvetica, Arial, sans-serif;
            font-size: 13px;
            line-height: 1.5;
            color: #1f2328;
            padding: 24px;
          }
          p { margin: 0; }
          img { max-width: 100%; height: auto; }
        </style>
        </head>
        <body>\(sections.joined(separator: "\n"))</body>
        </html>
        """
    }

    static func exportToPDF(html: String, to destinationURL: URL) async throws {
        let exporter = PDFWebViewExporter()
        let data = try await exporter.renderPDF(html: html)
        try data.write(to: destinationURL, options: .atomic)
    }

    static func exportMessageToEML(
        message: EmailMessage,
        attachments: [Attachment],
        attachmentStorage: AttachmentStorage,
        to destinationURL: URL
    ) throws {
        var payloads: [OutgoingAttachmentPayload] = []
        for att in attachments where !att.isInline {
            if let rel = att.localRelativePath,
               let data = try? attachmentStorage.loadData(forRelativePath: rel) {
                payloads.append(OutgoingAttachmentPayload(
                    filename: att.filename,
                    mimeType: att.mimeType,
                    data: data
                ))
            }
        }
        let built = MIMEBuilder.build(OutgoingEmailInput(
            from: message.fromAddress,
            to: message.toAddresses,
            cc: message.ccAddresses,
            bcc: message.bccAddresses,
            subject: message.subject,
            bodyPlain: message.bodyPlain,
            bodyHTML: message.bodyHTML ?? "<pre>\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>",
            inReplyTo: message.inReplyTo,
            references: message.references,
            xMailZTicketId: message.xMailZTicketId,
            attachments: payloads,
            date: message.date,
            messageId: message.rfcMessageId
        ))
        try built.rawData.write(to: destinationURL, options: .atomic)
    }
}

@MainActor
private final class PDFWebViewExporter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Data, Error>?

    func renderPDF(html: String) async throws -> Data {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 794, height: 1123))
        webView.navigationDelegate = self
        self.webView = webView

        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let config = WKPDFConfiguration()
        webView.createPDF(configuration: config) { [weak self] result in
            Task { @MainActor in
                guard let self, let cont = self.continuation else { return }
                self.continuation = nil
                self.webView = nil
                switch result {
                case .success(let data):
                    cont.resume(returning: data)
                case .failure(let error):
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let cont = continuation else { return }
        continuation = nil
        self.webView = nil
        cont.resume(throwing: error)
    }
}
