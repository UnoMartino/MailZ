import Foundation
import GRDB

nonisolated enum V7TicketRMANumber {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v7_ticket_rma_number") { db in
            try db.alter(table: "tickets") { t in
                t.add(column: "rmaNumber", .text)
            }
            try db.create(
                index: "idx_tickets_rma_number",
                on: "tickets",
                columns: ["rmaNumber"]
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
                    rmaNumber,
                    content='tickets',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                CREATE TRIGGER tickets_ai AFTER INSERT ON tickets BEGIN
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName, rmaNumber)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail, new.serialNumber, new.partNumber, new.customerName, new.rmaNumber);
                END;
                CREATE TRIGGER tickets_ad AFTER DELETE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName, rmaNumber)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail, old.serialNumber, old.partNumber, old.customerName, old.rmaNumber);
                END;
                CREATE TRIGGER tickets_au AFTER UPDATE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName, rmaNumber)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail, old.serialNumber, old.partNumber, old.customerName, old.rmaNumber);
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail, serialNumber, partNumber, customerName, rmaNumber)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail, new.serialNumber, new.partNumber, new.customerName, new.rmaNumber);
                END;
                INSERT INTO tickets_fts(tickets_fts) VALUES('rebuild');
                """)
        }
    }
}
