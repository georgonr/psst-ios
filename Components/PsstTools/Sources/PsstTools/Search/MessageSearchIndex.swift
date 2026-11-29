// PSST (L2-D): the on-device full-text index — SQLite FTS5 (system libsqlite3), stored only on this phone in
// Application Support/psst-tools (complete Data Protection = encrypted by iOS while the phone is locked, excluded
// from backups). It only knows messages this phone downloaded and decrypted: they are added from the timeline items
// the app builds (new messages and loaded history, optionally a background backfill of recent history). Edits
// replace the text (same event ID), redactions remove the row.
//
// Normalisation: the indexed column holds the text folded to lower case without diacritics (TextNormalizer.fold)
// and the tokenizer is `unicode61 remove_diacritics 2`, so "cakam" finds "čakám" and "Ľubo" finds "lubo".
import Foundation
import SQLite3

public protocol MessageSearching: AnyObject, Sendable {
    func search(_ query: String, filter: SearchFilter, limit: Int, offset: Int) -> [SearchHit]
    func rooms() -> [(id: String, name: String)]
    func senders(roomID: String?) -> [(id: String, name: String)]
    func count() -> Int
    func wipe()
}

public final class MessageSearchIndex: MessageSearching, @unchecked Sendable {
    public enum IndexError: Error {
        case open(String)
        case sql(String)
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    public let url: URL?

    /// `url` nil = in memory (tests, gallery).
    public init(url: URL?) throws {
        self.url = url
        let path = url?.path ?? ":memory:"
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            db = nil
            throw IndexError.open(message)
        }
        try execute("""
        PRAGMA journal_mode = DELETE;
        CREATE TABLE IF NOT EXISTS messages (
            id INTEGER PRIMARY KEY,
            event_id TEXT NOT NULL UNIQUE,
            room_id TEXT NOT NULL,
            room_name TEXT NOT NULL,
            sender_id TEXT NOT NULL,
            sender_name TEXT NOT NULL,
            ts INTEGER NOT NULL,
            kind TEXT NOT NULL,
            body TEXT NOT NULL,
            has_link INTEGER NOT NULL,
            norm TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS messages_room ON messages(room_id, ts);
        CREATE INDEX IF NOT EXISTS messages_sender ON messages(sender_id);
        CREATE INDEX IF NOT EXISTS messages_ts ON messages(ts);
        CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(norm, content='messages', content_rowid='id',
            tokenize='unicode61 remove_diacritics 2');
        CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
            INSERT INTO messages_fts(rowid, norm) VALUES (new.id, new.norm);
        END;
        CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
            INSERT INTO messages_fts(messages_fts, rowid, norm) VALUES ('delete', old.id, old.norm);
        END;
        CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE ON messages BEGIN
            INSERT INTO messages_fts(messages_fts, rowid, norm) VALUES ('delete', old.id, old.norm);
            INSERT INTO messages_fts(rowid, norm) VALUES (new.id, new.norm);
        END;
        """)
        if let url { ProtectedStorage.protect(url) }
    }

    deinit {
        sqlite3_close(db)
    }

    /// The index file of an account: Application Support/psst-tools/search-<hash>.sqlite.
    public static func appIndexURL(accountID: String) throws -> URL {
        try ProtectedStorage.directory().appendingPathComponent("search-\(ProtectedStorage.accountFileStem(accountID)).sqlite")
    }

    // MARK: - Writing

    public func upsert(_ messages: [IndexedMessage]) {
        guard !messages.isEmpty else { return }
        lock.withLock {
            _ = try? executeLocked("BEGIN")
            let sql = """
            INSERT INTO messages (event_id, room_id, room_name, sender_id, sender_name, ts, kind, body, has_link, norm)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(event_id) DO UPDATE SET room_id = excluded.room_id, room_name = excluded.room_name,
                sender_id = excluded.sender_id, sender_name = excluded.sender_name, ts = excluded.ts, kind = excluded.kind,
                body = excluded.body, has_link = excluded.has_link, norm = excluded.norm
            WHERE messages.norm != excluded.norm OR messages.room_name != excluded.room_name
                OR messages.sender_name != excluded.sender_name OR messages.kind != excluded.kind
            """
            if let statement = prepare(sql) {
                for message in messages {
                    let norm = TextNormalizer.fold(message.body)
                    bind(statement, [message.eventID, message.roomID, message.roomName, message.senderID, message.senderName,
                                     Int64(message.timestamp.timeIntervalSince1970 * 1000), message.kind.rawValue, message.body,
                                     Int64(message.hasLink ? 1 : 0), norm])
                    sqlite3_step(statement)
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                }
                sqlite3_finalize(statement)
            }
            _ = try? executeLocked("COMMIT")
        }
    }

    public func remove(eventIDs: [String]) {
        guard !eventIDs.isEmpty else { return }
        lock.withLock {
            guard let statement = prepare("DELETE FROM messages WHERE event_id = ?") else { return }
            for eventID in eventIDs {
                bind(statement, [eventID])
                sqlite3_step(statement)
                sqlite3_reset(statement)
            }
            sqlite3_finalize(statement)
        }
    }

    public func removeRoom(_ roomID: String) {
        lock.withLock {
            guard let statement = prepare("DELETE FROM messages WHERE room_id = ?") else { return }
            bind(statement, [roomID])
            sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
    }

    /// PSST (L2-E): removes a room's messages up to and including `timestampMilliseconds` (origin_server_ts) —
    /// "Clear history" in that chat.
    public func removeRoom(_ roomID: String, upTo timestampMilliseconds: UInt64) {
        lock.withLock {
            guard let statement = prepare("DELETE FROM messages WHERE room_id = ? AND ts <= ?") else { return }
            bind(statement, [roomID, Int64(clamping: timestampMilliseconds)])
            sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
    }

    public func wipe() {
        lock.withLock {
            _ = try? executeLocked("DELETE FROM messages; INSERT INTO messages_fts(messages_fts) VALUES ('rebuild'); VACUUM;")
        }
    }

    // MARK: - Reading

    public func search(_ query: String, filter: SearchFilter, limit: Int = 50, offset: Int = 0) -> [SearchHit] {
        let match = TextNormalizer.matchExpression(query)
        // Without words only a filtered listing makes sense ("all photos in this chat").
        guard match != nil || !filter.isEmpty else { return [] }
        var conditions: [String] = []
        var values: [Any] = []
        var sql = "SELECT m.event_id, m.room_id, m.room_name, m.sender_id, m.sender_name, m.ts, m.kind, m.body FROM messages m"
        if let match {
            sql += " JOIN messages_fts f ON f.rowid = m.id"
            conditions.append("messages_fts MATCH ?")
            values.append(match)
        }
        if let roomID = filter.roomID {
            conditions.append("m.room_id = ?")
            values.append(roomID)
        }
        if let senderID = filter.senderID {
            conditions.append("m.sender_id = ?")
            values.append(senderID)
        }
        if let kinds = filter.category.kinds {
            conditions.append("m.kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))")
            values += kinds.map(\.rawValue)
        }
        if filter.category == .links {
            conditions.append("m.has_link = 1")
        }
        if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
        sql += " ORDER BY m.ts DESC LIMIT ? OFFSET ?"
        values += [Int64(limit), Int64(offset)]

        return lock.withLock {
            guard let statement = prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            bind(statement, values)
            var hits: [SearchHit] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let message = IndexedMessage(eventID: text(statement, 0), roomID: text(statement, 1), roomName: text(statement, 2),
                                             senderID: text(statement, 3), senderName: text(statement, 4),
                                             timestamp: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 5)) / 1000),
                                             kind: IndexedMessageKind(rawValue: text(statement, 6)) ?? .text,
                                             body: text(statement, 7))
                hits.append(SearchHit(message: message, snippet: TextNormalizer.snippet(message.body, query: query)))
            }
            return hits
        }
    }

    public func rooms() -> [(id: String, name: String)] {
        rows("SELECT room_id, room_name FROM messages GROUP BY room_id ORDER BY MAX(ts) DESC", [])
    }

    public func senders(roomID: String?) -> [(id: String, name: String)] {
        if let roomID {
            return rows("SELECT sender_id, sender_name FROM messages WHERE room_id = ? GROUP BY sender_id ORDER BY sender_name COLLATE NOCASE", [roomID])
        }
        return rows("SELECT sender_id, sender_name FROM messages GROUP BY sender_id ORDER BY sender_name COLLATE NOCASE", [])
    }

    public func count() -> Int {
        lock.withLock {
            guard let statement = prepare("SELECT COUNT(*) FROM messages") else { return 0 }
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
        }
    }

    public func contains(eventID: String) -> Bool {
        lock.withLock {
            guard let statement = prepare("SELECT 1 FROM messages WHERE event_id = ?") else { return false }
            defer { sqlite3_finalize(statement) }
            bind(statement, [eventID])
            return sqlite3_step(statement) == SQLITE_ROW
        }
    }

    // MARK: - SQLite helpers

    private func rows(_ sql: String, _ values: [Any]) -> [(id: String, name: String)] {
        lock.withLock {
            guard let statement = prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            bind(statement, values)
            var result: [(String, String)] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append((text(statement, 0), text(statement, 1)))
            }
            return result
        }
    }

    private func execute(_ sql: String) throws {
        try lock.withLock { try executeLocked(sql) }
    }

    private func executeLocked(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "sql error"
            sqlite3_free(error)
            throw IndexError.sql(message)
        }
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        return statement
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bind(_ statement: OpaquePointer, _ values: [Any]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let string as String: sqlite3_bind_text(statement, index, string, -1, Self.transient)
            case let number as Int64: sqlite3_bind_int64(statement, index, number)
            case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
            default: sqlite3_bind_null(statement, index)
            }
        }
    }

    private func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}
