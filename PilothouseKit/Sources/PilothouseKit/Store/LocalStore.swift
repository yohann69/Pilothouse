import Foundation
import GRDB

/// On-disk cache that lets the app show the last known state instantly at launch,
/// then refresh in the background. Values are stored as encoded JSON blobs keyed by
/// (service instance, resource key). Also queues offline actions to replay later.
public final class LocalStore: Sendable {
    public static let schemaVersion = 1
    private let db: DatabaseQueue

    /// - Parameter url: database file; `nil` creates an in-memory store (tests).
    public init(url: URL?) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var config = Configuration()
            config.label = "Pilothouse.LocalStore"
            db = try DatabaseQueue(path: url.path, configuration: config)
        } else {
            db = try DatabaseQueue()
        }
        try migrator.migrate(db)
    }

    private var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "cache") { t in
                t.column("service", .text).notNull()
                t.column("key", .text).notNull()
                t.column("data", .blob).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.primaryKey(["service", "key"])
            }
            try db.create(table: "pendingAction") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("service", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("payload", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "preference") { t in
                t.primaryKey("key", .text)
                t.column("data", .blob).notNull()
            }
        }
        return m
    }

    // MARK: Cache

    public func save<T: Encodable>(_ value: T, service: UUID, key: String) {
        guard let data = try? JSONCoding.encoder.encode(value) else { return }
        try? db.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO cache(service, key, data, updatedAt) VALUES (?, ?, ?, ?)",
                           arguments: [service.uuidString, key, data, Date()])
        }
    }

    public func load<T: Decodable>(_ type: T.Type, service: UUID, key: String) -> (value: T, updatedAt: Date)? {
        guard let row = try? db.read({ db in
            try Row.fetchOne(db, sql: "SELECT data, updatedAt FROM cache WHERE service = ? AND key = ?", arguments: [service.uuidString, key])
        }) else { return nil }
        let data: Data = row["data"]
        let date: Date = row["updatedAt"]
        guard let v = try? JSONCoding.decoder.decode(T.self, from: data) else { return nil }
        return (v, date)
    }

    public func purge(service: UUID) {
        try? db.write { db in
            try db.execute(sql: "DELETE FROM cache WHERE service = ?", arguments: [service.uuidString])
            try db.execute(sql: "DELETE FROM pendingAction WHERE service = ?", arguments: [service.uuidString])
        }
    }

    public func cacheSize() -> Int {
        (try? db.read { db in try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(LENGTH(data)), 0) FROM cache") ?? 0 }) ?? 0
    }

    public func clearCache() { try? db.write { db in try db.execute(sql: "DELETE FROM cache") } }

    // MARK: Pending actions (offline queue)

    public struct PendingAction: Sendable, Hashable, Identifiable {
        public let id: Int64
        public let service: UUID
        public let kind: String
        public let payload: Data
        public let createdAt: Date
        public let attempts: Int
    }

    public func enqueue(service: UUID, kind: String, payload: Data) {
        try? db.write { db in
            try db.execute(sql: "INSERT INTO pendingAction(service, kind, payload, createdAt) VALUES (?, ?, ?, ?)",
                           arguments: [service.uuidString, kind, payload, Date()])
        }
    }

    public func pending() -> [PendingAction] {
        (try? db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM pendingAction ORDER BY id").compactMap { r -> PendingAction? in
                guard let s = UUID(uuidString: r["service"]) else { return nil }
                return PendingAction(id: r["id"], service: s, kind: r["kind"], payload: r["payload"], createdAt: r["createdAt"], attempts: r["attempts"])
            }
        }) ?? []
    }

    public func complete(_ id: Int64) { try? db.write { db in try db.execute(sql: "DELETE FROM pendingAction WHERE id = ?", arguments: [id]) } }
    public func failed(_ id: Int64) { try? db.write { db in try db.execute(sql: "UPDATE pendingAction SET attempts = attempts + 1 WHERE id = ?", arguments: [id]) } }

    // MARK: Preferences (structured settings that outgrow UserDefaults, e.g. per-show language rules)

    public func setPreference<T: Encodable>(_ value: T, for key: String) {
        guard let data = try? JSONCoding.encoder.encode(value) else { return }
        try? db.write { db in try db.execute(sql: "INSERT OR REPLACE INTO preference(key, data) VALUES (?, ?)", arguments: [key, data]) }
    }

    public func preference<T: Decodable>(_ type: T.Type, for key: String) -> T? {
        guard let data = try? db.read({ db in try Data.fetchOne(db, sql: "SELECT data FROM preference WHERE key = ?", arguments: [key]) }) else { return nil }
        return try? JSONCoding.decoder.decode(T.self, from: data)
    }
}
