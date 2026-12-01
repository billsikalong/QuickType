import Foundation
import SQLite3

final class FrequencyStore {
    private var db: OpaquePointer?
    init(path: String) {
        guard sqlite3_open(path, &db) == SQLITE_OK else { return }
        sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS uses(code TEXT, word TEXT, n INTEGER NOT NULL, PRIMARY KEY(code, word))", nil, nil, nil)
    }
    deinit { sqlite3_close(db) }

    private func query(_ sql: String, values: [String], run: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        run(statement)
    }

    func record(_ word: String, code: String) {
        query("INSERT INTO uses VALUES(?,?,1) ON CONFLICT(code,word) DO UPDATE SET n=n+1", values: [code, word]) {
            sqlite3_step($0)
        }
    }

    func counts(_ code: String) -> [String: Int] {
        var result = [String: Int]()
        query("SELECT word,n FROM uses WHERE code=?", values: [code]) { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                result[String(cString: sqlite3_column_text(stmt, 0))] = Int(sqlite3_column_int64(stmt, 1))
            }
        }
        return result
    }
}

struct Simplex {
    private static let traditionalToSimplified = StringTransform(rawValue: "Traditional-Simplified")

    static func simplified(_ word: String) -> String {
        word.applyingTransform(traditionalToSimplified, reverse: false) ?? word
    }

    let table: [String: [String]]
    let associations: [String: [String]]
    let memory: FrequencyStore
    private(set) var code = ""
    private(set) var context = ""

    var candidates: [String] {
        if !code.isEmpty {
            let counts = memory.counts(code)
            return (table[code] ?? []).sorted { counts[$0, default: 0] > counts[$1, default: 0] }
        }
        var result = [String]()
        var seen = Set<String>()
        for start in context.indices {
            let prefix = String(context[start...])
            for next in associations[prefix] ?? [] where seen.insert(next).inserted {
                result.append(next)
            }
        }
        return result
    }
    mutating func type(_ key: Character) {
        if code.count < 2, key.isASCII, key.isLowercase { code.append(key) }
    }
    mutating func choose(_ word: String) {
        if !code.isEmpty { memory.record(word, code: code) }
        code = ""
        context = String((context + word).suffix(12))
    }
    mutating func erase() -> Bool {
        guard !code.isEmpty else { reset(); return false }
        code.removeLast()
        return true
    }
    mutating func reset() { code = ""; context = "" }
}
