import Foundation
import GRDB

nonisolated enum V1InitialSchema {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1_initial_schema") { db in
            try db.create(table: "accounts") { t in
                t.primaryKey("id", .text).notNull()
                t.column("displayName", .text).notNull()
                t.column("emailAddress", .text).notNull()
                t.column("incomingProtocol", .text).notNull()
                t.column("incomingHost", .text).notNull()
                t.column("incomingPort", .integer).notNull()
                t.column("incomingTLS", .text).notNull()
                t.column("incomingUsername", .text).notNull()
                t.column("smtpHost", .text).notNull()
                t.column("smtpPort", .integer).notNull()
                t.column("smtpTLS", .text).notNull()
                t.column("smtpUsername", .text).notNull()
                t.column("pop3PollIntervalMinutes", .integer).notNull()
                t.column("pop3DeletePolicy", .text).notNull()
                t.column("pop3DeleteAfterDays", .integer).notNull()
                t.column("autoConvertToTickets", .boolean).notNull()
                t.column("defaultMailSignatureId", .text)
                t.column("defaultTicketSignatureId", .text)
                t.column("isEnabled", .boolean).notNull()
                t.column("isDemo", .boolean).notNull()
                t.column("lastSyncAt", .datetime)
                t.column("lastSyncError", .text)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "folders") { t in
                t.primaryKey("id", .text).notNull()
                t.column("accountId", .text).notNull().references("accounts", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("remotePath", .text).notNull()
                t.column("role", .text).notNull()
                t.column("uidValidity", .integer)
                t.column("uidNext", .integer)
                t.column("unreadCount", .integer).notNull()
                t.column("sortOrder", .integer).notNull()
            }
            try db.create(index: "idx_folders_account_path", on: "folders", columns: ["accountId", "remotePath"], unique: true)

            try db.create(table: "threads") { t in
                t.primaryKey("id", .text).notNull()
                t.column("accountId", .text).notNull().references("accounts", onDelete: .cascade)
                t.column("normalizedSubject", .text).notNull()
                t.column("displaySubject", .text).notNull()
                t.column("lastMessageAt", .datetime).notNull()
                t.column("snippet", .text).notNull()
                t.column("messageCount", .integer).notNull()
                t.column("unreadCount", .integer).notNull()
                t.column("hasAttachments", .boolean).notNull()
                t.column("participantSummary", .text).notNull()
            }
            try db.create(index: "idx_threads_account_last", on: "threads", columns: ["accountId", "lastMessageAt"])
            try db.create(index: "idx_threads_account_norm_subj", on: "threads", columns: ["accountId", "normalizedSubject"])

            try db.create(table: "messages") { t in
                t.primaryKey("id", .text).notNull()
                t.column("accountId", .text).notNull().references("accounts", onDelete: .cascade)
                t.column("folderId", .text).notNull().references("folders", onDelete: .cascade)
                t.column("threadId", .text).notNull().references("threads", onDelete: .cascade)
                t.column("rfcMessageId", .text).notNull()
                t.column("inReplyTo", .text)
                t.column("referencesJson", .text).notNull()
                t.column("remoteUID", .integer)
                t.column("pop3UIDL", .text)
                t.column("fromName", .text)
                t.column("fromEmail", .text).notNull()
                t.column("toJson", .text).notNull()
                t.column("ccJson", .text).notNull()
                t.column("bccJson", .text).notNull()
                t.column("replyToJson", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("date", .datetime).notNull()
                t.column("receivedAt", .datetime).notNull()
                t.column("bodyPlain", .text).notNull()
                t.column("bodyHTML", .text)
                t.column("snippet", .text).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("isFlagged", .boolean).notNull()
                t.column("isOutgoing", .boolean).notNull()
                t.column("isDraft", .boolean).notNull()
                t.column("isDeduplicatedEcho", .boolean).notNull()
                t.column("xMailZTicketId", .text)
                t.column("rawHeaders", .text).notNull()
                t.column("sizeBytes", .integer).notNull()
            }
            try db.create(index: "idx_messages_rfc_id", on: "messages", columns: ["rfcMessageId"])
            try db.create(index: "idx_messages_account_rfc_id", on: "messages", columns: ["accountId", "rfcMessageId"])
            try db.create(index: "idx_messages_folder_uid", on: "messages", columns: ["folderId", "remoteUID"])
            try db.create(index: "idx_messages_thread_date", on: "messages", columns: ["threadId", "date"])
            try db.create(index: "idx_messages_account_uidl", on: "messages", columns: ["accountId", "pop3UIDL"])

            try db.execute(sql: """
                CREATE VIRTUAL TABLE messages_fts USING fts5(
                    subject,
                    bodyPlain,
                    fromName,
                    fromEmail,
                    toJson,
                    ccJson,
                    xMailZTicketId,
                    content='messages',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                """)

            try db.execute(sql: """
                CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN
                    INSERT INTO messages_fts(rowid, subject, bodyPlain, fromName, fromEmail, toJson, ccJson, xMailZTicketId)
                    VALUES (new.rowid, new.subject, new.bodyPlain, new.fromName, new.fromEmail, new.toJson, new.ccJson, new.xMailZTicketId);
                END;
                CREATE TRIGGER messages_ad AFTER DELETE ON messages BEGIN
                    INSERT INTO messages_fts(messages_fts, rowid, subject, bodyPlain, fromName, fromEmail, toJson, ccJson, xMailZTicketId)
                    VALUES ('delete', old.rowid, old.subject, old.bodyPlain, old.fromName, old.fromEmail, old.toJson, old.ccJson, old.xMailZTicketId);
                END;
                CREATE TRIGGER messages_au AFTER UPDATE ON messages BEGIN
                    INSERT INTO messages_fts(messages_fts, rowid, subject, bodyPlain, fromName, fromEmail, toJson, ccJson, xMailZTicketId)
                    VALUES ('delete', old.rowid, old.subject, old.bodyPlain, old.fromName, old.fromEmail, old.toJson, old.ccJson, old.xMailZTicketId);
                    INSERT INTO messages_fts(rowid, subject, bodyPlain, fromName, fromEmail, toJson, ccJson, xMailZTicketId)
                    VALUES (new.rowid, new.subject, new.bodyPlain, new.fromName, new.fromEmail, new.toJson, new.ccJson, new.xMailZTicketId);
                END;
                """)

            try db.create(table: "attachments") { t in
                t.primaryKey("id", .text).notNull()
                t.column("messageId", .text).notNull().references("messages", onDelete: .cascade)
                t.column("filename", .text).notNull()
                t.column("mimeType", .text).notNull()
                t.column("contentId", .text)
                t.column("isInline", .boolean).notNull()
                t.column("sizeBytes", .integer).notNull()
                t.column("localRelativePath", .text)
                t.column("imapPartSpecifier", .text)
                t.column("downloadState", .text).notNull()
            }
            try db.create(index: "idx_attachments_message", on: "attachments", columns: ["messageId"])
            try db.create(index: "idx_attachments_cid", on: "attachments", columns: ["messageId", "contentId"])

            try db.create(table: "pop3_server_state") { t in
                t.primaryKey("id", .text).notNull()
                t.column("accountId", .text).notNull().references("accounts", onDelete: .cascade)
                t.column("uidl", .text).notNull()
                t.column("rfcMessageId", .text)
                t.column("fetchedAt", .datetime).notNull()
                t.column("deletedOnServerAt", .datetime)
            }
            try db.create(index: "idx_pop3_state_account_uidl", on: "pop3_server_state", columns: ["accountId", "uidl"], unique: true)

            try db.create(table: "tickets") { t in
                t.primaryKey("id", .text).notNull()
                t.column("displayCode", .text).notNull()
                t.column("sequenceNumber", .integer).notNull()
                t.column("accountId", .text).notNull().references("accounts", onDelete: .cascade)
                t.column("threadId", .text).notNull().references("threads", onDelete: .cascade)
                t.column("status", .text).notNull()
                t.column("priority", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("requesterName", .text)
                t.column("requesterEmail", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("closedAt", .datetime)
            }
            try db.create(index: "idx_tickets_display_code", on: "tickets", columns: ["displayCode"], unique: true)
            try db.create(index: "idx_tickets_thread", on: "tickets", columns: ["threadId"], unique: true)
            try db.create(index: "idx_tickets_status_updated", on: "tickets", columns: ["status", "updatedAt"])
            try db.create(index: "idx_tickets_requester", on: "tickets", columns: ["requesterEmail", "updatedAt"])

            try db.create(table: "ticket_messages") { t in
                t.primaryKey("id", .text).notNull()
                t.column("ticketId", .text).notNull().references("tickets", onDelete: .cascade)
                t.column("messageId", .text).notNull().references("messages", onDelete: .cascade)
                t.column("matchedBy", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "idx_ticket_messages_unique", on: "ticket_messages", columns: ["ticketId", "messageId"], unique: true)

            try db.create(table: "ticket_notes") { t in
                t.primaryKey("id", .text).notNull()
                t.column("ticketId", .text).notNull().references("tickets", onDelete: .cascade)
                t.column("authorName", .text).notNull()
                t.column("body", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_ticket_notes_ticket", on: "ticket_notes", columns: ["ticketId", "createdAt"])

            try db.create(table: "signatures") { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("htmlContent", .text).notNull()
                t.column("scope", .text).notNull()
                t.column("accountId", .text).references("accounts", onDelete: .cascade)
                t.column("isDefaultForMail", .boolean).notNull()
                t.column("isDefaultForTicket", .boolean).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "canned_responses") { t in
                t.primaryKey("id", .text).notNull()
                t.column("title", .text).notNull()
                t.column("shortcut", .text).notNull()
                t.column("category", .text).notNull()
                t.column("htmlContent", .text).notNull()
                t.column("plainFallback", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_canned_shortcut", on: "canned_responses", columns: ["shortcut"])
        }
    }
}
