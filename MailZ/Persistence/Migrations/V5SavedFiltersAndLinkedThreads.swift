import Foundation
import GRDB

nonisolated enum V5SavedFiltersAndLinkedThreads {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v5_saved_filters_and_linked_threads") { db in
            try db.create(table: "saved_filters") { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("iconName", .text).notNull()
                t.column("colorHex", .text).notNull()
                t.column("matchMode", .text).notNull()
                t.column("conditionsJson", .text).notNull()
                t.column("sortField", .text).notNull()
                t.column("sortAscending", .boolean).notNull()
                t.column("sortOrder", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "ticket_linked_threads") { t in
                t.primaryKey("id", .text).notNull()
                t.column("ticketId", .text).notNull().references("tickets", onDelete: .cascade)
                t.column("threadId", .text).notNull().references("threads", onDelete: .cascade)
                t.column("label", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_ticket_linked_threads_unique",
                on: "ticket_linked_threads",
                columns: ["ticketId", "threadId"],
                unique: true
            )
            try db.create(
                index: "idx_ticket_linked_threads_thread",
                on: "ticket_linked_threads",
                columns: ["threadId"]
            )
        }
    }
}
