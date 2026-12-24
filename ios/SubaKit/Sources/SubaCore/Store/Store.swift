import Foundation
import GRDB

/// The database of the app: a copy of the server, and what the server does not have yet. Every screen reads it, and only it.
///
/// - `Store+Changes`: what comes from the server.
/// - `Store+Outbox`: what the user does.
/// - `Store+Reading`: what the screens show.
public final class Store: Sendable {
    let database: any DatabaseWriter

    /// In this folder, which is left out of the backups: everything is on the server.
    public init(folder: URL) throws {
        var folder = folder, values = URLResourceValues()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let path = folder.appending(path: "suba.db").path(percentEncoded: false)
        do {
            database = try Self.open(path)
        } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) }
            database = try Self.open(path)
        }
    }

    /// In memory, for the tests and the trials.
    public init() throws {
        database = try DatabaseQueue(configuration: Self.configuration)
        try database.write(Self.prepare)
    }

    private static func open(_ path: String) throws -> DatabasePool {
        let database = try DatabasePool(path: path, configuration: configuration)
        try database.write(prepare)
        return database
    }

    @Sendable private static func prepare(_ db: Database) throws {
        try Schema.prepare(db)
        try adoptOrphans(db)
    }

    private static var configuration: Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")  // what is deleted is erased
        }
        return configuration
    }

    /// Nothing can be read or written any more.
    func close() {
        try? database.close()
    }

    /// The journal still holds the text of what was deleted, until this. It waits for those who read: they would make it fail.
    func emptyJournal() throws {
        _ = try database.barrierWriteWithoutTransaction { db in try db.checkpoint(.truncate) }
    }
}

typealias JSONObject = [String: Any]

extension JSONSerialization {
    static func object(_ data: Data) throws -> JSONObject {
        guard let object = try jsonObject(with: data) as? JSONObject else { throw CocoaError(.propertyListReadCorrupt) }
        return object
    }

    static func text(_ object: JSONObject) throws -> String {
        String(decoding: try data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}
