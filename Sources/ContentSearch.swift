import Foundation
import SQLite3

enum ContentSearch {
    struct Hit {
        let snippet: String
        let warning: String
    }
    enum Error: Swift.Error, LocalizedError {
        case missing
        case cancelled
        case database(String)
        var errorDescription: String? {
            switch self {
            case .missing:
                return "正文索引不存在，请刷新索引"
            case .cancelled:
                return "搜索已取消"
            case .database(let message):
                return "正文索引读取失败：\(message)"
            }
        }
    }
    private static func hasReadyFTS(_ db: OpaquePointer) -> Bool {
        var check: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT v FROM meta WHERE k='fts5_ready'", -1, &check, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(check) }
        guard sqlite3_step(check) == SQLITE_ROW, let cstr = sqlite3_column_text(check, 0) else { return false }
        return String(cString: cstr) == "1"
    }
    static func search(database: URL, allowedSources: [String: String], terms: [String], excludedTerms: [String] = [], isCancelled: () -> Bool) throws -> [String: Hit] {
        guard FileManager.default.fileExists(atPath: database.path) else { throw Error.missing }
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            if let db = db { sqlite3_close(db) }
            throw Error.database(message)
        }
        defer { sqlite3_close(db) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Error.database(String(cString: sqlite3_errmsg(db))) }
        }
        try run("BEGIN")
        defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        let needles = terms.filter { !$0.isEmpty }.map { (text: $0, uncased: $0.lowercased() == $0.uppercased()) }
        let excludedNeedles = excludedTerms.filter { !$0.isEmpty }.map { (text: $0, uncased: $0.lowercased() == $0.uppercased()) }
        let locale = Locale(identifier: "en_US_POSIX")
        let needsFold = needles.contains { !$0.uncased }
        let foldedNeedles = needles.map { $0.text.folding(options: .caseInsensitive, locale: locale) }
        guard !needles.isEmpty else { return [:] }
        var stmt: OpaquePointer?
        let ftsTerms = needles.map(\.text).filter { $0.count >= 3 }
        if !ftsTerms.isEmpty && hasReadyFTS(db) {
            let ftsQuery = ftsTerms.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: " AND ")
            let sql = "SELECT d.path, d.text, d.warning, d.source_id FROM docs d JOIN docs_fts f ON d.rowid = f.rowid WHERE COALESCE(d.error,'')='' AND f.text MATCH ?"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, ftsQuery, -1, transient)
            } else {
                stmt = nil
            }
        }
        if stmt == nil {
            guard sqlite3_prepare_v2(db, "SELECT path,text,warning,source_id FROM docs WHERE COALESCE(error,'')=''", -1, &stmt, nil) == SQLITE_OK else {
                throw Error.database(String(cString: sqlite3_errmsg(db)))
            }
        }
        defer { sqlite3_finalize(stmt) }
        var hits = [String: Hit]()
        while true {
            if isCancelled() { throw Error.cancelled }
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Error.database(String(cString: sqlite3_errmsg(db))) }
            guard let p = sqlite3_column_text(stmt, 0) else { continue }
            let path = String(cString: p)
            guard let expected = allowedSources[path], let source = sqlite3_column_text(stmt, 3), expected == String(cString: source), let t = sqlite3_column_text(stmt, 1) else { continue }
            let body = String(cString: t)
            if needsFold {
                let folded = body.folding(options: .caseInsensitive, locale: locale)
                guard foldedNeedles.allSatisfy({ folded.range(of: $0, options: .literal) != nil }) else { continue }
            }
            var first: Range<String.Index>?
            var matched = true
            for (term, uncased) in needles {
                guard let range = body.range(of: term, options: uncased ? [.literal] : [.caseInsensitive, .literal], locale: locale) else {
                    matched = false
                    break
                }
                if first == nil { first = range }
            }
            guard matched, let range = first else { continue }
            if !excludedNeedles.isEmpty {
                let isExcluded = excludedNeedles.contains { term, uncased in
                    body.range(of: term, options: uncased ? [.literal] : [.caseInsensitive, .literal], locale: locale) != nil
                }
                if isExcluded { continue }
            }
            let start = body.index(range.lowerBound, offsetBy: -22, limitedBy: body.startIndex) ?? body.startIndex
            let end = body.index(range.upperBound, offsetBy: 90, limitedBy: body.endIndex) ?? body.endIndex
            let snippet = String(body[start..<end])
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let warning = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            hits[path] = Hit(snippet: snippet, warning: warning)
        }
        return hits
    }
}
