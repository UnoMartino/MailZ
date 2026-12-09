import Foundation
import GRDB

nonisolated enum V6CustomFieldsAndAttachmentFTS {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v6_custom_fields_and_attachment_fts") { db in
            try db.alter(table: "tickets") { t in
                t.add(column: "serialNumber", .text)
                t.add(column: "partNumber", .text)
                t.add(column: "customerName", .text)
            }
            try db.create(
                index: "idx_tickets_serial_number",
                on: "tickets",
                columns: ["serialNumber"]
            )

            try db.execute(sql: """
                DROP TRIGGER IF EXISTS tickets_ai;
                DROP TRIGGER IF EXISTS tickets_ad;
                DROP TRIGGER IF EXISTS tickets_au;
                DROP TABLE IF EXISTS tickets_fts;

                CREATE VIRTUAL TABLE tickets_fts USING fts5(
                    displayCode,
                    subject,
                    requesterName,
                    requesterEmail,
                    serialNumber,
                    partNumber,
                    customerName,
                    content='tickets',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                CREATE TRIGGER tickets_ai AFTER INSERT ON tickets BEGIN
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail, new.serialNumber, new.partNumber, new.customerName);
                END;
                CREATE TRIGGER tickets_ad AFTER DELETE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail, old.serialNumber, old.partNumber, old.customerName);
                END;
                CREATE TRIGGER tickets_au AFTER UPDATE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail, old.serialNumber, old.partNumber, old.customerName);
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail, new.serialNumber, new.partNumber, new.customerName);
                END;
                INSERT INTO tickets_fts(tickets_fts) VALUES('rebuild');
                """)

            try db.alter(table: "attachments") { t in
                t.add(column: "extractedText", .text)
            }

            try db.execute(sql: """
                CREATE VIRTUAL TABLE attachments_fts USING fts5(
                    filename,
                    extractedText,
                    content='attachments',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                CREATE TRIGGER attachments_ai AFTER INSERT ON attachments BEGIN
                    INSERT INTO attachments_fts(rowid, filename, extractedText)
                    VALUES (new.rowid, new.filename, new.extractedText);
                END;
                CREATE TRIGGER attachments_ad AFTER DELETE ON attachments BEGIN
                    INSERT INTO attachments_fts(attachments_fts, rowid, filename, extractedText)
                    VALUES ('delete', old.rowid, old.filename, old.extractedText);
                END;
                CREATE TRIGGER attachments_au AFTER UPDATE ON attachments BEGIN
                    INSERT INTO attachments_fts(attachments_fts, rowid, filename, extractedText)
                    VALUES ('delete', old.rowid, old.filename, old.extractedText);
                    INSERT INTO attachments_fts(rowid, filename, extractedText)
                    VALUES (new.rowid, new.filename, new.extractedText);
                END;
                INSERT INTO attachments_fts(attachments_fts) VALUES('rebuild');
                """)

            try db.create(table: "ticket_dismissed_link_suggestions") { t in
                t.column("ticketId", .text).notNull().references("tickets", onDelete: .cascade)
                t.column("threadId", .text).notNull().references("threads", onDelete: .cascade)
                t.primaryKey(["ticketId", "threadId"])
            }
        }
    }
}
