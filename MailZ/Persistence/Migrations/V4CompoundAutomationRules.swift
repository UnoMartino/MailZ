import Foundation
import GRDB

nonisolated enum V4CompoundAutomationRules {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v4_compound_automation_rules") { db in
            try db.alter(table: "automation_rules") { t in
                t.add(column: "matchMode", .text).notNull().defaults(to: "all")
                t.add(column: "conditionsJson", .text)
            }
        }
    }
}
