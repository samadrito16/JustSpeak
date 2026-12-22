import Foundation
import GRDB

/// SQLite storage for dictation history and the user dictionary, built on GRDB.
/// Context text (selected/surrounding text) is never stored here; API keys live in the Keychain.
public final class AppDatabase: @unchecked Sendable {
    private let dbQueue: DatabaseQueue

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.dbQueue = try DatabaseQueue(path: url.path)
        try Self.migrator.migrate(dbQueue)
    }

    /// In-memory database for tests.
    public init(inMemory: Bool) throws {
        _ = inMemory
        self.dbQueue = try DatabaseQueue(named: nil)
        try Self.migrator.migrate(dbQueue)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS history (
                    id TEXT PRIMARY KEY NOT NULL,
                    createdAt DOUBLE NOT NULL,
                    kind TEXT NOT NULL,
                    rawTranscript TEXT NOT NULL,
                    finalText TEXT NOT NULL,
                    engine TEXT NOT NULL,
                    language TEXT NOT NULL,
                    languageMode TEXT NOT NULL,
                    appName TEXT,
                    bundleID TEXT,
                    tone TEXT,
                    outcome TEXT NOT NULL,
                    insertionMethod TEXT,
                    commandName TEXT,
                    audioPath TEXT,
                    durationMs DOUBLE,
                    timingsJSON TEXT,
                    usedAICleanup INTEGER NOT NULL DEFAULT 0,
                    cleanupSkippedReason TEXT,
                    guardrailRejected INTEGER NOT NULL DEFAULT 0,
                    errorMessage TEXT
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS history_createdAt ON history(createdAt DESC)")
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS dictionary (
                    id TEXT PRIMARY KEY NOT NULL,
                    source TEXT NOT NULL,
                    replacement TEXT NOT NULL,
                    enabled INTEGER NOT NULL DEFAULT 1,
                    createdAt DOUBLE NOT NULL,
                    updatedAt DOUBLE NOT NULL
                )
                """)
        }
        return migrator
    }

    // MARK: History

    public func saveHistory(_ record: HistoryRecord) throws {
        try dbQueue.write { db in
            let arguments: [String: (any DatabaseValueConvertible)?] = [
                "id": record.id,
                "createdAt": record.createdAt.timeIntervalSince1970,
                "kind": record.kind.rawValue,
                "rawTranscript": record.rawTranscript,
                "finalText": record.finalText,
                "engine": record.engine,
                "language": record.language,
                "languageMode": record.languageMode,
                "appName": record.appName,
                "bundleID": record.bundleID,
                "tone": record.tone,
                "outcome": record.outcome.rawValue,
                "insertionMethod": record.insertionMethod,
                "commandName": record.commandName,
                "audioPath": record.audioPath,
                "durationMs": record.durationMs,
                "timingsJSON": record.timingsJSON,
                "usedAICleanup": record.usedAICleanup,
                "cleanupSkippedReason": record.cleanupSkippedReason,
                "guardrailRejected": record.guardrailRejected,
                "errorMessage": record.errorMessage,
            ]
            try db.execute(sql: """
                INSERT OR REPLACE INTO history (
                    id, createdAt, kind, rawTranscript, finalText, engine, language, languageMode,
                    appName, bundleID, tone, outcome, insertionMethod, commandName, audioPath,
                    durationMs, timingsJSON, usedAICleanup, cleanupSkippedReason, guardrailRejected, errorMessage
                ) VALUES (
                    :id, :createdAt, :kind, :rawTranscript, :finalText, :engine, :language, :languageMode,
                    :appName, :bundleID, :tone, :outcome, :insertionMethod, :commandName, :audioPath,
                    :durationMs, :timingsJSON, :usedAICleanup, :cleanupSkippedReason, :guardrailRejected, :errorMessage
                )
                """, arguments: StatementArguments(arguments))
        }
    }

    public func fetchHistory(limit: Int = 300, search: String? = nil) throws -> [HistoryRecord] {
        try dbQueue.read { db in
            let query = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rows: [Row]
            if query.isEmpty {
                rows = try Row.fetchAll(db, sql: "SELECT * FROM history ORDER BY createdAt DESC LIMIT ?", arguments: [max(1, limit)])
            } else {
                let pattern = "%\(query)%"
                rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM history
                        WHERE rawTranscript LIKE ? OR finalText LIKE ? OR COALESCE(appName, '') LIKE ? OR COALESCE(commandName, '') LIKE ?
                        ORDER BY createdAt DESC LIMIT ?
                        """,
                    arguments: [pattern, pattern, pattern, pattern, max(1, limit)]
                )
            }
            return rows.compactMap(Self.decodeHistory)
        }
    }

    public func historyRecord(id: String) throws -> HistoryRecord? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM history WHERE id = ?", arguments: [id]) else {
                return nil
            }
            return Self.decodeHistory(row)
        }
    }

    public func historyCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM history") ?? 0
        }
    }

    /// Deletes one record and returns its audio path so the caller can remove the file.
    @discardableResult
    public func deleteHistory(id: String) throws -> String? {
        try dbQueue.write { db in
            let audioPath = try String.fetchOne(db, sql: "SELECT audioPath FROM history WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM history WHERE id = ?", arguments: [id])
            return audioPath
        }
    }

    /// Deletes all history rows (not the dictionary) and returns audio paths to clean up.
    public func clearHistory() throws -> [String] {
        try dbQueue.write { db in
            let paths = try String.fetchAll(db, sql: "SELECT audioPath FROM history WHERE audioPath IS NOT NULL")
            try db.execute(sql: "DELETE FROM history")
            return paths
        }
    }

    public func updateHistoryOutcome(
        id: String,
        outcome: HistoryOutcome,
        finalText: String? = nil,
        errorMessage: String? = nil,
        insertionMethod: String? = nil,
        usedAICleanup: Bool? = nil,
        cleanupSkippedReason: String? = nil,
        guardrailRejected: Bool? = nil,
        timingsJSON: String? = nil
    ) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE history SET
                        outcome = :outcome,
                        finalText = COALESCE(:finalText, finalText),
                        errorMessage = :errorMessage,
                        insertionMethod = COALESCE(:insertionMethod, insertionMethod),
                        usedAICleanup = COALESCE(:usedAICleanup, usedAICleanup),
                        cleanupSkippedReason = COALESCE(:cleanupSkippedReason, cleanupSkippedReason),
                        guardrailRejected = COALESCE(:guardrailRejected, guardrailRejected),
                        timingsJSON = COALESCE(:timingsJSON, timingsJSON)
                    WHERE id = :id
                    """,
                arguments: StatementArguments([
                    "id": id,
                    "outcome": outcome.rawValue,
                    "finalText": finalText,
                    "errorMessage": errorMessage,
                    "insertionMethod": insertionMethod,
                    "usedAICleanup": usedAICleanup,
                    "cleanupSkippedReason": cleanupSkippedReason,
                    "guardrailRejected": guardrailRejected,
                    "timingsJSON": timingsJSON,
                ])
            )
        }
    }

    private static func decodeHistory(_ row: Row) -> HistoryRecord? {
        guard let id: String = row["id"],
              let createdAt: Double = row["createdAt"],
              let rawTranscript: String = row["rawTranscript"],
              let finalText: String = row["finalText"] else {
            return nil
        }
        let kindRaw: String = row["kind"] ?? HistoryKind.dictation.rawValue
        let outcomeRaw: String = row["outcome"] ?? HistoryOutcome.failed.rawValue
        let usedAI: Bool = (row["usedAICleanup"] as Bool?) ?? false
        let guardrail: Bool = (row["guardrailRejected"] as Bool?) ?? false
        return HistoryRecord(
            id: id,
            createdAt: Date(timeIntervalSince1970: createdAt),
            kind: HistoryKind(rawValue: kindRaw) ?? .dictation,
            rawTranscript: rawTranscript,
            finalText: finalText,
            engine: row["engine"] ?? "",
            language: row["language"] ?? "",
            languageMode: row["languageMode"] ?? "",
            appName: row["appName"],
            bundleID: row["bundleID"],
            tone: row["tone"],
            outcome: HistoryOutcome(rawValue: outcomeRaw) ?? .failed,
            insertionMethod: row["insertionMethod"],
            commandName: row["commandName"],
            audioPath: row["audioPath"],
            durationMs: row["durationMs"],
            timingsJSON: row["timingsJSON"],
            usedAICleanup: usedAI,
            cleanupSkippedReason: row["cleanupSkippedReason"],
            guardrailRejected: guardrail,
            errorMessage: row["errorMessage"]
        )
    }

    // MARK: Dictionary

    public func fetchDictionary() throws -> [DictionaryEntry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM dictionary ORDER BY source COLLATE NOCASE ASC")
            return rows.compactMap(Self.decodeDictionary)
        }
    }

    public func saveDictionaryEntry(_ entry: DictionaryEntry) throws {
        try dbQueue.write { db in
            let arguments: [String: (any DatabaseValueConvertible)?] = [
                "id": entry.id,
                "source": entry.source,
                "replacement": entry.replacement,
                "enabled": entry.enabled,
                "createdAt": entry.createdAt.timeIntervalSince1970,
                "updatedAt": entry.updatedAt.timeIntervalSince1970,
            ]
            try db.execute(sql: """
                INSERT OR REPLACE INTO dictionary (id, source, replacement, enabled, createdAt, updatedAt)
                VALUES (:id, :source, :replacement, :enabled, :createdAt, :updatedAt)
                """, arguments: StatementArguments(arguments))
        }
    }

    public func deleteDictionaryEntry(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM dictionary WHERE id = ?", arguments: [id])
        }
    }

    public func setDictionaryEntryEnabled(id: String, enabled: Bool) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE dictionary SET enabled = ?, updatedAt = ? WHERE id = ?",
                arguments: [enabled, Date().timeIntervalSince1970, id]
            )
        }
    }

    private static func decodeDictionary(_ row: Row) -> DictionaryEntry? {
        guard let id: String = row["id"],
              let source: String = row["source"],
              let replacement: String = row["replacement"] else {
            return nil
        }
        let enabled: Bool = (row["enabled"] as Bool?) ?? true
        let created: Double = row["createdAt"] ?? 0
        let updated: Double = row["updatedAt"] ?? created
        return DictionaryEntry(
            id: id,
            source: source,
            replacement: replacement,
            enabled: enabled,
            createdAt: Date(timeIntervalSince1970: created),
            updatedAt: Date(timeIntervalSince1970: updated)
        )
    }
}
