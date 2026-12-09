import Foundation
import GRDB

nonisolated enum DatabaseProfile: String, Codable, Sendable, Equatable {
    case production
    case demo

    var databaseFilename: String {
        switch self {
        case .production: return "mailz.sqlite"
        case .demo: return "mailz-demo.sqlite"
        }
    }

    var attachmentsFolderName: String {
        switch self {
        case .production: return "Attachments"
        case .demo: return "Attachments-Demo"
        }
    }
}

nonisolated final class DatabaseManager: Sendable {
    let profile: DatabaseProfile
    let dbWriter: any DatabaseWriter
    let databaseURL: URL?

    init(profile: DatabaseProfile = .production) throws {
        self.profile = profile
        let dbURL = try Self.databaseURL(for: profile)
        self.databaseURL = dbURL

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL;")
            try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            try db.execute(sql: "PRAGMA cache_size = -32000;")
            try db.execute(sql: "PRAGMA temp_store = MEMORY;")
            try db.execute(sql: "PRAGMA mmap_size = 268435456;")
            try db.execute(sql: "PRAGMA busy_timeout = 5000;")
        }

        let pool = try DatabasePool(path: dbURL.path, configuration: config)
        self.dbWriter = pool
        try Self.migrate(pool)
    }

    init(inMemory: Bool) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        self.profile = .demo
        self.databaseURL = nil
        self.dbWriter = queue
        try Self.migrate(queue)
    }

    func close() {
        if let pool = dbWriter as? DatabasePool {
            try? pool.close()
        } else if let queue = dbWriter as? DatabaseQueue {
            try? queue.close()
        }
    }

    static func databaseURL(for profile: DatabaseProfile) throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = appSupport.appendingPathComponent("MailZ", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(profile.databaseFilename, isDirectory: false)
    }

    static func deleteDemoDatabaseFiles() {
        guard let baseURL = try? databaseURL(for: .demo) else { return }
        let paths = [
            baseURL.path,
            baseURL.path + "-wal",
            baseURL.path + "-shm"
        ]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private static func migrate(_ writer: any DatabaseWriter) throws {
        var migrator = DatabaseMigrator()
        V1InitialSchema.register(in: &migrator)
        V2FeatureExpansion.register(in: &migrator)
        V3ScalePerformance.register(in: &migrator)
        V4CompoundAutomationRules.register(in: &migrator)
        V5SavedFiltersAndLinkedThreads.register(in: &migrator)
        V6CustomFieldsAndAttachmentFTS.register(in: &migrator)
        V7TicketRMANumber.register(in: &migrator)
        try migrator.migrate(writer)
    }

    func read<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await dbWriter.read(block)
    }

    func write<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await dbWriter.write(block)
    }
}
