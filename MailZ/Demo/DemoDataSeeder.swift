import Foundation

nonisolated final class DemoDataSeeder: Sendable {
    private let accountRepository: AccountRepository
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository
    private let assetRepository: AssetRepository
    private let contactRepository: ContactRepository
    private let labelRepository: LabelRepository
    private let ruleRepository: RuleRepository
    private let attachmentStorage: AttachmentStorage

    init(
        accountRepository: AccountRepository,
        mailRepository: MailRepository,
        ticketRepository: TicketRepository,
        assetRepository: AssetRepository,
        contactRepository: ContactRepository,
        labelRepository: LabelRepository,
        ruleRepository: RuleRepository,
        attachmentStorage: AttachmentStorage
    ) {
        self.accountRepository = accountRepository
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
        self.assetRepository = assetRepository
        self.contactRepository = contactRepository
        self.labelRepository = labelRepository
        self.ruleRepository = ruleRepository
        self.attachmentStorage = attachmentStorage
    }

    func seedIfEmpty(settings: AppSettingsData) async throws {
        let existing = try await accountRepository.fetchAll()
        if !existing.isEmpty {
            return
        }
        try await seedDemoWorkspace(settings: settings)
    }

    func resetAndSeedDemoWorkspace(settings: AppSettingsData) async throws {
        let existing = try await accountRepository.fetchAll()
        for account in existing where account.isDemo {
            attachmentStorage.deleteAttachments(forAccountId: account.id)
            try await accountRepository.delete(accountId: account.id)
        }
        try await seedDemoWorkspace(settings: settings)
    }

    func seedDemoWorkspace(settings: AppSettingsData) async throws {
        // 1. Seed Labels
        let existingLabels = try await labelRepository.fetchAll()
        let vipLabel: MailLabel
        let bugLabel: MailLabel
        let invoiceLabel: MailLabel
        let urgentLabel: MailLabel

        if existingLabels.isEmpty {
            vipLabel = MailLabel(name: "VIP", colorHex: "#D97706", symbolName: "star.fill", sortOrder: 0)
            bugLabel = MailLabel(name: "Bug", colorHex: "#DC2626", symbolName: "ladybug.fill", sortOrder: 1)
            invoiceLabel = MailLabel(name: "Faktura", colorHex: "#2563EB", symbolName: "creditcard.fill", sortOrder: 2)
            urgentLabel = MailLabel(name: "Pilne", colorHex: "#EA580C", symbolName: "bolt.fill", sortOrder: 3)
            for lbl in [vipLabel, bugLabel, invoiceLabel, urgentLabel] {
                try await labelRepository.save(lbl)
            }
        } else {
            vipLabel = existingLabels.first ?? MailLabel(name: "VIP", colorHex: "#D97706", symbolName: "star.fill")
            bugLabel = existingLabels.dropFirst().first ?? vipLabel
            invoiceLabel = existingLabels.dropFirst(2).first ?? vipLabel
            urgentLabel = existingLabels.dropFirst(3).first ?? vipLabel
        }

        // 2. Seed Automation Rules
        let existingRules = try await ruleRepository.fetchAll()
        if existingRules.isEmpty {
            let invoiceRule = AutomationRule(
                name: "Tag Invoice Emails",
                isEnabled: true,
                priorityOrder: 0,
                matchField: .subject,
                matchOperator: .contains,
                matchValue: "faktur",
                actionCreateTicket: false,
                actionSetPriority: .high,
                actionAssignLabelId: invoiceLabel.id,
                actionMoveToFolderRole: nil,
                actionMarkRead: false
            )
            try await ruleRepository.save(invoiceRule)
        }

        // 3. Seed Contacts
        let demoContacts = [
            Contact(firstName: "Anna", lastName: "Nowak", displayName: "Anna Nowak", email: "anna.nowak@client-corp.example", company: "Client Corp Sp. z o.o.", phone: "+48 600 100 200", notes: "Lead Infrastructure Architect (VIP)", isVIP: true, autoCollected: false),
            Contact(firstName: "Marek", lastName: "Zieliński", displayName: "Marek Zieliński", email: "marek.zielinski@partner.example", company: "Partner Tech", phone: "+48 601 222 333", notes: "Integrations & Webhooks", isVIP: false, autoCollected: false),
            Contact(firstName: "Katarzyna", lastName: "Wiśniewska", displayName: "Katarzyna Wiśniewska", email: "k.wisniewska@biuro.example", company: "Biuro Rachunkowe", phone: "+48 602 444 555", notes: "", isVIP: false, autoCollected: false),
            Contact(firstName: "Magdalena", lastName: "Wójcik", displayName: "Magdalena Wójcik", email: "m.wojcik@finance.example", company: "Acme Finance", phone: "+48 603 777 888", notes: "Q4 Budget Owner", isVIP: true, autoCollected: false)
        ]
        for contact in demoContacts {
            if (try? await contactRepository.find(email: contact.email)) == nil {
                try await contactRepository.save(contact)
            }
        }

        // 4. Seed Signatures
        let existingSignatures = try await assetRepository.fetchAllSignatures()
        let mailSigId: UUID
        let ticketSigId: UUID

        if existingSignatures.isEmpty {
            let globalSig = HTMLSignature(
                name: "Acme Global Standard",
                htmlContent: """
                <div style="font-family:-apple-system,Helvetica,Arial,sans-serif; font-size:13px; color:#555555; margin-top:12px; border-top:1px solid #d8dee4; padding-top:10px;">
                  <strong>Acme Systems</strong><br/>
                  <span>Customer Operations</span>
                </div>
                """,
                scope: .global,
                accountId: nil,
                isDefaultForMail: false,
                isDefaultForTicket: false
            )
            let mailSig = HTMLSignature(
                name: "Jan Kowalski - Direct Mail",
                htmlContent: """
                <div style="font-family:-apple-system,Helvetica,Arial,sans-serif; font-size:13px; color:#333333; margin-top:12px; border-top:1px solid #d8dee4; padding-top:10px;">
                  <strong>Jan Kowalski</strong><br/>
                  <span>Senior Operations Specialist, Acme Systems</span><br/>
                  <a href="mailto:jan.kowalski@acme.example">jan.kowalski@acme.example</a>
                </div>
                """,
                scope: .mail,
                accountId: nil,
                isDefaultForMail: true,
                isDefaultForTicket: false
            )
            let ticketSig = HTMLSignature(
                name: "Technical Support Team",
                htmlContent: """
                <div style="font-family:-apple-system,Helvetica,Arial,sans-serif; font-size:13px; color:#333333; margin-top:12px; border-top:1px solid #0969da; padding-top:10px;">
                  <strong>{{agent_name}}</strong><br/>
                  <span>Acme Technical Helpdesk</span><br/>
                  <span style="color:#666666;">Direct support reply via MailZ</span>
                </div>
                """,
                scope: .ticket,
                accountId: nil,
                isDefaultForMail: false,
                isDefaultForTicket: true
            )
            try await assetRepository.saveSignature(globalSig)
            try await assetRepository.saveSignature(mailSig)
            try await assetRepository.saveSignature(ticketSig)
            mailSigId = mailSig.id
            ticketSigId = ticketSig.id
        } else {
            mailSigId = existingSignatures.first(where: { $0.isDefaultForMail })?.id ?? existingSignatures[0].id
            ticketSigId = existingSignatures.first(where: { $0.isDefaultForTicket })?.id ?? existingSignatures[0].id
        }

        // 5. Seed Canned Responses
        let existingTemplates = try await assetRepository.fetchAllCannedResponses()
        if existingTemplates.isEmpty {
            let templates = [
                CannedResponse(
                    title: "Initial Greeting",
                    shortcut: "/powitanie",
                    category: "Helpdesk",
                    htmlContent: "<p>Dzień dobry {{recipient_name}},</p><p>Dziękujemy za zgłoszenie (<strong>{{ticket_id}}</strong>) w sprawie: <em>{{subject}}</em>. Analizujemy temat i wrócimy z aktualizacją najszybciej jak to możliwe.</p>",
                    plainFallback: "Dzień dobry {{recipient_name}}, dziękujemy za zgłoszenie ({{ticket_id}}) w sprawie: {{subject}}."
                ),
                CannedResponse(
                    title: "Status Update",
                    shortcut: "/status",
                    category: "Helpdesk",
                    htmlContent: "<p>Cześć {{recipient_name}},</p><p>Przekazujemy aktualizację dotyczącą zgłoszenia <strong>{{ticket_id}}</strong>. Nasz zespół inżynierski weryfikuje logi konfiguracyjne.</p>",
                    plainFallback: "Cześć {{recipient_name}}, przekazujemy aktualizację dotyczącą zgłoszenia {{ticket_id}}."
                ),
                CannedResponse(
                    title: "Request Diagnostic Logs",
                    shortcut: "/diagnostyka",
                    category: "Technical",
                    htmlContent: "<p>Dzień dobry,</p><p>Aby przyspieszyć analizę zgłoszenia <strong>{{ticket_id}}</strong>, prosimy o przesłanie aktualnego raportu diagnostycznego oraz zrzutu konfiguracji TLS.</p>",
                    plainFallback: "Prosimy o przesłanie aktualnego raportu diagnostycznego dla {{ticket_id}}."
                ),
                CannedResponse(
                    title: "Resolution Confirmation",
                    shortcut: "/zamkniecie",
                    category: "Helpdesk",
                    htmlContent: "<p>Dzień dobry {{recipient_name}},</p><p>Usterka w zgłoszeniu <strong>{{ticket_id}}</strong> została usunięta. Gdyby problem powrócił, wystarczy odpowiedzieć bezpośrednio na tę wiadomość.</p>",
                    plainFallback: "Usterka w zgłoszeniu {{ticket_id}} została usunięta."
                )
            ]
            for t in templates {
                try await assetRepository.saveCannedResponse(t)
            }
        }

        // 6. Seed Demo Accounts
        let supportAccount = Account(
            displayName: "Acme Support (Demo IMAP)",
            emailAddress: "support@acme.example",
            incomingProtocol: .imap,
            incomingHost: "imap.acme.example",
            incomingPort: 993,
            incomingTLS: .implicitTLS,
            incomingUsername: "support@acme.example",
            smtpHost: "smtp.acme.example",
            smtpPort: 465,
            smtpTLS: .implicitTLS,
            smtpUsername: "support@acme.example",
            pop3PollIntervalMinutes: 5,
            pop3DeletePolicy: .never,
            pop3DeleteAfterDays: 14,
            autoConvertToTickets: true,
            defaultMailSignatureId: mailSigId,
            defaultTicketSignatureId: ticketSigId,
            isEnabled: true,
            isDemo: true,
            lastSyncAt: Date()
        )

        let personalAccount = Account(
            displayName: "Jan Kowalski (Demo POP3)",
            emailAddress: "jan.kowalski@acme.example",
            incomingProtocol: .pop3,
            incomingHost: "pop3.acme.example",
            incomingPort: 995,
            incomingTLS: .implicitTLS,
            incomingUsername: "jan.kowalski@acme.example",
            smtpHost: "smtp.acme.example",
            smtpPort: 587,
            smtpTLS: .startTLS,
            smtpUsername: "jan.kowalski@acme.example",
            pop3PollIntervalMinutes: 5,
            pop3DeletePolicy: .afterDays,
            pop3DeleteAfterDays: 14,
            autoConvertToTickets: false,
            defaultMailSignatureId: mailSigId,
            defaultTicketSignatureId: ticketSigId,
            isEnabled: true,
            isDemo: true,
            lastSyncAt: Date()
        )

        try await accountRepository.save(supportAccount)
        try await accountRepository.save(personalAccount)

        let supportFolders = try await accountRepository.ensureDefaultFolders(for: supportAccount)
        let personalFolders = try await accountRepository.ensureDefaultFolders(for: personalAccount)

        let supportInbox = supportFolders.first(where: { $0.role == .inbox })!
        let supportSent = supportFolders.first(where: { $0.role == .sent })!
        let personalInbox = personalFolders.first(where: { $0.role == .inbox })!

        let now = Date()
        var seq = try await ticketRepository.nextSequenceNumber()

        // --- Thread / Ticket 1: Urgent New Ticket (4h old -> triggers SLA breached badge) + CID SVG + Attachment ---
        let t1Id = UUID()
        let m1Id = UUID()
        let code1 = TicketNumberFormatter.formatDisplayCode(sequenceNumber: seq, settings: settings)
        seq += 1

        let svgBanner = """
        <svg xmlns="http://www.w3.org/2000/svg" width="380" height="72" viewBox="0 0 380 72">
          <rect width="380" height="72" rx="10" fill="#1e293b"/>
          <circle cx="36" cy="36" r="14" fill="#ef4444"/>
          <text x="64" y="33" fill="#f8fafc" font-family="Helvetica, Arial, sans-serif" font-size="14" font-weight="bold">Gateway Cluster EU-West-2</text>
          <text x="64" y="51" fill="#94a3b8" font-family="Helvetica, Arial, sans-serif" font-size="12">TLS Handshake Error Rate: 14.8% (Alert #492)</text>
        </svg>
        """
        let att1InlineId = UUID()
        let att1InlinePath = try attachmentStorage.saveAttachmentData(
            Data(svgBanner.utf8),
            accountId: supportAccount.id,
            messageId: m1Id,
            attachmentId: att1InlineId,
            filename: "gateway-alert.svg"
        )
        let att1Inline = Attachment(
            id: att1InlineId,
            messageId: m1Id,
            filename: "gateway-alert.svg",
            mimeType: "image/svg+xml",
            contentId: "gateway-banner-01",
            isInline: true,
            sizeBytes: Int64(svgBanner.utf8.count),
            localRelativePath: att1InlinePath,
            downloadState: .downloaded
        )

        let diagReport = """
        Acme Diagnostic Snapshot
        Node: gw-eu-west-02
        Timestamp: 2026-11-29T10:15:00Z
        Error: SSL_CTX_use_certificate_chain_file: expired intermediate CA
        Affected Port: 993 (IMAPS)
        """
        let att1FileId = UUID()
        let att1FilePath = try attachmentStorage.saveAttachmentData(
            Data(diagReport.utf8),
            accountId: supportAccount.id,
            messageId: m1Id,
            attachmentId: att1FileId,
            filename: "diagnostic-report.txt"
        )
        let att1File = Attachment(
            id: att1FileId,
            messageId: m1Id,
            filename: "diagnostic-report.txt",
            mimeType: "text/plain",
            contentId: nil,
            isInline: false,
            sizeBytes: Int64(diagReport.utf8.count),
            localRelativePath: att1FilePath,
            downloadState: .downloaded
        )

        let t1 = EmailThread(
            id: t1Id,
            accountId: supportAccount.id,
            normalizedSubject: "błąd certyfikatu tls na bramce eu-west-2",
            displaySubject: "Błąd certyfikatu TLS na bramce EU-West-2"
        )
        let m1 = EmailMessage(
            id: m1Id,
            accountId: supportAccount.id,
            folderId: supportInbox.id,
            threadId: t1Id,
            rfcMessageId: "demo-msg-001@client-corp.example",
            fromName: "Anna Nowak",
            fromEmail: "anna.nowak@client-corp.example",
            to: [EmailAddress(name: "Acme Support", email: "support@acme.example")],
            cc: [EmailAddress(name: "IT Ops", email: "it-ops@client-corp.example")],
            subject: "Błąd certyfikatu TLS na bramce EU-West-2",
            date: now.addingTimeInterval(-14400),
            receivedAt: now.addingTimeInterval(-14400),
            bodyPlain: "Dzień dobry, obserwujemy błędy handshake TLS na porcie 993. W załączeniu raport diagnostyczny.",
            bodyHTML: """
            <p>Dzień dobry,</p>
            <p>Od godziny 10:15 obserwujemy błędy handshake TLS na porcie <strong>993</strong> w naszym klastrze produkcyjnym.</p>
            <p><img src="cid:gateway-banner-01" alt="Gateway Status" style="max-width:100%; border-radius:8px;"/></p>
            <p>W załączeniu przesyłam plik <code>diagnostic-report.txt</code> z pełnym śladem błędu.</p>
            <p style="background-color:#ffffff; color:#1f497d; padding:4px;"><strong>Anna Nowak</strong><br/>Infrastructure Lead, Client Corp</p>
            """,
            isRead: false,
            isFlagged: true,
            xMailZTicketId: code1
        )
        try await mailRepository.saveThreadAndMessage(thread: t1, message: m1, attachments: [att1Inline, att1File])

        let ticket1 = Ticket(
            displayCode: code1,
            sequenceNumber: seq - 1,
            accountId: supportAccount.id,
            threadId: t1Id,
            status: .new,
            priority: .urgent,
            subject: t1.displaySubject,
            requesterName: "Anna Nowak",
            requesterEmail: "anna.nowak@client-corp.example",
            createdAt: m1.date,
            updatedAt: m1.date
        )
        try await ticketRepository.createTicketWithLink(ticket1, messageIds: [m1Id], matchedBy: .autoConvert)
        try await labelRepository.assignLabel(threadId: t1Id, labelId: vipLabel.id)
        try await labelRepository.assignLabel(threadId: t1Id, labelId: bugLabel.id)

        // --- Thread / Ticket 2: Open Multi-Message Thread with Quoted History, Attachments, Remote Image Blocking & Outlook HTML ---
        let t2Id = UUID()
        let m2aId = UUID()
        let m2bId = UUID()
        let code2 = TicketNumberFormatter.formatDisplayCode(sequenceNumber: seq, settings: settings)
        seq += 1

        let t2 = EmailThread(
            id: t2Id,
            accountId: supportAccount.id,
            normalizedSubject: "konfiguracja webhooka dla faktur",
            displaySubject: "Konfiguracja webhooka dla faktur"
        )
        let m2a = EmailMessage(
            id: m2aId,
            accountId: supportAccount.id,
            folderId: supportInbox.id,
            threadId: t2Id,
            rfcMessageId: "demo-msg-002a@partner.example",
            fromName: "Marek Zieliński",
            fromEmail: "marek.zielinski@partner.example",
            to: [EmailAddress(name: "Acme Support", email: "support@acme.example")],
            cc: [EmailAddress(name: "Billing Team", email: "billing@partner.example")],
            subject: "Konfiguracja webhooka dla faktur",
            date: now.addingTimeInterval(-7200),
            receivedAt: now.addingTimeInterval(-7200),
            bodyPlain: "Cześć, czy możemy zwiększyć limit timeout dla webhooka fakturującego do 15 sekund?",
            bodyHTML: """
            <p>Cześć,</p>
            <p>Czy możemy zwiększyć limit timeout dla webhooka fakturującego do 15 sekund? Poniżej podgląd panelu (zdalny obrazek testowy):</p>
            <p><img src="https://example.com/assets/webhook-diagram.png" alt="Remote Webhook Diagram (Blocked by default)"/></p>
            <div style="background-color:#ffffff; color:#222222;">Pozdrawiam,<br/>Marek Zieliński<br/><span style="color:#1f497d;">Partner Tech</span></div>
            """,
            isRead: true
        )
        let att2OldId = UUID()
        let oldConfigJSON = "{ \"webhook_timeout_sec\": 5 }"
        let att2OldPath = try attachmentStorage.saveAttachmentData(
            Data(oldConfigJSON.utf8),
            accountId: supportAccount.id,
            messageId: m2aId,
            attachmentId: att2OldId,
            filename: "webhook-old-config.json"
        )
        let att2Old = Attachment(
            id: att2OldId,
            messageId: m2aId,
            filename: "webhook-old-config.json",
            mimeType: "application/json",
            isInline: false,
            sizeBytes: Int64(oldConfigJSON.utf8.count),
            localRelativePath: att2OldPath,
            downloadState: .downloaded
        )

        let m2b = EmailMessage(
            id: m2bId,
            accountId: supportAccount.id,
            folderId: supportSent.id,
            threadId: t2Id,
            rfcMessageId: "demo-msg-002b@acme.example",
            inReplyTo: m2a.rfcMessageId,
            references: [m2a.rfcMessageId],
            fromName: supportAccount.displayName,
            fromEmail: supportAccount.emailAddress,
            to: [EmailAddress(name: "Marek Zieliński", email: "marek.zielinski@partner.example")],
            cc: [
                EmailAddress(name: "Billing Team", email: "billing@partner.example"),
                EmailAddress(name: "Acme Support", email: "support@acme.example")
            ],
            subject: "Re: [\(code2)] Konfiguracja webhooka dla faktur",
            date: now.addingTimeInterval(-5400),
            receivedAt: now.addingTimeInterval(-5400),
            bodyPlain: "Cześć Marku, podnieśliśmy timeout do 15s na środowisku staging. Daj znać po testach.",
            bodyHTML: """
            <p>Cześć Marku,</p>
            <p>Podnieśliśmy limit timeout do <strong>15 sekund</strong> na środowisku staging. Proszę o weryfikację po Waszej stronie.</p>
            <p>Pozdrawiamy,<br/>Zespół Acme</p>
            <div id="mailz-quote" data-mailz-quote="true">
              <p>W dniu 29 lis 2026 o 12:50, Marek Zieliński &lt;marek.zielinski@partner.example&gt; napisał(a):</p>
              <p>Cześć, czy możemy zwiększyć limit timeout dla webhooka fakturującego do 15 sekund?</p>
            </div>
            """,
            isRead: true,
            isOutgoing: true,
            xMailZTicketId: code2
        )
        let att2NewId = UUID()
        let newConfigJSON = "{ \"webhook_timeout_sec\": 15, \"env\": \"staging\" }"
        let att2NewPath = try attachmentStorage.saveAttachmentData(
            Data(newConfigJSON.utf8),
            accountId: supportAccount.id,
            messageId: m2bId,
            attachmentId: att2NewId,
            filename: "webhook-staging-config.json"
        )
        let att2New = Attachment(
            id: att2NewId,
            messageId: m2bId,
            filename: "webhook-staging-config.json",
            mimeType: "application/json",
            isInline: false,
            sizeBytes: Int64(newConfigJSON.utf8.count),
            localRelativePath: att2NewPath,
            downloadState: .downloaded
        )

        try await mailRepository.saveThreadAndMessage(thread: t2, message: m2a, attachments: [att2Old])
        try await mailRepository.saveThreadAndMessage(thread: t2, message: m2b, attachments: [att2New])

        let ticket2 = Ticket(
            displayCode: code2,
            sequenceNumber: seq - 1,
            accountId: supportAccount.id,
            threadId: t2Id,
            status: .open,
            priority: .high,
            subject: t2.displaySubject,
            requesterName: "Marek Zieliński",
            requesterEmail: "marek.zielinski@partner.example",
            createdAt: m2a.date,
            updatedAt: m2b.date
        )
        try await ticketRepository.createTicketWithLink(ticket2, messageIds: [m2aId, m2bId], matchedBy: .rfcHeaders)
        try await labelRepository.assignLabel(threadId: t2Id, labelId: invoiceLabel.id)
        try await ticketRepository.saveNote(TicketNote(
            ticketId: ticket2.id,
            authorName: settings.agentDisplayName,
            body: "Zweryfikowano konfigurację po stronie API Gateway. Limit 15s aktywny tylko dla konta partner.example."
        ))

        // --- Thread / Ticket 3: Pending Ticket ---
        let t3Id = UUID()
        let m3Id = UUID()
        let code3 = TicketNumberFormatter.formatDisplayCode(sequenceNumber: seq, settings: settings)
        seq += 1

        let t3 = EmailThread(
            id: t3Id,
            accountId: supportAccount.id,
            normalizedSubject: "eksport raportów csv - kodowanie znaków",
            displaySubject: "Eksport raportów CSV - kodowanie znaków"
        )
        let m3 = EmailMessage(
            id: m3Id,
            accountId: supportAccount.id,
            folderId: supportInbox.id,
            threadId: t3Id,
            rfcMessageId: "demo-msg-003@biuro.example",
            fromName: "Katarzyna Wiśniewska",
            fromEmail: "k.wisniewska@biuro.example",
            to: [EmailAddress(name: "Acme Support", email: "support@acme.example")],
            subject: "Eksport raportów CSV - kodowanie znaków",
            date: now.addingTimeInterval(-86400),
            receivedAt: now.addingTimeInterval(-86400),
            bodyPlain: "Dzień dobry, czy plik CSV może być eksportowany z UTF-8 BOM dla programu Excel?",
            bodyHTML: "<p>Dzień dobry,</p><p>Czy plik CSV może być eksportowany z <strong>UTF-8 BOM</strong>, aby polskie znaki otwierały się poprawnie w programie Excel?</p>",
            isRead: true
        )
        try await mailRepository.saveThreadAndMessage(thread: t3, message: m3, attachments: [])

        let ticket3 = Ticket(
            displayCode: code3,
            sequenceNumber: seq - 1,
            accountId: supportAccount.id,
            threadId: t3Id,
            status: .pending,
            priority: .normal,
            subject: t3.displaySubject,
            requesterName: "Katarzyna Wiśniewska",
            requesterEmail: "k.wisniewska@biuro.example",
            createdAt: m3.date,
            updatedAt: m3.date
        )
        try await ticketRepository.createTicketWithLink(ticket3, messageIds: [m3Id], matchedBy: .autoConvert)

        // --- Thread / Ticket 4: Closed Ticket ---
        let t4Id = UUID()
        let m4Id = UUID()
        let code4 = TicketNumberFormatter.formatDisplayCode(sequenceNumber: seq, settings: settings)
        seq += 1

        let t4 = EmailThread(
            id: t4Id,
            accountId: supportAccount.id,
            normalizedSubject: "reset dostępu sso dla nowego pracownika",
            displaySubject: "Reset dostępu SSO dla nowego pracownika"
        )
        let m4 = EmailMessage(
            id: m4Id,
            accountId: supportAccount.id,
            folderId: supportInbox.id,
            threadId: t4Id,
            rfcMessageId: "demo-msg-004@nordic.example",
            fromName: "Tomasz Lewandowski",
            fromEmail: "tomasz.lewandowski@nordic.example",
            to: [EmailAddress(name: "Acme Support", email: "support@acme.example")],
            subject: "Reset dostępu SSO dla nowego pracownika",
            date: now.addingTimeInterval(-172800),
            receivedAt: now.addingTimeInterval(-172800),
            bodyPlain: "Proszę o ponowne wysłanie zaproszenia SSO dla konta piotr@nordic.example.",
            bodyHTML: "<p>Proszę o ponowne wysłanie zaproszenia SSO dla konta <code>piotr@nordic.example</code>. Dziękuję!</p>",
            isRead: true
        )
        try await mailRepository.saveThreadAndMessage(thread: t4, message: m4, attachments: [])

        let ticket4 = Ticket(
            displayCode: code4,
            sequenceNumber: seq - 1,
            accountId: supportAccount.id,
            threadId: t4Id,
            status: .closed,
            priority: .low,
            subject: t4.displaySubject,
            requesterName: "Tomasz Lewandowski",
            requesterEmail: "tomasz.lewandowski@nordic.example",
            createdAt: m4.date,
            updatedAt: m4.date,
            closedAt: now.addingTimeInterval(-160000)
        )
        try await ticketRepository.createTicketWithLink(ticket4, messageIds: [m4Id], matchedBy: .autoConvert)

        // --- Regular POP3 Mail Thread ---
        let t5Id = UUID()
        let m5Id = UUID()
        let t5 = EmailThread(
            id: t5Id,
            accountId: personalAccount.id,
            normalizedSubject: "podsumowanie kwartalne i budżet Q4",
            displaySubject: "Podsumowanie kwartalne i budżet Q4"
        )
        let m5 = EmailMessage(
            id: m5Id,
            accountId: personalAccount.id,
            folderId: personalInbox.id,
            threadId: t5Id,
            rfcMessageId: "demo-msg-005@finance.example",
            pop3UIDL: "demo-pop3-uidl-005",
            fromName: "Magdalena Wójcik",
            fromEmail: "m.wojcik@finance.example",
            to: [EmailAddress(name: "Jan Kowalski", email: "jan.kowalski@acme.example")],
            cc: [EmailAddress(name: "Zarząd", email: "board@acme.example")],
            subject: "Podsumowanie kwartalne i budżet Q4",
            date: now.addingTimeInterval(-3600),
            receivedAt: now.addingTimeInterval(-3600),
            bodyPlain: "Cześć Janek, przesyłam agendę na jutrzejsze spotkanie budżetowe.",
            bodyHTML: """
            <p>Cześć Janek,</p>
            <p>Przesyłam agendę na jutrzejsze spotkanie budżetowe o 10:00. Jeśli temat wymaga dalszej obsługi helpdeskowej, możesz przekonwertować tę wiadomość na ticket jednym kliknięciem.</p>
            <ul>
              <li>Przegląd kosztów infrastruktury</li>
              <li>Plan wdrożenia MailZ w dziale obsługi klienta</li>
            </ul>
            <p>Pozdrawiam,<br/>Magdalena</p>
            """,
            isRead: false
        )
        try await mailRepository.saveThreadAndMessage(thread: t5, message: m5, attachments: [])
    }
}
