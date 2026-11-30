import Foundation
import GRDB

nonisolated enum V3ScalePerformance {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v3_scale_performance") { db in
            try db.alter(table: "folders") { t in
                t.add(column: "lowestSyncedUID", .integer)
            }

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_threads_last_message ON threads(lastMessageAt DESC);
                CREATE INDEX IF NOT EXISTS idx_messages_folder_read_echo ON messages(folderId, isDeduplicatedEcho, isRead);
                CREATE INDEX IF NOT EXISTS idx_messages_flagged_echo_thread ON messages(isFlagged, isDeduplicatedEcho, threadId);
                CREATE INDEX IF NOT EXISTS idx_messages_thread_echo_date ON messages(threadId, isDeduplicatedEcho, date DESC);
                CREATE INDEX IF NOT EXISTS idx_tickets_updated ON tickets(updatedAt DESC);
                CREATE INDEX IF NOT EXISTS idx_tickets_priority_status ON tickets(priority, status);
                CREATE INDEX IF NOT EXISTS idx_contacts_vip_name ON contacts(isVIP DESC, displayName, email);
                CREATE INDEX IF NOT EXISTS idx_folders_role ON folders(role);
                """)

            try db.execute(sql: """
                CREATE VIRTUAL TABLE tickets_fts USING fts5(
                    displayCode,
                    subject,
                    requesterName,
                    requesterEmail,
                    content='tickets',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                CREATE TRIGGER tickets_ai AFTER INSERT ON tickets BEGIN
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail);
                END;
                CREATE TRIGGER tickets_ad AFTER DELETE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail);
                END;
                CREATE TRIGGER tickets_au AFTER UPDATE ON tickets BEGIN
                    INSERT INTO tickets_fts(tickets_fts, rowid, displayCode, subject, requesterName, requesterEmail)
                    VALUES ('delete', old.rowid, old.displayCode, old.subject, old.requesterName, old.requesterEmail);
                    INSERT INTO tickets_fts(rowid, displayCode, subject, requesterName, requesterEmail)
                    VALUES (new.rowid, new.displayCode, new.subject, new.requesterName, new.requesterEmail);
                END;
                INSERT INTO tickets_fts(tickets_fts) VALUES('rebuild');
                """)

            try db.execute(sql: """
                CREATE VIRTUAL TABLE contacts_fts USING fts5(
                    displayName,
                    firstName,
                    lastName,
                    email,
                    company,
                    notes,
                    content='contacts',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                CREATE TRIGGER contacts_ai AFTER INSERT ON contacts BEGIN
                    INSERT INTO contacts_fts(rowid, displayName, firstName, lastName, email, company, notes)
                    VALUES (new.rowid, new.displayName, new.firstName, new.lastName, new.email, new.company, new.notes);
                END;
                CREATE TRIGGER contacts_ad AFTER DELETE ON contacts BEGIN
                    INSERT INTO contacts_fts(contacts_fts, rowid, displayName, firstName, lastName, email, company, notes)
                    VALUES ('delete', old.rowid, old.displayName, old.firstName, old.lastName, old.email, old.company, old.notes);
                END;
                CREATE TRIGGER contacts_au AFTER UPDATE ON contacts BEGIN
                    INSERT INTO contacts_fts(contacts_fts, rowid, displayName, firstName, lastName, email, company, notes)
                    VALUES ('delete', old.rowid, old.displayName, old.firstName, old.lastName, old.email, old.company, old.notes);
                    INSERT INTO contacts_fts(rowid, displayName, firstName, lastName, email, company, notes)
                    VALUES (new.rowid, new.displayName, new.firstName, new.lastName, new.email, new.company, new.notes);
                END;
                INSERT INTO contacts_fts(contacts_fts) VALUES('rebuild');
                """)
        }
    }
}
