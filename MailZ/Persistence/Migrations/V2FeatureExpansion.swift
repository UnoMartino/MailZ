import Foundation
import GRDB

nonisolated enum V2FeatureExpansion {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v2_feature_expansion") { db in
            try db.alter(table: "threads") { t in
                t.add(column: "suppressAutoTicket", .boolean).notNull().defaults(to: false)
            }

            try db.alter(table: "tickets") { t in
                t.add(column: "slaThresholdMinutes", .integer)
            }

            try db.create(table: "contacts") { t in
                t.primaryKey("id", .text).notNull()
                t.column("firstName", .text).notNull()
                t.column("lastName", .text).notNull()
                t.column("displayName", .text).notNull()
                t.column("email", .text).notNull()
                t.column("company", .text).notNull()
                t.column("phone", .text).notNull()
                t.column("notes", .text).notNull()
                t.column("isVIP", .boolean).notNull().defaults(to: false)
                t.column("autoCollected", .boolean).notNull().defaults(to: false)
                t.column("lastContactedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.execute(sql: "CREATE UNIQUE INDEX idx_contacts_email_nocase ON contacts (LOWER(email));")

            try db.create(table: "labels") { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("colorHex", .text).notNull()
                t.column("symbolName", .text).notNull()
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "thread_labels") { t in
                t.column("threadId", .text).notNull().references("threads", onDelete: .cascade)
                t.column("labelId", .text).notNull().references("labels", onDelete: .cascade)
                t.primaryKey(["threadId", "labelId"])
            }
            try db.create(index: "idx_thread_labels_label", on: "thread_labels", columns: ["labelId"])

            try db.create(table: "drafts") { t in
                t.primaryKey("id", .text).notNull()
                t.column("accountId", .text).references("accounts", onDelete: .setNull)
                t.column("mode", .text).notNull()
                t.column("threadId", .text).references("threads", onDelete: .setNull)
                t.column("referenceMessageId", .text)
                t.column("ticketId", .text).references("tickets", onDelete: .setNull)
                t.column("toJson", .text).notNull()
                t.column("ccJson", .text).notNull()
                t.column("bccJson", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("bodyHTML", .text).notNull()
                t.column("signatureId", .text)
                t.column("nextTicketStatus", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "automation_rules") { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("isEnabled", .boolean).notNull().defaults(to: true)
                t.column("priorityOrder", .integer).notNull().defaults(to: 0)
                t.column("matchField", .text).notNull()
                t.column("matchOperator", .text).notNull()
                t.column("matchValue", .text).notNull()
                t.column("actionCreateTicket", .boolean).notNull().defaults(to: false)
                t.column("actionSetPriority", .text)
                t.column("actionAssignLabelId", .text).references("labels", onDelete: .setNull)
                t.column("actionMoveToFolderRole", .text)
                t.column("actionMarkRead", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
            }
        }
    }
}
