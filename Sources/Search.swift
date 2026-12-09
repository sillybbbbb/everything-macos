import Cocoa
import Quartz
import Darwin
import Carbon
import CoreServices

final class PinyinConverter {
    private var cache = [UInt32: (full: String, initial: Character)]()
    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }
    func convert(_ text: String) -> (full: String, initials: String) {
        var hasCJK = false
        for scalar in text.unicodeScalars where Self.isCJK(scalar) {
            hasCJK = true
            break
        }
        guard hasCJK else { return ("", "") }
        var full = ""
        var initials = ""
        for scalar in text.unicodeScalars {
            if Self.isCJK(scalar) {
                if let cached = cache[scalar.value] {
                    full.append(cached.full)
                    initials.append(cached.initial)
                } else {
                    let mutable = NSMutableString(string: String(scalar))
                    CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
                    CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
                    let py = (mutable as String).lowercased().filter { $0.isASCII && $0.isLetter }
                    if let first = py.first {
                        cache[scalar.value] = (py, first)
                        full.append(py)
                        initials.append(first)
                    }
                }
            } else if scalar.isASCII {
                let ch = Character(scalar)
                if ch.isLetter || ch.isNumber {
                    let lower = Character(ch.lowercased())
                    full.append(lower)
                    initials.append(lower)
                }
            }
        }
        return (full, initials)
    }
}

struct IndexedFileMetadata: Decodable {
    let directory: Bool?
    let modified: Double?
    let size: Double?
}

struct IndexedSourcePayload: Decodable {
    let id: String?
    let name: String?
    let root: String?
    let updated: String?
    let paths: [String]?
}

struct IndexFilePayload: Decodable {
    let updated: String?
    let metadata: [String: IndexedFileMetadata]?
    let sources: [IndexedSourcePayload]?
}

struct SearchEntry {
    let path: String
    let name: String
    let lowerName: String
    let parent: String
    let source: String
    let kind: SearchFileKind
    let modified: Double?
    let size: Double?
    var pinyinFull: String
    var pinyinInitials: String
    @inline(__always)
    private static func splitPath(_ path: String) -> (parent: String, name: String) {
        var end = path.endIndex
        while end > path.startIndex {
            let prev = path.index(before: end)
            if path[prev] == "/" && prev != path.startIndex {
                end = prev
            } else {
                break
            }
        }
        let trimmed = path[..<end]
        if let idx = trimmed.lastIndex(of: "/") {
            let nameStart = trimmed.index(after: idx)
            let name = String(trimmed[nameStart...])
            let parent = idx == trimmed.startIndex ? "/" : String(trimmed[..<idx])
            return (parent, name)
        }
        return ("", String(trimmed))
    }
    init(path: String, metadata: [String: Any], source: String, pinyin: PinyinConverter? = nil) {
        self.path = path
        let parts = Self.splitPath(path)
        name = parts.name
        lowerName = name.lowercased()
        parent = parts.parent
        self.source = source
        kind = SearchFileKind.classify(name: name, isDirectory: metadata["directory"] as? Bool == true)
        modified = (metadata["modified"] as? NSNumber)?.doubleValue
        size = (metadata["size"] as? NSNumber)?.doubleValue
        let py = (pinyin ?? PinyinConverter()).convert(name)
        pinyinFull = py.full
        pinyinInitials = py.initials
    }
    init(path: String, meta: IndexedFileMetadata?, source: String, pinyin: PinyinConverter? = nil) {
        self.path = path
        let parts = Self.splitPath(path)
        name = parts.name
        lowerName = name.lowercased()
        parent = parts.parent
        self.source = source
        kind = SearchFileKind.classify(name: name, isDirectory: meta?.directory == true)
        modified = meta?.modified
        size = meta?.size
        if let pinyin = pinyin {
            let py = pinyin.convert(name)
            pinyinFull = py.full
            pinyinInitials = py.initials
        } else {
            pinyinFull = ""
            pinyinInitials = ""
        }
    }
}

enum SearchFileKind: String, CaseIterable {
    case all, folder, word, spreadsheet, presentation, pdf, image, text, archive, audio, video, other
    var title: String {
        switch self {
        case .all: return "全部类型"
        case .folder: return "文件夹"
        case .word: return "Word / WPS 文字"
        case .spreadsheet: return "Excel / WPS 表格"
        case .presentation: return "PPT / WPS 演示"
        case .pdf: return "PDF"
        case .image: return "图片"
        case .text: return "文本"
        case .archive: return "压缩包"
        case .audio: return "音频"
        case .video: return "视频"
        case .other: return "其他文件"
        }
    }
    private static let extensions: [String: SearchFileKind] = {
        let groups: [(SearchFileKind, [String])] = [
            (.word, ["doc", "docx", "docm", "dot", "dotx", "dotm", "wps", "wpt", "rtf", "odt"]),
            (.spreadsheet, ["xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm", "et", "ett", "csv", "ods"]),
            (.presentation, ["ppt", "pptx", "pptm", "pps", "ppsx", "ppsm", "pot", "potx", "potm", "dps", "dpt", "odp", "key"]),
            (.pdf, ["pdf"]),
            (.image, ["jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "heic", "heif", "webp", "svg", "ico", "icns", "avif", "raw", "dng", "psd"]),
            (.text, ["txt", "md", "markdown", "log", "json", "xml", "yaml", "yml", "toml", "ini", "conf", "html", "htm", "srt"]),
            (.archive, ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"]),
            (.audio, ["mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "ogg", "opus", "wma"]),
            (.video, ["mp4", "mov", "m4v", "mkv", "avi", "wmv", "webm", "flv", "mpeg", "mpg", "ts"])
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { kind, suffixes in suffixes.map { ($0, kind) } })
    }()
    static func classify(name: String, isDirectory: Bool) -> SearchFileKind {
        if isDirectory { return .folder }
        return extensions[(name as NSString).pathExtension.lowercased()] ?? .other
    }
}

struct SearchQuery {
    let terms: [String]
    let pathTerms: [String]
    let excludedTerms: [String]
    let excludedPathTerms: [String]
    var isEmpty: Bool {
        terms.isEmpty && pathTerms.isEmpty && excludedTerms.isEmpty && excludedPathTerms.isEmpty
    }
    static func parse(_ raw: String) -> SearchQuery {
        var terms = [String]()
        var pathTerms = [String]()
        var excludedTerms = [String]()
        var excludedPathTerms = [String]()
        for token in raw.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            if token.hasPrefix("-") && token.count > 1 {
                let body = String(token.dropFirst())
                if body.lowercased().hasPrefix("path:") {
                    let value = String(body.dropFirst(5))
                    if !value.isEmpty { excludedPathTerms.append(value) }
                } else if body.contains("/") {
                    excludedPathTerms.append(body)
                } else {
                    excludedTerms.append(body)
                }
            } else if token.lowercased().hasPrefix("path:") {
                let value = String(token.dropFirst(5))
                if !value.isEmpty { pathTerms.append(value) }
            } else if token.contains("/") {
                pathTerms.append(token)
            } else {
                terms.append(token)
            }
        }
        return SearchQuery(terms: terms, pathTerms: pathTerms, excludedTerms: excludedTerms, excludedPathTerms: excludedPathTerms)
    }
}

struct SearchCriteria {
    let terms: [String]
    let pathTerms: [String]
    let excludedTerms: [String]
    let excludedPathTerms: [String]
    let scope: String
    let kind: SearchFileKind
    init(terms: [String], scope: String, kind: SearchFileKind, pathTerms: [String] = [], excludedTerms: [String] = [], excludedPathTerms: [String] = []) {
        self.terms = terms
        self.pathTerms = pathTerms
        self.excludedTerms = excludedTerms
        self.excludedPathTerms = excludedPathTerms
        self.scope = scope
        self.kind = kind
    }
    init(query raw: String, scope: String, kind: SearchFileKind) {
        let parsed = SearchQuery.parse(raw)
        self.init(terms: parsed.terms, scope: scope, kind: kind, pathTerms: parsed.pathTerms, excludedTerms: parsed.excludedTerms, excludedPathTerms: parsed.excludedPathTerms)
    }
    var isEmptyQuery: Bool {
        terms.isEmpty && pathTerms.isEmpty && excludedTerms.isEmpty && excludedPathTerms.isEmpty
    }
    private static func containsLiteral(_ haystack: String, needle: String) -> Bool {
        let value = haystack as NSString
        return value.range(of: needle, options: [.caseInsensitive, .literal],
                           range: NSRange(location: 0, length: value.length),
                           locale: Locale(identifier: "en_US_POSIX")).location != NSNotFound
    }
    private static func matchesPinyin(_ entry: SearchEntry, term: String) -> Bool {
        guard !entry.pinyinInitials.isEmpty else { return false }
        let lower = term.lowercased()
        guard lower.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              lower.contains(where: { $0.isLetter }) else { return false }
        if lower.count >= 2 {
            return entry.pinyinInitials.contains(lower) || entry.pinyinFull.contains(lower)
        }
        return entry.pinyinInitials.contains(lower)
    }
    func allows(_ entry: SearchEntry) -> Bool {
        guard (scope.isEmpty || scope == entry.source) && (kind == .all || kind == entry.kind) else { return false }
        guard pathTerms.allSatisfy({ Self.containsLiteral(entry.path, needle: $0) }) else { return false }
        guard !excludedPathTerms.contains(where: { Self.containsLiteral(entry.path, needle: $0) }) else { return false }
        guard !excludedTerms.contains(where: { Self.containsLiteral(entry.name, needle: $0) }) else { return false }
        return true
    }
    func includes(_ entry: SearchEntry) -> Bool {
        allows(entry) && terms.allSatisfy { Self.containsLiteral(entry.name, needle: $0) || Self.matchesPinyin(entry, term: $0) }
    }
}

enum SearchHighlight {
    static func ranges(_ text: String, terms: [String]) -> [NSRange] {
        let value = text as NSString
        var ranges = [NSRange]()
        for term in terms where !term.isEmpty {
            var start = 0
            while start < value.length {
                let range = value.range(of: term, options: [.caseInsensitive, .literal],
                                        range: NSRange(location: start, length: value.length - start),
                                        locale: Locale(identifier: "en_US_POSIX"))
                if range.location == NSNotFound || range.length == 0 { break }
                ranges.append(range)
                start = NSMaxRange(range)
            }
        }
        ranges.sort { $0.location < $1.location }
        var merged = [NSRange]()
        for range in ranges {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else { merged.append(range) }
        }
        return merged
    }
    private static let highlightBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.98, green: 0.80, blue: 0.18, alpha: 0.88)
            : NSColor.systemYellow.withAlphaComponent(0.48)
    }
    private static let highlightForeground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1.0)
            : NSColor.labelColor
    }
    static func attributed(_ text: String, terms: [String], font: NSFont, secondary: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor])
        for range in ranges(text, terms: terms) {
            result.addAttributes([
                .backgroundColor: highlightBackground,
                .foregroundColor: highlightForeground
            ], range: range)
        }
        return result
    }
}

struct ContentRefreshTracker {
    private var previousKey: String?
    private var dirty = false

    mutating func shouldRefresh(key: String, isRunning: Bool, searchEnabled: Bool) -> Bool {
        if let previousKey = previousKey, previousKey != key { dirty = true }
        previousKey = key
        guard dirty, !isRunning else { return false }
        dirty = false
        return searchEnabled
    }
}

final class SearchCancellation {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
enum SearchAborted: Error { case cancelled }

enum ResultOrdering {
    static let titles = ["source": "来源", "name": "名称", "modified": "修改日期", "size": "文件大小", "path": "所在路径"]
    static func precedes(_ a: SearchEntry, _ b: SearchEntry, key: String, ascending: Bool) -> Bool {
        var order: ComparisonResult = .orderedSame
        if key == "modified" || key == "size" {
            let left = key == "size" ? a.size : a.modified
            let right = key == "size" ? b.size : b.modified
            if left == nil && right != nil { return false }
            if left != nil && right == nil { return true }
            if let left = left, let right = right {
                order = left < right ? .orderedAscending : (left > right ? .orderedDescending : .orderedSame)
            }
        } else {
            let left = key == "source" ? a.source : (key == "path" ? a.parent : a.name)
            let right = key == "source" ? b.source : (key == "path" ? b.parent : b.name)
            order = left.compare(right, options: [.numeric, .caseInsensitive, .widthInsensitive])
        }
        if order == .orderedSame { return a.path < b.path }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }
    static func top(_ items: [SearchEntry], limit: Int, key: String, ascending: Bool, isCancelled: () -> Bool = { false }) -> [SearchEntry]? {
        guard limit > 0, !items.isEmpty else { return [] }
        if items.count <= limit {
            var copy = items
            var comparisons = 0
            do {
                try copy.sort {
                    comparisons += 1
                    if comparisons % 1024 == 0 && isCancelled() { throw SearchAborted.cancelled }
                    return precedes($0, $1, key: key, ascending: ascending)
                }
            } catch { return nil }
            return copy
        }
        // Max-heap by "worse" order: heap[0] is the worst element among the current top `limit`.
        var heap = Array(items.prefix(limit))
        func siftDown(_ start: Int) {
            var idx = start
            let count = heap.count
            while true {
                let left = idx * 2 + 1
                if left >= count { break }
                let right = left + 1
                var worst = idx
                if precedes(heap[worst], heap[left], key: key, ascending: ascending) { worst = left }
                if right < count && precedes(heap[worst], heap[right], key: key, ascending: ascending) { worst = right }
                if worst == idx { break }
                heap.swapAt(idx, worst)
                idx = worst
            }
        }
        for i in stride(from: heap.count / 2 - 1, through: 0, by: -1) {
            siftDown(i)
        }
        for i in limit..<items.count {
            if i % 1024 == 0 && isCancelled() { return nil }
            let candidate = items[i]
            if precedes(candidate, heap[0], key: key, ascending: ascending) {
                heap[0] = candidate
                siftDown(0)
            }
        }
        heap.sort { precedes($0, $1, key: key, ascending: ascending) }
        return heap
    }
}

enum SearchHistory {
    static let defaultLimit = 10
    static let defaultsKey = "searchHistory"
    static func add(_ raw: String, to history: [String], limit: Int = defaultLimit) -> [String] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, limit > 0 else { return history }
        var updated = history.filter { $0 != query }
        updated.insert(query, at: 0)
        if updated.count > limit { updated.removeLast(updated.count - limit) }
        return updated
    }
    static func load() -> [String] {
        let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        var result = [String]()
        for item in raw.reversed() {
            result = add(item, to: result)
        }
        return result
    }
    static func save(_ history: [String]) {
        UserDefaults.standard.set(history, forKey: defaultsKey)
    }
    static func remove(_ query: String, from history: [String]) -> [String] {
        history.filter { $0 != query }
    }
}

enum DeletionFilter {
    static func matches(_ path: String, deleted: Set<String>) -> Bool {
        if deleted.contains(path) { return true }
        for root in deleted {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) { return true }
        }
        return false
    }
    static func removing(_ deleted: Set<String>, from entries: [SearchEntry]) -> [SearchEntry] {
        guard !deleted.isEmpty else { return entries }
        return entries.filter { !matches($0.path, deleted: deleted) }
    }
}

enum PinnedItems {
    static let defaultsKey = "pinnedPaths"
    static func load() -> [String] {
        var seen = Set<String>()
        return (UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    static func save(_ paths: [String]) {
        UserDefaults.standard.set(paths, forKey: defaultsKey)
    }
    static func toggle(_ targets: [String], in pinned: [String]) -> [String] {
        let clean = targets.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return pinned }
        let targetSet = Set(clean)
        let pinnedSet = Set(pinned)
        if targetSet.isSubset(of: pinnedSet) {
            return pinned.filter { !targetSet.contains($0) }
        }
        var updated = pinned
        for path in clean.reversed() where !pinnedSet.contains(path) {
            updated.removeAll { $0 == path }
            updated.insert(path, at: 0)
        }
        return updated
    }
}

enum RecentOpened {
    static let defaultsKey = "recentOpenedPaths"
    static let defaultLimit = 10
    static func load() -> [String] {
        var seen = Set<String>()
        let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        return Array(raw.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(defaultLimit))
    }
    static func save(_ paths: [String]) {
        UserDefaults.standard.set(paths, forKey: defaultsKey)
    }
    static func record(_ path: String, in recent: [String], limit: Int = defaultLimit) -> [String] {
        guard !path.isEmpty, limit > 0 else { return recent }
        var updated = recent.filter { $0 != path }
        updated.insert(path, at: 0)
        if updated.count > limit { updated.removeLast(updated.count - limit) }
        return updated
    }
}

enum PathDisplay {
    static func shorten(_ path: String, home: String) -> String {
        let normalized = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard !normalized.isEmpty else { return path }
        if path == normalized { return "~" }
        if path.hasPrefix(normalized + "/") { return "~" + path.dropFirst(normalized.count) }
        return path
    }
}

enum GlassIntensity: String, CaseIterable {
    case clear, regular, soft
    static let defaultsKey = "glassIntensity"
    var title: String {
        switch self {
        case .clear: return "清透液态玻璃（强折射）"
        case .regular: return "标准液态玻璃（推荐）"
        case .soft: return "柔和毛玻璃（高对比）"
        }
    }
    static func load() -> GlassIntensity {
        GlassIntensity(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .regular
    }
    static func save(_ value: GlassIntensity) {
        UserDefaults.standard.set(value.rawValue, forKey: defaultsKey)
    }
}

struct LocalIndexDelta {
    var removedPaths = Set<String>()
    var removedSubtrees = Set<String>()
    var upsertedEntries = [SearchEntry]()
    var upsertedMetadata = [String: IndexedFileMetadata]()
    var changedDocPaths = Set<String>()
    var deletedDocPaths = Set<String>()
    var requiresFullRefresh = false
    var isEmpty: Bool {
        !requiresFullRefresh && removedPaths.isEmpty && removedSubtrees.isEmpty && upsertedEntries.isEmpty
    }
    mutating func merge(_ other: LocalIndexDelta) {
        if other.requiresFullRefresh { requiresFullRefresh = true }
        for p in other.removedPaths {
            removedPaths.insert(p)
            upsertedMetadata.removeValue(forKey: p)
            changedDocPaths.remove(p)
            deletedDocPaths.insert(p)
        }
        for sub in other.removedSubtrees {
            removedSubtrees.insert(sub)
            for key in Array(upsertedMetadata.keys) where key == sub || key.hasPrefix(sub + "/") {
                upsertedMetadata.removeValue(forKey: key)
            }
            for doc in Array(changedDocPaths) where doc == sub || doc.hasPrefix(sub + "/") {
                changedDocPaths.remove(doc)
            }
        }
        if !other.removedPaths.isEmpty || !other.removedSubtrees.isEmpty || !other.upsertedEntries.isEmpty {
            let incomingPaths = Set(other.upsertedEntries.map(\.path))
            upsertedEntries.removeAll { entry in
                incomingPaths.contains(entry.path)
                    || LocalIndexPatcher.matchesRemoval(entry.path, removedPaths: other.removedPaths, removedSubtrees: other.removedSubtrees)
            }
        }
        for entry in other.upsertedEntries {
            removedPaths.remove(entry.path)
            deletedDocPaths.remove(entry.path)
            upsertedEntries.append(entry)
        }
        for (p, meta) in other.upsertedMetadata {
            upsertedMetadata[p] = meta
        }
        for doc in other.deletedDocPaths {
            changedDocPaths.remove(doc)
            deletedDocPaths.insert(doc)
        }
        for doc in other.changedDocPaths {
            deletedDocPaths.remove(doc)
            changedDocPaths.insert(doc)
        }
    }
}

enum LocalIndexPatcher {
    static func matchesRemoval(_ path: String, removedPaths: Set<String>, removedSubtrees: Set<String>) -> Bool {
        if removedPaths.contains(path) { return true }
        for prefix in removedSubtrees {
            if path == prefix || path.hasPrefix(prefix + "/") { return true }
        }
        return false
    }
    @discardableResult
    static func apply(
        _ delta: LocalIndexDelta,
        entries: inout [SearchEntry],
        paths: inout [String],
        metadata: inout [String: IndexedFileMetadata],
        sourceByPath: inout [String: String],
        sourceIDByPath: inout [String: String]
    ) -> Int {
        let upsertedByPath = Dictionary(delta.upsertedEntries.map { ($0.path, $0) }, uniquingKeysWith: { _, new in new })
        let hasRemovals = !delta.removedPaths.isEmpty || !delta.removedSubtrees.isEmpty
        if hasRemovals || !upsertedByPath.isEmpty {
            var removedHomeKeys = [String]()
            for key in sourceIDByPath.keys where sourceIDByPath[key] == "home" {
                if matchesRemoval(key, removedPaths: delta.removedPaths, removedSubtrees: delta.removedSubtrees) {
                    removedHomeKeys.append(key)
                }
            }
            for key in removedHomeKeys {
                metadata.removeValue(forKey: key)
                sourceByPath.removeValue(forKey: key)
                sourceIDByPath.removeValue(forKey: key)
            }
            for key in delta.removedPaths where sourceIDByPath[key] == nil {
                metadata.removeValue(forKey: key)
                sourceByPath.removeValue(forKey: key)
            }
            entries.removeAll { entry in
                let isHome = (sourceIDByPath[entry.path] ?? "home") == "home" && entry.source == "本地"
                let isHomeID = sourceIDByPath[entry.path] == "home"
                guard isHome || isHomeID || sourceIDByPath[entry.path] == nil else { return false }
                if upsertedByPath[entry.path] != nil { return true }
                return matchesRemoval(entry.path, removedPaths: delta.removedPaths, removedSubtrees: delta.removedSubtrees)
            }
            paths.removeAll { path in
                let sid = sourceIDByPath[path]
                guard sid == nil || sid == "home" else { return false }
                if upsertedByPath[path] != nil { return true }
                return matchesRemoval(path, removedPaths: delta.removedPaths, removedSubtrees: delta.removedSubtrees)
            }
        }
        for entry in delta.upsertedEntries {
            entries.append(entry)
            paths.append(entry.path)
            if let meta = delta.upsertedMetadata[entry.path] {
                metadata[entry.path] = meta
            } else {
                metadata[entry.path] = IndexedFileMetadata(directory: entry.kind == .folder, modified: entry.modified, size: entry.size)
            }
            sourceByPath[entry.path] = "本地"
            sourceIDByPath[entry.path] = "home"
        }
        return entries.reduce(0) { count, entry in
            count + (sourceIDByPath[entry.path] == "home" ? 1 : 0)
        }
    }
}

final class GlobalShortcut {
    var action: (() -> Void)?
    var keyCode: UInt32 = 49
    var modifiers: UInt32 = UInt32(controlKey | optionKey)
    var keyName = "空格"
    var active: EventHotKeyRef?
    var handler: EventHandlerRef?
    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "shortcutCode") != nil {
            keyCode = UInt32(defaults.integer(forKey: "shortcutCode"))
            modifiers = UInt32(defaults.integer(forKey: "shortcutModifiers"))
            keyName = defaults.string(forKey: "shortcutName") ?? "空格"
        }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context -> OSStatus in
            guard let context = context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            shortcut.action?()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    var label: String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix + keyName
    }
    func pause() {
        if let active = active { UnregisterEventHotKey(active) }
        active = nil
    }
    @discardableResult func resume() -> OSStatus { register(keyCode, modifiers, keyName, save: false) }
    @discardableResult func register(_ code: UInt32, _ flags: UInt32, _ name: String, save: Bool = true) -> OSStatus {
        if active != nil && code == keyCode && flags == modifiers { return noErr }
        var newKey: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: 0x45565259, id: 1)
        let result = RegisterEventHotKey(code, flags, identifier, GetApplicationEventTarget(), 0, &newKey)
        guard result == noErr else { return result }
        pause()
        active = newKey
        keyCode = code; modifiers = flags; keyName = name
        if save {
            let defaults = UserDefaults.standard
            defaults.set(Int(code), forKey: "shortcutCode")
            defaults.set(Int(flags), forKey: "shortcutModifiers")
            defaults.set(name, forKey: "shortcutName")
        }
        return noErr
    }
    deinit { pause(); if let handler = handler { RemoveEventHandler(handler) } }
}

final class LocalFSEventsWatcher {
    let home: String
    private let homeMount: String
    private var stream: FSEventStreamRef?
    private let eventQueue = DispatchQueue(label: "org.everythingmac.fsevents", qos: .utility)
    private var pendingEvents = [String: FSEventStreamEventFlags]()
    private var needsFullRefresh = false
    private var debounceWorkItem: DispatchWorkItem?
    private let onDelta: (LocalIndexDelta) -> Void

    init(home: String, onDelta: @escaping (LocalIndexDelta) -> Void) {
        let normalized = (home.count > 1 && home.hasSuffix("/")) ? String(home.dropLast()) : home
        self.home = normalized
        var fs = statfs()
        self.homeMount = statfs(normalized, &fs) == 0 ? SharedSources.cstring(fs.f_mntonname) : ""
        self.onDelta = onDelta
    }

    func start() {
        stop()
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info = info, numEvents > 0 else { return }
            let watcher = Unmanaged<LocalFSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            guard let pathStrings = cfPaths as? [String] else { return }
            let flagsBuffer = UnsafeBufferPointer(start: eventFlags, count: numEvents)
            watcher.handleRawEvents(paths: pathStrings, flags: flagsBuffer)
        }
        guard let created = FSEventStreamCreate(
            nil,
            callback,
            &context,
            [home] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0,
            flags
        ) else { return }
        let exclusions = LocalIndexPolicy.fsEventExclusionPaths.map { home + "/" + $0 } as CFArray
        FSEventStreamSetExclusionPaths(created, exclusions)
        FSEventStreamSetDispatchQueue(created, eventQueue)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let active = stream {
            FSEventStreamStop(active)
            FSEventStreamInvalidate(active)
            FSEventStreamRelease(active)
            stream = nil
        }
    }

    deinit {
        stop()
    }

    private func handleRawEvents(paths: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        var addedAny = false
        for i in 0..<min(paths.count, flags.count) {
            var path = paths[i]
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            let flag = flags[i]
            if (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)) != 0 && path == home {
                needsFullRefresh = true
                addedAny = true
                continue
            }
            if LocalIndexPolicy.shouldExcludeLocalPath(path, home: home) { continue }
            pendingEvents[path, default: 0] |= flag
            addedAny = true
        }
        guard addedAny else { return }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushPendingEvents()
        }
        debounceWorkItem = work
        eventQueue.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func flushPendingEvents() {
        let events = pendingEvents
        let full = needsFullRefresh
        pendingEvents.removeAll()
        needsFullRefresh = false
        debounceWorkItem = nil

        var delta = LocalIndexDelta()
        if full {
            delta.requiresFullRefresh = true
            onDelta(delta)
            return
        }
        guard !events.isEmpty else { return }

        let pinyin = PinyinConverter()
        let fm = FileManager.default
        let sortedPaths = events.keys.sorted { $0.count < $1.count }
        var rescannedDirs = Set<String>()
        var upsertedMap = [String: SearchEntry]()
        let dirRescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged
        )

        func isCoveredByRescan(_ path: String) -> Bool {
            for dir in rescannedDirs {
                if path == dir || path.hasPrefix(dir + "/") { return true }
            }
            return false
        }

        func appendStat(_ url: URL, path: String) -> (isDir: Bool, entry: SearchEntry, meta: IndexedFileMetadata)? {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]) else {
                return nil
            }
            let isDir = values.isDirectory == true && values.isSymbolicLink != true
            let meta = IndexedFileMetadata(
                directory: isDir,
                modified: values.contentModificationDate?.timeIntervalSince1970,
                size: isDir ? nil : values.fileSize.map(Double.init)
            )
            let entry = SearchEntry(path: path, meta: meta, source: "本地", pinyin: pinyin)
            return (isDir, entry, meta)
        }

        func scanSubtree(_ rootDir: String) {
            var pending = [rootDir]
            while !pending.isEmpty {
                let dir = pending.removeLast()
                guard let children = try? fm.contentsOfDirectory(
                    at: URL(fileURLWithPath: dir),
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                    options: []
                ) else { continue }
                for child in children {
                    let childPath = child.path
                    let item = child.lastPathComponent
                    if LocalIndexPolicy.isIgnoredName(item) || LocalIndexPolicy.cacheNames.contains(item) { continue }
                    if LocalIndexPolicy.shouldExcludeLocalPath(childPath, home: home) { continue }
                    guard let info = appendStat(child, path: childPath) else { continue }
                    upsertedMap[childPath] = info.entry
                    delta.upsertedMetadata[childPath] = info.meta
                    if !info.isDir && LocalIndexPolicy.isContentIndexableFile(childPath) {
                        delta.changedDocPaths.insert(childPath)
                    }
                    if info.isDir && !LocalIndexPolicy.isPackageName(item) {
                        var fs = statfs()
                        if homeMount.isEmpty || (statfs(childPath, &fs) == 0 && SharedSources.cstring(fs.f_mntonname) == homeMount) {
                            pending.append(childPath)
                        }
                    }
                }
            }
        }

        for path in sortedPaths {
            if isCoveredByRescan(path) { continue }
            var st = stat()
            if lstat(path, &st) != 0 {
                delta.removedPaths.insert(path)
                delta.removedSubtrees.insert(path)
                delta.deletedDocPaths.insert(path)
                continue
            }
            let url = URL(fileURLWithPath: path)
            guard let info = appendStat(url, path: path) else { continue }
            upsertedMap[path] = info.entry
            delta.upsertedMetadata[path] = info.meta
            if !info.isDir && LocalIndexPolicy.isContentIndexableFile(path) {
                delta.changedDocPaths.insert(path)
            }
            let flag = events[path] ?? 0
            if info.isDir
                && !LocalIndexPolicy.isPackageName((path as NSString).lastPathComponent)
                && (flag & dirRescanMask) != 0 {
                var fs = statfs()
                if homeMount.isEmpty || (statfs(path, &fs) == 0 && SharedSources.cstring(fs.f_mntonname) == homeMount) {
                    delta.removedSubtrees.insert(path)
                    rescannedDirs.insert(path)
                    scanSubtree(path)
                }
            }
        }

        delta.upsertedEntries = Array(upsertedMap.values)
        if !delta.isEmpty {
            onDelta(delta)
        }
    }
}

final class SettingsRows: NSStackView { override var isFlipped: Bool { true } }

final class AppSettings: NSObject, NSWindowDelegate {
    let shortcut: GlobalShortcut
    let window: NSWindow
    let record = NSButton()
    let message = NSTextField(wrappingLabelWithString: "点击下方按钮，然后按下想使用的组合键。")
    var monitor: Any?
    var dataURL: URL!
    var saveOptions: ((Set<String>, Bool, Bool, Int, Int) -> String?)?
    let daily = NSButton(checkboxWithTitle: "每天自动刷新", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "登录时启动", target: nil, action: nil)
    let hour = NSTextField()
    let minute = NSTextField()
    let glassPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let shareRows = SettingsRows()
    var shareButtons = [NSButton]()
    var startingDisabled = Set<String>()
    var changed: (() -> Void)?
    var glassChanged: ((GlassIntensity) -> Void)?
    init(shortcut: GlobalShortcut) {
        self.shortcut = shortcut
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 735), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "everything · 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let title = NSTextField(labelWithString: "全局唤出快捷键")
        title.font = .boldSystemFont(ofSize: 20)
        let help = NSTextField(wrappingLabelWithString: "在其他应用中也能打开搜索。请包含 Control、Option 或 Command；录入时按 Esc 取消。")
        help.textColor = .secondaryLabelColor
        record.title = shortcut.label
        record.bezelStyle = .rounded
        record.font = .systemFont(ofSize: 19, weight: .medium)
        record.target = self; record.action = #selector(startRecording)
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetShortcut))
        message.font = .systemFont(ofSize: 12)
        let view = window.contentView!
        for control in [title, help, record, reset, message] { control.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(control) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), title.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            help.leadingAnchor.constraint(equalTo: title.leadingAnchor), help.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24), help.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            record.leadingAnchor.constraint(equalTo: title.leadingAnchor), record.topAnchor.constraint(equalTo: help.bottomAnchor, constant: 18), record.widthAnchor.constraint(equalToConstant: 285), record.heightAnchor.constraint(equalToConstant: 42),
            reset.leadingAnchor.constraint(equalTo: record.trailingAnchor, constant: 16), reset.centerYAnchor.constraint(equalTo: record.centerYAnchor),
            message.leadingAnchor.constraint(equalTo: title.leadingAnchor), message.trailingAnchor.constraint(equalTo: help.trailingAnchor), message.topAnchor.constraint(equalTo: record.bottomAnchor, constant: 15)
        ])
        let autoLabel = NSTextField(labelWithString: "自动刷新与启动")
        autoLabel.font = .boldSystemFont(ofSize: 16)
        let colon = NSTextField(labelWithString: ":")
        let glassLabel = NSTextField(labelWithString: "界面玻璃风格")
        glassLabel.font = .boldSystemFont(ofSize: 16)
        glassPopup.addItems(withTitles: GlassIntensity.allCases.map(\.title))
        glassPopup.target = self
        glassPopup.action = #selector(glassSelectionChanged)
        let shareLabel = NSTextField(labelWithString: "参与搜索的共享盘")
        shareLabel.font = .boldSystemFont(ofSize: 16)
        let shareHelp = NSTextField(wrappingLabelWithString: "按实际盘名勾选。个人文件夹始终参与搜索；新连接的共享盘默认启用。")
        shareHelp.textColor = .secondaryLabelColor
        let shareScroll = NSScrollView()
        shareScroll.hasVerticalScroller = true; shareScroll.borderType = .bezelBorder
        shareRows.orientation = .vertical; shareRows.alignment = .leading; shareRows.spacing = 10
        shareScroll.documentView = shareRows
        shareRows.translatesAutoresizingMaskIntoConstraints = false
        let reload = NSButton(title: "重新检测共享盘", target: self, action: #selector(reloadShares))
        let save = NSButton(title: "保存设置", target: self, action: #selector(saveSettings))
        for item in [autoLabel, daily, hour, colon, minute, login, glassLabel, glassPopup, shareLabel, shareHelp, shareScroll, reload, save] {
            item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            autoLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 250), autoLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            daily.topAnchor.constraint(equalTo: autoLabel.bottomAnchor, constant: 14), daily.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hour.leadingAnchor.constraint(equalTo: daily.trailingAnchor, constant: 16), hour.centerYAnchor.constraint(equalTo: daily.centerYAnchor), hour.widthAnchor.constraint(equalToConstant: 40),
            colon.leadingAnchor.constraint(equalTo: hour.trailingAnchor, constant: 5), colon.centerYAnchor.constraint(equalTo: daily.centerYAnchor),
            minute.leadingAnchor.constraint(equalTo: colon.trailingAnchor, constant: 5), minute.centerYAnchor.constraint(equalTo: daily.centerYAnchor), minute.widthAnchor.constraint(equalToConstant: 40),
            login.topAnchor.constraint(equalTo: daily.bottomAnchor, constant: 12), login.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            glassLabel.topAnchor.constraint(equalTo: login.bottomAnchor, constant: 22), glassLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            glassPopup.leadingAnchor.constraint(equalTo: glassLabel.trailingAnchor, constant: 14), glassPopup.centerYAnchor.constraint(equalTo: glassLabel.centerYAnchor), glassPopup.widthAnchor.constraint(equalToConstant: 230),
            shareLabel.topAnchor.constraint(equalTo: glassLabel.bottomAnchor, constant: 24), shareLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            shareHelp.topAnchor.constraint(equalTo: shareLabel.bottomAnchor, constant: 8), shareHelp.leadingAnchor.constraint(equalTo: title.leadingAnchor), shareHelp.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            shareScroll.topAnchor.constraint(equalTo: shareHelp.bottomAnchor, constant: 12), shareScroll.leadingAnchor.constraint(equalTo: title.leadingAnchor), shareScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24), shareScroll.bottomAnchor.constraint(equalTo: save.topAnchor, constant: -16),
            shareRows.leadingAnchor.constraint(equalTo: shareScroll.contentView.leadingAnchor, constant: 10), shareRows.topAnchor.constraint(equalTo: shareScroll.contentView.topAnchor, constant: 10), shareRows.widthAnchor.constraint(equalTo: shareScroll.widthAnchor, constant: -35),
            save.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24), save.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            reload.leadingAnchor.constraint(equalTo: title.leadingAnchor), reload.centerYAnchor.constraint(equalTo: save.centerYAnchor)
        ])
        window.center()
    }
    @objc func reloadShares() {
        var disabled = startingDisabled
        for button in shareButtons { if let id = button.identifier?.rawValue { if button.state == .on { disabled.remove(id) } else { disabled.insert(id) } } }
        shareButtons.removeAll()
        for view in shareRows.arrangedSubviews { shareRows.removeArrangedSubview(view); view.removeFromSuperview() }
        let shares = SharedSources.known(in: dataURL)
        if shares.isEmpty { shareRows.addArrangedSubview(NSTextField(wrappingLabelWithString: "尚未发现共享盘，请先在 Finder 中连接，再点重新检测。")) }
        for share in shares {
            let row = NSButton(checkboxWithTitle: share.name + (share.connected ? "（已连接）" : "（未连接，保留索引）"), target: nil, action: nil)
            row.identifier = NSUserInterfaceItemIdentifier(share.id)
            row.toolTip = share.root
            row.state = disabled.contains(share.id) ? .off : .on
            shareRows.addArrangedSubview(row); shareButtons.append(row)
        }
    }
    @objc func saveSettings() {
        guard let h = Int(hour.stringValue), (0...23).contains(h), let m = Int(minute.stringValue), (0...59).contains(m) else {
            message.textColor = .systemRed; message.stringValue = "请输入有效时间：小时 0–23，分钟 0–59。"; return
        }
        var disabled = startingDisabled
        for button in shareButtons { if let id = button.identifier?.rawValue { if button.state == .on { disabled.remove(id) } else { disabled.insert(id) } } }
        if let error = saveOptions?(disabled, daily.state == .on, login.state == .on, h, m) {
            message.textColor = .systemRed; message.stringValue = error
        } else {
            startingDisabled = disabled; message.textColor = .secondaryLabelColor; message.stringValue = "已保存，搜索范围立即生效。快捷键修改后会自动保存。"
        }
    }
    @objc func glassSelectionChanged() {
        let idx = glassPopup.indexOfSelectedItem
        guard GlassIntensity.allCases.indices.contains(idx) else { return }
        let selected = GlassIntensity.allCases[idx]
        GlassIntensity.save(selected)
        glassChanged?(selected)
    }
    func show() {
        let defaults = UserDefaults.standard
        daily.state = defaults.bool(forKey: "autoRefresh") ? .on : .off
        login.state = defaults.bool(forKey: "startAtLogin") ? .on : .off
        hour.stringValue = String(format: "%02d", defaults.integer(forKey: "refreshHour"))
        minute.stringValue = String(format: "%02d", defaults.integer(forKey: "refreshMinute"))
        let savedGlass = GlassIntensity.load()
        glassPopup.selectItem(at: GlassIntensity.allCases.firstIndex(of: savedGlass) ?? 1)
        startingDisabled = SharedSources.readDisabled(in: dataURL)
        shareButtons.removeAll(); reloadShares()
        record.title = shortcut.label
        if shortcut.active == nil { message.stringValue = "当前快捷键未能注册，请设置其他组合键。"; message.textColor = .systemRed }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func startRecording() {
        if monitor != nil { finish(); return }
        shortcut.pause()
        record.title = "请按组合键…"
        message.textColor = .secondaryLabelColor
        message.stringValue = "例如 Control＋Option＋空格；Esc 取消。"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.window.isKeyWindow else { return event }
            if event.keyCode == 53 { self.finish(); return nil }
            let modifiers = event.modifierFlags
            guard !modifiers.intersection([.command, .control, .option]).isEmpty else {
                self.message.stringValue = "请至少搭配 Control、Option 或 Command。"; return nil
            }
            var flags: UInt32 = 0
            if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
            if modifiers.contains(.control) { flags |= UInt32(controlKey) }
            if modifiers.contains(.option) { flags |= UInt32(optionKey) }
            if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
            let special: [UInt16:String] = [49:"空格",36:"Return",48:"Tab",51:"Delete",123:"←",124:"→",125:"↓",126:"↑"]
            let name = special[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "按键 \(event.keyCode)"
            let status = self.shortcut.register(UInt32(event.keyCode), flags, name)
            if status == noErr {
                self.finish(restore: false)
                self.message.textColor = .secondaryLabelColor
                self.message.stringValue = "已保存：\(self.shortcut.label)，关闭此窗口后即可使用。"
                self.changed?()
            } else {
                self.finish()
                self.message.textColor = .systemRed
                self.message.stringValue = "该组合键被系统或其他应用占用，请选择其他组合键。"
            }
            return nil
        }
    }
    func finish(restore: Bool = true) {
        if let monitor = monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if restore { shortcut.resume() }
        record.title = shortcut.label
    }
    @objc func resetShortcut() {
        finish()
        let result = shortcut.register(49, UInt32(controlKey | optionKey), "空格")
        record.title = shortcut.label
        message.textColor = result == noErr ? .secondaryLabelColor : .systemRed
        message.stringValue = result == noErr ? "已恢复默认：Control＋Option＋空格。" : "默认组合键已被占用，请设置其他组合键。"
        changed?()
    }
    func windowWillClose(_ notification: Notification) { if monitor != nil { finish() } }
    func windowDidResignKey(_ notification: Notification) { if monitor != nil { finish() } }
}

final class SearchTable: NSTableView, NSMenuItemValidation {
    var previewAction: (() -> Void)?
    var copyAction: (() -> Void)?
    var deleteAction: (() -> Void)?
    var openAction: (() -> Void)?
    var focusSearchAction: (() -> Void)?
    var escapeAction: (() -> Void)?
    var prepareMenuAction: (() -> Void)?
    private var hoveredRow = -1
    @objc func copy(_ sender: Any?) { copyAction?() }
    @objc func deleteSelected(_ sender: Any?) { deleteAction?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }
    private func updateHover(row newRow: Int) {
        guard newRow != hoveredRow else { return }
        let oldRow = hoveredRow
        hoveredRow = newRow
        if oldRow >= 0 && oldRow < numberOfRows, let rv = rowView(atRow: oldRow, makeIfNecessary: false) as? GlassTableRowView {
            rv.isHovered = false
        }
        if newRow >= 0 && newRow < numberOfRows, let rv = rowView(atRow: newRow, makeIfNecessary: false) as? GlassTableRowView {
            rv.isHovered = true
        }
    }
    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        updateHover(row: row(at: pt))
    }
    override func mouseExited(with event: NSEvent) {
        updateHover(row: -1)
    }
    override func reloadData() {
        hoveredRow = -1
        super.reloadData()
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) || menuItem.action == #selector(deleteSelected(_:)) {
            return !selectedRowIndexes.isEmpty
        }
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let clickedRow = row(at: convert(event.locationInWindow, from: nil))
        guard clickedRow >= 0 else { return nil }
        if !selectedRowIndexes.contains(clickedRow) {
            selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        window?.makeFirstResponder(self)
        prepareMenuAction?()
        return super.menu(for: event)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { previewAction?() }
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { openAction?() }
            return
        }
        if event.keyCode == 53 && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat { escapeAction?() }
            return
        }
        if event.keyCode == 126 && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            && (selectedRowIndexes.isEmpty || selectedRowIndexes == IndexSet(integer: 0)) {
            focusSearchAction?()
            return
        }
        if event.keyCode == 51 && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            if !event.isARepeat { deleteAction?() }
            return
        }
        super.keyDown(with: event)
    }
}

final class SearchWindow: NSWindow {
    weak var previewOwner: App?
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = previewOwner
        panel.delegate = previewOwner
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

final class HistoryDeleteButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

func applyGlassStyle(_ intensity: GlassIntensity, to view: NSView, interactive: Bool) {
    if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
        switch intensity {
        case .clear:
            glass.style = .clear
            glass.tintColor = nil
        case .regular:
            glass.style = .regular
            glass.tintColor = nil
        case .soft:
            glass.style = .regular
            glass.tintColor = NSColor.controlBackgroundColor.withAlphaComponent(0.28)
        }
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = interactive
        }
    } else if let effect = view as? NSVisualEffectView {
        switch intensity {
        case .clear: effect.material = .popover
        case .regular: effect.material = .hudWindow
        case .soft: effect.material = .underWindowBackground
        }
    }
}

func makeGlassContainer(cornerRadius: CGFloat, interactive: Bool = false) -> (root: NSView, content: NSView) {
    let intensity = GlassIntensity.load()
    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        applyGlassStyle(intensity, to: glass, interactive: interactive)
        let content = NSView()
        glass.contentView = content
        return (glass, content)
    }
    let effect = NSVisualEffectView()
    effect.blendingMode = .behindWindow
    effect.state = .active
    applyGlassStyle(intensity, to: effect, interactive: interactive)
    effect.wantsLayer = true
    effect.layer?.cornerRadius = cornerRadius
    effect.layer?.masksToBounds = true
    return (effect, effect)
}

final class PopoverSurfaceView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.76).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
    }
}

final class GlassTableRowView: NSTableRowView {
    var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    var isAlternateRow = false {
        didSet {
            if oldValue != isAlternateRow { needsDisplay = true }
        }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isAlternateRow = false
    }
    override func drawBackground(in dirtyRect: NSRect) {
        guard !isSelected else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 6, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if isHovered {
            (isDark ? NSColor.white.withAlphaComponent(0.09) : NSColor.white.withAlphaComponent(0.52)).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(isDark ? 0.14 : 0.75).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        } else if isAlternateRow {
            (isDark ? NSColor.white.withAlphaComponent(0.028) : NSColor.white.withAlphaComponent(0.22)).setFill()
            path.fill()
        }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 6, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.18 : 0.10).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.42 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

final class HistoryRowView: NSView {
    let query: String
    var onSelect: ((String) -> Void)?
    var onDelete: ((String) -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let deleteButton = HistoryDeleteButton()
    init(query: String) {
        self.query = query
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        toolTip = query

        if let img = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)) {
            icon.image = img
            icon.contentTintColor = .secondaryLabelColor
        }
        label.stringValue = query
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if let xImg = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "删除此条历史")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) {
            deleteButton.image = xImg
            deleteButton.title = ""
        } else {
            deleteButton.title = "×"
        }
        deleteButton.isBordered = false
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.toolTip = "删除此条历史"
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.isHidden = true
        deleteButton.setContentHuggingPriority(.required, for: .horizontal)

        for v in [icon, label, deleteButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -6),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 18),
            deleteButton.heightAnchor.constraint(equalToConstant: 18)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        icon.contentTintColor = .white
        label.textColor = .white
        deleteButton.contentTintColor = NSColor.white.withAlphaComponent(0.85)
        deleteButton.isHidden = false
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
        icon.contentTintColor = .secondaryLabelColor
        label.textColor = .labelColor
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.isHidden = true
    }
    override func mouseDown(with event: NSEvent) {
        onSelect?(query)
    }
    @objc private func deleteClicked() {
        onDelete?(query)
    }
}

final class HistoryDropdownPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }
}

final class HistoryDropdown {
    let panel = HistoryDropdownPanel()
    private let rootView: NSView
    private let glassContent: NSView
    private let fallbackSurface: PopoverSurfaceView?
    private let stack = NSStackView()
    var isVisible: Bool { panel.isVisible }
    var onSelect: ((String) -> Void)?
    var onDelete: ((String) -> Void)?

    init() {
        let container = makeGlassContainer(cornerRadius: 14)
        rootView = container.root
        glassContent = container.content
        rootView.autoresizingMask = [.width, .height]

        let host: NSView
        if #available(macOS 26.0, *) {
            fallbackSurface = nil
            host = glassContent
        } else {
            let surface = PopoverSurfaceView()
            surface.wantsLayer = true
            surface.autoresizingMask = [.width, .height]
            glassContent.addSubview(surface)
            fallbackSurface = surface
            host = surface
        }

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -6)
        ])
        panel.contentView = rootView
    }

    func show(below anchorView: NSView, in parentWindow: NSWindow, history: [String]) {
        for subview in stack.arrangedSubviews {
            stack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        if history.isEmpty {
            let emptyBox = NSView()
            emptyBox.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: "暂无搜索历史")
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            emptyBox.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: emptyBox.leadingAnchor, constant: 10),
                label.centerYAnchor.constraint(equalTo: emptyBox.centerYAnchor),
                emptyBox.heightAnchor.constraint(equalToConstant: 30)
            ])
            stack.addArrangedSubview(emptyBox)
            emptyBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            let headerBox = NSView()
            headerBox.translatesAutoresizingMaskIntoConstraints = false
            let header = NSTextField(labelWithString: "最近搜索")
            header.font = .systemFont(ofSize: 11, weight: .semibold)
            header.textColor = .tertiaryLabelColor
            header.translatesAutoresizingMaskIntoConstraints = false
            headerBox.addSubview(header)
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: headerBox.leadingAnchor, constant: 10),
                header.centerYAnchor.constraint(equalTo: headerBox.centerYAnchor),
                headerBox.heightAnchor.constraint(equalToConstant: 22)
            ])
            stack.addArrangedSubview(headerBox)
            headerBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            for query in history {
                let row = HistoryRowView(query: query)
                row.translatesAutoresizingMaskIntoConstraints = false
                row.onSelect = { [weak self] q in self?.onSelect?(q) }
                row.onDelete = { [weak self] q in self?.onDelete?(q) }
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                row.heightAnchor.constraint(equalToConstant: 30).isActive = true
            }
        }
        let height = CGFloat(12 + (history.isEmpty ? 30 : 22 + history.count * 30))
        let rectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let rectOnScreen = parentWindow.convertToScreen(rectInWindow)
        let width = min(max(rectOnScreen.width, 260), 380)
        rootView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        fallbackSurface?.frame = glassContent.bounds
        panel.setFrame(NSRect(x: rectOnScreen.minX, y: rectOnScreen.minY - 6 - height, width: width, height: height), display: true)
        panel.invalidateShadow()
        if panel.parent !== parentWindow {
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func apply(intensity: GlassIntensity) {
        applyGlassStyle(intensity, to: rootView, interactive: false)
    }

    func hide() {
        if let parent = panel.parent {
            parent.removeChildWindow(panel)
        }
        panel.orderOut(nil)
    }
}

final class ContentToggleButton: NSButton {
    var isOn = false {
        didSet {
            setAccessibilityValue(isOn ? 1 : 0)
            needsDisplay = true
            updateColors()
        }
    }
    var onToggle: ((Bool) -> Void)?
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "正文")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        wantsLayer = true
        setAccessibilityLabel("检索正文")
        target = self
        action = #selector(clicked)

        let sym = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        if let img = sym?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)) {
            iconView.image = img
        }
        textLabel.font = .systemFont(ofSize: 12, weight: .medium)
        textLabel.maximumNumberOfLines = 1
        textLabel.usesSingleLineMode = true

        let row = NSStackView(views: [iconView, textLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14)
        ])
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 11
        layer?.borderWidth = 0
        if isOn {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        updateColors()
    }
    private func updateColors() {
        let color: NSColor = isOn ? .controlAccentColor : .secondaryLabelColor
        iconView.contentTintColor = color
        textLabel.textColor = color
    }
    @objc private func clicked() {
        isOn.toggle()
        onToggle?(isOn)
    }
}

enum FileKindIcons {
    private static let cache: [SearchFileKind: NSImage] = {
        let specs: [(SearchFileKind, String, NSColor)] = [
            (.folder, "folder.fill", .systemBlue),
            (.word, "doc.text.fill", .systemBlue),
            (.spreadsheet, "tablecells.fill", .systemGreen),
            (.presentation, "play.rectangle.fill", .systemOrange),
            (.pdf, "doc.richtext.fill", .systemRed),
            (.image, "photo.fill", .systemPurple),
            (.text, "doc.plaintext", .systemTeal),
            (.archive, "archivebox.fill", .systemBrown),
            (.audio, "music.note", .systemPink),
            (.video, "film.fill", .systemIndigo),
            (.other, "doc.fill", .secondaryLabelColor)
        ]
        var result = [SearchFileKind: NSImage]()
        for (kind, symbol, color) in specs {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                img.isTemplate = false
                result[kind] = img
            }
        }
        return result
    }()
    static func icon(for kind: SearchFileKind) -> NSImage? {
        cache[kind]
    }
}

final class PillBadgeView: NSView {
    var isLocal: Bool {
        didSet {
            if oldValue != isLocal { needsDisplay = true }
        }
    }
    init(isLocal: Bool) {
        self.isLocal = isLocal
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 5
        layer?.backgroundColor = (isLocal ? NSColor.controlAccentColor.withAlphaComponent(0.14) : NSColor.systemOrange.withAlphaComponent(0.16)).cgColor
    }
}

final class SourceCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("sourceCell")
    private let badge = PillBadgeView(isLocal: true)
    private let label = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2)
        ])
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(source: String) {
        let isLocal = source == "本地"
        badge.isLocal = isLocal
        label.stringValue = source
        label.textColor = isLocal ? .controlAccentColor : .systemOrange
        toolTip = source
    }
}

final class NameCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("nameCell")
    private let iconView = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let excerptField = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        iconView.translatesAutoresizingMaskIntoConstraints = false
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.maximumNumberOfLines = 1
        nameField.usesSingleLineMode = true
        nameField.cell?.truncatesLastVisibleLine = true
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        excerptField.lineBreakMode = .byTruncatingTail
        excerptField.maximumNumberOfLines = 1
        excerptField.usesSingleLineMode = true
        excerptField.cell?.truncatesLastVisibleLine = true
        excerptField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [nameField, excerptField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            excerptField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(icon: NSImage?, name: NSAttributedString, snippet: NSAttributedString?, tooltip: String) {
        iconView.image = icon
        nameField.attributedStringValue = name
        if let snippet = snippet {
            excerptField.attributedStringValue = snippet
            excerptField.isHidden = false
        } else {
            excerptField.stringValue = ""
            excerptField.isHidden = true
        }
        toolTip = tooltip
    }
}

final class SimpleTextCellView: NSTableCellView {
    let field = NSTextField(labelWithString: "")
    init(reuseID: NSUserInterfaceItemIdentifier, font: NSFont, alignment: NSTextAlignment, lineBreak: NSLineBreakMode) {
        super.init(frame: .zero)
        identifier = reuseID
        field.font = font
        field.textColor = .secondaryLabelColor
        field.alignment = alignment
        field.lineBreakMode = lineBreak
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.cell?.truncatesLastVisibleLine = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var window: NSWindow!
    let search = NSSearchField()
    let clearSearchButton = NSButton()
    var searchCapsule: NSView!
    var rootBackdropView: NSVisualEffectView?
    var interactiveGlassViews = [NSView]()
    var staticGlassViews = [NSView]()
    var searchDebounceTimer: Timer?
    let actionButton = NSButton()
    let actionMenu = NSMenu()
    let historyDropdown = HistoryDropdown()
    var clickMonitor: Any?
    var searchHistory = [String]()
    var pinnedPaths = [String]()
    var recentOpenedPaths = [String]()
    var pinMenuItem: NSMenuItem?
    let scopeControl = NSPopUpButton(frame: .zero, pullsDown: false)
    let kindControl = NSPopUpButton(frame: .zero, pullsDown: false)
    let contentButton = ContentToggleButton()
    let table = SearchTable()
    var isDraggingResults = false
    var filterAfterDrag = false
    var previewURL: NSURL?
    let info = NSTextField(labelWithString: "正在载入本地索引…")
    let progress = NSTextField(labelWithString: "")
    var paths = [String]()
    var entries = [SearchEntry]()
    var activeSearch: SearchCancellation?
    var metadata = [String: IndexedFileMetadata]()
    var indexLoadGeneration = 0
    var localWatcher: LocalFSEventsWatcher?
    let diskPersistQueue = DispatchQueue(label: "org.everythingmac.indexpersist", qos: .utility)
    var pendingDiskDelta = LocalIndexDelta()
    var diskPersistWorkItem: DispatchWorkItem?
    var pendingContentUpserts = Set<String>()
    var pendingContentDeletes = Set<String>()
    var pendingContentDeletePrefixes = Set<String>()
    var contentUpdateProcess: Process?
    var contentUpdateWorkItem: DispatchWorkItem?
    var sourceByPath = [String: String]()
    var sourceIDByPath = [String: String]()
    var sourceSummaries = [[String: Any]]()
    var indexIsRunning = false
    var scannerProgress = ""
    let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
    var matches = [String]()
    var snippets = [String: String]()
    var contentWarnings = [String: String]()
    var displayTerms = [String]()
    var displayPathTerms = [String]()
    var hasActiveQuery = false
    var contentError: String?
    var contentRefreshTracker = ContentRefreshTracker()
    var stamp = ""
    var loading = false
    var generation = 0
    var timer: Timer?
    var process: Process?
    var shortcut: GlobalShortcut?
    var shortcutSettings: AppSettings?
    var statusItem: NSStatusItem?
    var instanceLock: Int32 = -1
    var showObserver: NSObjectProtocol?
    let queue = DispatchQueue(label: "local.search", qos: .userInitiated)
    let homePath = FileManager.default.homeDirectoryForCurrentUser.path
    var base: URL { Bundle.main.bundleURL.deletingLastPathComponent() }
    var data: URL {
        #if TESTING_UI
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["EVERYTHING_TEST_DATA"]!)
        #else
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EverythingMac")
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--refresh-only") {
            NSApp.setActivationPolicy(.prohibited)
            let p = Process()
            p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("Indexer")
            p.terminationHandler = { _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
            process = p
            do { try p.run() } catch { NSApp.terminate(nil) }
            return
        }
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        instanceLock = Darwin.open(data.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        if instanceLock < 0 || flock(instanceLock, LOCK_EX | LOCK_NB) != 0 {
            if !CommandLine.arguments.contains("--background-agent") {
                DistributedNotificationCenter.default().postNotificationName(Notification.Name("org.everythingmac.show"), object: nil, userInfo: nil, deliverImmediately: true)
            }
            NSApp.terminate(nil)
            return
        }
        showObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("org.everythingmac.show"), object: nil, queue: .main) { [weak self] _ in self?.showSearch() }
        if let url = Bundle.main.url(forResource: "EverythingIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) { NSApp.applicationIconImage = icon }
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "everything")
        appMenu.addItem(withTitle: "打开搜索", action: #selector(showSearch), keyEquivalent: "")
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(showAppSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(withTitle: "隐藏everything", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出everything", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        editMenu.addItem(.separator())
        for (title, key) in [("聚焦搜索", "f"), ("定位搜索框", "l")] {
            let item = editMenu.addItem(withTitle: title, action: #selector(focusSearch), keyEquivalent: key)
            item.target = self
        }
        editItem.submenu = editMenu
        menu.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "前置全部窗口", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
        window = SearchWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        (window as? SearchWindow)?.previewOwner = self
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = "everything · 本地与共享盘"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.minSize = NSSize(width: 780, height: 460)
        let rootBackdrop = NSVisualEffectView()
        rootBackdrop.blendingMode = .behindWindow
        rootBackdrop.state = .active
        rootBackdrop.autoresizingMask = [.width, .height]
        rootBackdropView = rootBackdrop
        window.contentView = rootBackdrop
        let view = rootBackdrop

        let topContainer: NSView
        let topContent: NSView
        if #available(macOS 26.0, *) {
            let glassGroup = NSGlassEffectContainerView()
            glassGroup.spacing = 10
            let host = NSView()
            glassGroup.contentView = host
            topContainer = glassGroup
            topContent = host
        } else {
            let host = NSView()
            topContainer = host
            topContent = host
        }
        let (searchGlass, searchContent) = makeGlassContainer(cornerRadius: 18, interactive: true)
        searchCapsule = searchGlass
        let (controlsGlass, controlsContent) = makeGlassContainer(cornerRadius: 18, interactive: true)
        let (bottomGlass, bottomContent) = makeGlassContainer(cornerRadius: 15, interactive: false)
        interactiveGlassViews = [searchGlass, controlsGlass]
        staticGlassViews = [bottomGlass]
        applyGlassIntensity(GlassIntensity.load())

        search.isBordered = false
        search.isBezeled = false
        search.drawsBackground = false
        search.focusRingType = .none
        (search.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        (search.cell as? NSSearchFieldCell)?.cancelButtonCell = nil
        search.font = .systemFont(ofSize: 14)

        if let xImg = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清空搜索")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)) {
            clearSearchButton.image = xImg
            clearSearchButton.title = ""
        } else {
            clearSearchButton.title = "×"
        }
        clearSearchButton.isBordered = false
        clearSearchButton.contentTintColor = .secondaryLabelColor
        clearSearchButton.toolTip = "清空搜索"
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearchField)
        clearSearchButton.isHidden = true
        search.placeholderString = "搜索文件、拼音首字母、path:目录、-排除…"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchHistory = SearchHistory.load()
        pinnedPaths = PinnedItems.load()
        recentOpenedPaths = RecentOpened.load()

        if let dots = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "操作")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)) {
            actionButton.image = dots
        } else {
            actionButton.title = "⋯"
        }
        actionButton.isBordered = false
        actionButton.title = ""
        actionButton.target = self
        actionButton.action = #selector(showActionMenu(_:))
        actionButton.setAccessibilityLabel("操作菜单")
        actionButton.toolTip = "刷新索引、清空历史或打开设置"
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionMenu.autoenablesItems = false
        rebuildActionMenu()

        historyDropdown.onSelect = { [weak self] query in
            guard let self = self else { return }
            self.search.stringValue = query
            self.clearSearchButton.isHidden = query.isEmpty
            self.recordCurrentSearch()
            self.hideHistoryDropdown()
            self.filter()
            self.focusSearch()
        }
        historyDropdown.onDelete = { [weak self] query in
            guard let self = self else { return }
            self.searchHistory = SearchHistory.remove(query, from: self.searchHistory)
            SearchHistory.save(self.searchHistory)
            self.rebuildActionMenu()
            self.showHistoryDropdown()
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self = self else { return event }
            if event.window === self.window {
                let pt = self.searchCapsule.convert(event.locationInWindow, from: nil)
                if self.searchCapsule.bounds.contains(pt) {
                    let clearPt = self.clearSearchButton.convert(event.locationInWindow, from: nil)
                    let onClear = !self.clearSearchButton.isHidden && self.clearSearchButton.bounds.contains(clearPt)
                    if !onClear {
                        DispatchQueue.main.async {
                            if self.window.firstResponder !== self.search.currentEditor() {
                                self.window.makeFirstResponder(self.search)
                            }
                            self.showHistoryDropdown()
                        }
                    }
                } else {
                    self.hideHistoryDropdown()
                }
            } else if event.window !== self.historyDropdown.panel {
                self.hideHistoryDropdown()
            }
            return event
        }
        scopeControl.isBordered = false
        scopeControl.addItem(withTitle: "全部")
        scopeControl.target = self
        scopeControl.action = #selector(filtersChanged)
        scopeControl.setAccessibilityLabel("搜索范围")
        scopeControl.toolTip = "按位置筛选，可与关键词和文件类型组合使用"
        scopeControl.setContentHuggingPriority(.required, for: .horizontal)
        kindControl.isBordered = false
        kindControl.addItems(withTitles: SearchFileKind.allCases.map(\.title))
        kindControl.target = self
        kindControl.action = #selector(filtersChanged)
        kindControl.setAccessibilityLabel("文件类型")
        kindControl.toolTip = "按文件扩展名筛选；文件夹单独分类"
        kindControl.setContentHuggingPriority(.required, for: .horizontal)
        let savedKind = SearchFileKind(rawValue: UserDefaults.standard.string(forKey: "searchFileKind") ?? "") ?? .all
        kindControl.selectItem(at: SearchFileKind.allCases.firstIndex(of: savedKind) ?? 0)
        contentButton.isOn = UserDefaults.standard.bool(forKey: "searchContent")
        contentButton.onToggle = { [weak self] _ in self?.filtersChanged() }
        contentButton.toolTip = "文件名包含全部词，或正文包含全部词；适用当前范围和类型筛选"
        contentButton.setContentHuggingPriority(.required, for: .horizontal)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 56, left: 0, bottom: 48, right: 0)
        scroll.scrollerInsets = NSEdgeInsets(top: 56, left: 0, bottom: 48, right: 0)
        let colSpecs: [(String, String, CGFloat, CGFloat, CGFloat)] = [
            ("source", "来源", 82.0, 68.0, 110.0),
            ("name", "名称", 300.0, 180.0, 1000.0),
            ("modified", "修改日期", 126.0, 118.0, 145.0),
            ("size", "大小", 76.0, 64.0, 96.0),
            ("path", "路径", 320.0, 160.0, 2000.0)
        ]
        for (id, label, width, minW, maxW) in colSpecs {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = label
            col.width = width
            col.minWidth = minW
            col.maxWidth = maxW
            col.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id != "modified" && id != "size")
            if id == "size" { col.headerCell.alignment = .right }
            table.addTableColumn(col)
        }
        table.delegate = self
        table.dataSource = self
        if let key = UserDefaults.standard.string(forKey: "sortColumn"), ["source", "name", "modified", "size", "path"].contains(key) {
            table.sortDescriptors = [NSSortDescriptor(key: key, ascending: UserDefaults.standard.bool(forKey: "sortAscending"))]
        }
        table.backgroundColor = .clear
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.headerView?.wantsLayer = true
        table.headerView?.layer?.backgroundColor = NSColor.clear.cgColor
        table.allowsMultipleSelection = true
        table.intercellSpacing = NSSize(width: 8, height: 1)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.sizeToFit()
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.rowHeight = 36
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.previewAction = { [weak self] in self?.togglePreview() }
        table.copyAction = { [weak self] in self?.copySelectedFiles() }
        table.deleteAction = { [weak self] in self?.deleteSelectedFiles() }
        table.openAction = { [weak self] in self?.openSelected() }
        table.focusSearchAction = { [weak self] in self?.focusSearch() }
        table.escapeAction = { [weak self] in self?.handleEscape() }
        table.prepareMenuAction = { [weak self] in
            guard let self = self else { return }
            let selected = self.selectedPaths
            let pinnedSet = Set(self.pinnedPaths)
            let allPinned = !selected.isEmpty && selected.allSatisfy { pinnedSet.contains($0) }
            self.pinMenuItem?.title = allPinned ? "取消置顶收藏" : "置顶收藏"
            self.pinMenuItem?.image = NSImage(systemSymbolName: allPinned ? "star.slash" : "star", accessibilityDescription: nil)
        }
        let resultMenu = NSMenu()
        let copyItem = resultMenu.addItem(withTitle: "拷贝", action: #selector(SearchTable.copy(_:)), keyEquivalent: "")
        copyItem.target = table
        copyItem.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        resultMenu.addItem(.separator())
        let revealItem = resultMenu.addItem(withTitle: "在 Finder 中定位", action: #selector(revealSelected), keyEquivalent: "")
        revealItem.target = self
        revealItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        let pathItem = resultMenu.addItem(withTitle: "拷贝路径", action: #selector(copySelectedPath), keyEquivalent: "")
        pathItem.target = self
        pathItem.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        let pinItem = resultMenu.addItem(withTitle: "置顶收藏", action: #selector(togglePinSelected), keyEquivalent: "")
        pinItem.target = self
        pinItem.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        pinMenuItem = pinItem
        resultMenu.addItem(.separator())
        let deleteItem = resultMenu.addItem(withTitle: "移到废纸篓…", action: #selector(SearchTable.deleteSelected(_:)), keyEquivalent: "")
        deleteItem.target = table
        deleteItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        table.menu = resultMenu
        scroll.documentView = table

        info.font = .systemFont(ofSize: 11.5)
        info.textColor = .labelColor.withAlphaComponent(0.8)
        info.maximumNumberOfLines = 1
        info.usesSingleLineMode = true
        info.setContentHuggingPriority(.required, for: .horizontal)
        info.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        progress.font = .systemFont(ofSize: 11.5)
        progress.textColor = .secondaryLabelColor
        progress.lineBreakMode = .byTruncatingTail
        progress.maximumNumberOfLines = 1
        progress.usesSingleLineMode = true
        progress.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let hints = NSTextField(labelWithString: "空格 预览 · ⏎ 打开 · ⌘C 复制 · ⌘⌫ 删除")
        hints.font = .systemFont(ofSize: 11)
        hints.textColor = .tertiaryLabelColor
        hints.maximumNumberOfLines = 1
        hints.usesSingleLineMode = true
        hints.setContentHuggingPriority(.required, for: .horizontal)
        hints.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        func makeHairline() -> NSBox {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            return line
        }
        let div1 = makeHairline()
        let div2 = makeHairline()
        let div3 = makeHairline()

        // Add scroll first so floating Liquid Glass capsules sit above and refract scrolling rows.
        for item in [scroll, topContainer, bottomGlass] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        for item in [searchGlass, controlsGlass] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            topContent.addSubview(item)
        }
        let searchIcon = NSImageView()
        if let mag = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)) {
            searchIcon.image = mag
            searchIcon.contentTintColor = .secondaryLabelColor
        }
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchContent.addSubview(searchIcon)
        search.translatesAutoresizingMaskIntoConstraints = false
        searchContent.addSubview(search)
        clearSearchButton.translatesAutoresizingMaskIntoConstraints = false
        searchContent.addSubview(clearSearchButton)
        for item in [scopeControl, div1, kindControl, div2, contentButton, div3, actionButton] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            controlsContent.addSubview(item)
        }
        for item in [info, progress, hints] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            bottomContent.addSubview(item)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            topContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            topContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 78),
            topContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            topContainer.heightAnchor.constraint(equalToConstant: 36),

            searchGlass.leadingAnchor.constraint(equalTo: topContent.leadingAnchor),
            searchGlass.topAnchor.constraint(equalTo: topContent.topAnchor),
            searchGlass.bottomAnchor.constraint(equalTo: topContent.bottomAnchor),

            searchIcon.leadingAnchor.constraint(equalTo: searchContent.leadingAnchor, constant: 12),
            searchIcon.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 15),
            searchIcon.heightAnchor.constraint(equalToConstant: 15),

            search.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            search.trailingAnchor.constraint(equalTo: clearSearchButton.leadingAnchor, constant: -4),
            search.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),

            clearSearchButton.trailingAnchor.constraint(equalTo: searchContent.trailingAnchor, constant: -8),
            clearSearchButton.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),
            clearSearchButton.widthAnchor.constraint(equalToConstant: 22),
            clearSearchButton.heightAnchor.constraint(equalToConstant: 22),

            controlsGlass.leadingAnchor.constraint(equalTo: searchGlass.trailingAnchor, constant: 10),
            controlsGlass.trailingAnchor.constraint(equalTo: topContent.trailingAnchor),
            controlsGlass.topAnchor.constraint(equalTo: topContent.topAnchor),
            controlsGlass.bottomAnchor.constraint(equalTo: topContent.bottomAnchor),

            scopeControl.leadingAnchor.constraint(equalTo: controlsContent.leadingAnchor, constant: 10),
            scopeControl.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            scopeControl.widthAnchor.constraint(lessThanOrEqualToConstant: 115),

            div1.leadingAnchor.constraint(equalTo: scopeControl.trailingAnchor, constant: 6),
            div1.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            div1.widthAnchor.constraint(equalToConstant: 1),
            div1.heightAnchor.constraint(equalToConstant: 14),

            kindControl.leadingAnchor.constraint(equalTo: div1.trailingAnchor, constant: 6),
            kindControl.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            kindControl.widthAnchor.constraint(lessThanOrEqualToConstant: 132),

            div2.leadingAnchor.constraint(equalTo: kindControl.trailingAnchor, constant: 6),
            div2.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            div2.widthAnchor.constraint(equalToConstant: 1),
            div2.heightAnchor.constraint(equalToConstant: 14),

            contentButton.leadingAnchor.constraint(equalTo: div2.trailingAnchor, constant: 6),
            contentButton.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            contentButton.widthAnchor.constraint(equalToConstant: 62),
            contentButton.heightAnchor.constraint(equalToConstant: 24),

            div3.leadingAnchor.constraint(equalTo: contentButton.trailingAnchor, constant: 6),
            div3.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            div3.widthAnchor.constraint(equalToConstant: 1),
            div3.heightAnchor.constraint(equalToConstant: 14),

            actionButton.leadingAnchor.constraint(equalTo: div3.trailingAnchor, constant: 4),
            actionButton.trailingAnchor.constraint(equalTo: controlsContent.trailingAnchor, constant: -8),
            actionButton.centerYAnchor.constraint(equalTo: controlsContent.centerYAnchor),
            actionButton.widthAnchor.constraint(equalToConstant: 28),
            actionButton.heightAnchor.constraint(equalToConstant: 24),

            bottomGlass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            bottomGlass.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            bottomGlass.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            bottomGlass.heightAnchor.constraint(equalToConstant: 30),

            info.leadingAnchor.constraint(equalTo: bottomContent.leadingAnchor, constant: 14),
            info.centerYAnchor.constraint(equalTo: bottomContent.centerYAnchor),

            progress.leadingAnchor.constraint(equalTo: info.trailingAnchor, constant: 12),
            progress.centerYAnchor.constraint(equalTo: bottomContent.centerYAnchor),

            hints.leadingAnchor.constraint(greaterThanOrEqualTo: progress.trailingAnchor, constant: 16),
            hints.trailingAnchor.constraint(equalTo: bottomContent.trailingAnchor, constant: -14),
            hints.centerYAnchor.constraint(equalTo: bottomContent.centerYAnchor)
        ])
        window.center()
        window.setFrameAutosaveName("EverythingMainWindow")
        installBackgroundControls()
        if UserDefaults.standard.object(forKey: "scheduleInitialized") == nil {
            UserDefaults.standard.set(true, forKey: "autoRefresh")
            UserDefaults.standard.set(true, forKey: "startAtLogin")
            UserDefaults.standard.set(12, forKey: "refreshHour")
            UserDefaults.standard.set(30, forKey: "refreshMinute")
            UserDefaults.standard.set(true, forKey: "scheduleInitialized")
        }
        #if !TESTING_UI
        configureAgents()
        #endif
        if CommandLine.arguments.contains("--background-agent") {
            NSApp.setActivationPolicy(.accessory)
        } else { showSearch() }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        let index = data.appendingPathComponent("index.json")
        let modified = (try? index.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        #if !TESTING_UI
        localWatcher = LocalFSEventsWatcher(home: homePath) { [weak self] delta in
            DispatchQueue.main.async { self?.applyLocalDelta(delta) }
        }
        localWatcher?.start()
        if modified == nil || Date().timeIntervalSince(modified!) > 86400 { refreshIndex() }
        #endif
    }
    @discardableResult func configureAgents() -> Bool {
        let defaults = UserDefaults.standard
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch { return false }
        let definitions: [(String, Bool, [String: Any])] = [
            ("org.everythingmac.refresh", defaults.bool(forKey: "autoRefresh"), ["ProgramArguments": [Bundle.main.resourceURL!.appendingPathComponent("Indexer").path], "StartCalendarInterval": ["Hour": defaults.integer(forKey: "refreshHour"), "Minute": defaults.integer(forKey: "refreshMinute")]]),
            ("org.everythingmac.login", defaults.bool(forKey: "startAtLogin"), ["ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath, "--args", "--background-agent"], "RunAtLoad": true])
        ]
        var success = true
        func launchctl(_ arguments: [String]) -> Bool {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = arguments
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
        }
        for (label, enabled, definition) in definitions {
            let file = directory.appendingPathComponent(label + ".plist")
            var content = definition; content["Label"] = label
            guard let plist = try? PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0) else { success = false; continue }
            let previous = try? Data(contentsOf: file)
            if enabled, let previous = previous,
               let prior = try? PropertyListSerialization.propertyList(from: previous, options: [], format: nil) as? NSDictionary,
               prior.isEqual(to: content), launchctl(["print", "gui/\(getuid())/\(label)"]) { continue }
            if previous != nil { _ = launchctl(["bootout", "gui/\(getuid())", file.path]); try? FileManager.default.removeItem(at: file) }
            if enabled {
                do {
                    try plist.write(to: file, options: .atomic)
                    if !launchctl(["bootstrap", "gui/\(getuid())", file.path]) { success = false; try? FileManager.default.removeItem(at: file) }
                } catch { success = false }
            }
        }
        return success
    }
    func installBackgroundControls() {
        let shortcut = GlobalShortcut()
        shortcut.action = { [weak self] in self?.showSearch() }
        self.shortcut = shortcut
        #if !TESTING_UI
        shortcut.resume()
        #endif
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "everything")?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.08, alpha: 1)]))
        icon?.isTemplate = false
        statusItem?.button?.image = icon
        statusItem?.button?.toolTip = "everything · " + shortcut.label
        let menu = NSMenu()
        let show = NSMenuItem(title: "打开 everything", action: #selector(showSearch), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let settings = NSMenuItem(title: "设置…", action: #selector(showAppSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 everything", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        statusItem?.menu = menu
    }
    @objc func showAppSettings() {
        guard let shortcut = shortcut else { return }
        if shortcutSettings == nil {
            shortcutSettings = AppSettings(shortcut: shortcut)
            shortcutSettings?.dataURL = data
            shortcutSettings?.saveOptions = { [weak self] disabled, daily, login, hour, minute in
                guard let self = self else { return "设置窗口已失效，请重新打开。" }
                let changed = SharedSources.readDisabled(in: self.data) != disabled
                do { try SharedSources.saveDisabled(disabled, in: self.data) } catch { return "共享盘选择保存失败：" + error.localizedDescription }
                let defaults = UserDefaults.standard
                defaults.set(daily, forKey: "autoRefresh"); defaults.set(login, forKey: "startAtLogin")
                defaults.set(hour, forKey: "refreshHour"); defaults.set(minute, forKey: "refreshMinute")
                self.lastKey = ""; self.poll()
                #if !TESTING_UI
                if !self.configureAgents() { return "设置已保存，但自动任务启用失败，请检查登录项权限。" }
                if changed { self.refreshIndex() }
                #endif
                return nil
            }
            shortcutSettings?.changed = { [weak self] in
                guard let self = self else { return }
                self.statusItem?.button?.toolTip = "everything · " + (self.shortcut?.label ?? "")
            }
            shortcutSettings?.glassChanged = { [weak self] intensity in
                self?.applyGlassIntensity(intensity)
            }
        }
        shortcutSettings?.show()
    }
    func applyGlassIntensity(_ intensity: GlassIntensity) {
        if let backdrop = rootBackdropView {
            switch intensity {
            case .clear: backdrop.material = .popover
            case .regular: backdrop.material = .hudWindow
            case .soft: backdrop.material = .underWindowBackground
            }
        }
        for v in interactiveGlassViews { applyGlassStyle(intensity, to: v, interactive: true) }
        for v in staticGlassViews { applyGlassStyle(intensity, to: v, interactive: false) }
        historyDropdown.apply(intensity: intensity)
    }
    @objc func showSearch() {
        guard window != nil else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(search)
        search.currentEditor()?.selectAll(nil)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        localWatcher?.stop()
        diskPersistWorkItem?.cancel()
        contentUpdateWorkItem?.cancel()
        searchDebounceTimer?.invalidate()
        searchDebounceTimer = nil
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSearch(); return true
    }
    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard matches.indices.contains(row) else { return nil }
        return NSURL(fileURLWithPath: matches[row])
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        recordCurrentSearch()
        isDraggingResults = true
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDraggingResults = false
        if filterAfterDrag {
            filterAfterDrag = false
            filter()
        }
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = matches[row]
        let source = sourceByPath[p] ?? "本地"
        let colID = tableColumn?.identifier.rawValue ?? "path"
        let isDirectory = metadata[p]?.directory == true

        switch colID {
        case "source":
            let cell = (tableView.makeView(withIdentifier: SourceCellView.reuseID, owner: self) as? SourceCellView) ?? SourceCellView()
            cell.configure(source: source)
            return cell

        case "name":
            let cell = (tableView.makeView(withIdentifier: NameCellView.reuseID, owner: self) as? NameCellView) ?? NameCellView()
            let fileName = (p as NSString).lastPathComponent
            let kind = SearchFileKind.classify(name: fileName, isDirectory: isDirectory)
            let font = NSFont.systemFont(ofSize: 13)
            let highlighted = SearchHighlight.attributed(fileName, terms: displayTerms, font: font)
            let displayName: NSAttributedString
            if pinnedPaths.contains(p) {
                let prefixed = NSMutableAttributedString(string: "★ ", attributes: [.font: font, .foregroundColor: NSColor.systemOrange])
                prefixed.append(highlighted)
                displayName = prefixed
            } else if !hasActiveQuery && recentOpenedPaths.contains(p) {
                let prefixed = NSMutableAttributedString(string: "最近 · ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
                prefixed.append(highlighted)
                displayName = prefixed
            } else {
                displayName = highlighted
            }
            if let snippet = snippets[p] {
                let excerpt = SearchHighlight.attributed(snippet, terms: displayTerms, font: .systemFont(ofSize: 11.5), secondary: true)
                let tip = p + "\n" + snippet + (contentWarnings[p].map { $0.isEmpty ? "" : "\n" + $0 } ?? "")
                cell.configure(icon: FileKindIcons.icon(for: kind), name: displayName, snippet: excerpt, tooltip: tip)
            } else {
                cell.configure(icon: FileKindIcons.icon(for: kind), name: displayName, snippet: nil, tooltip: p)
            }
            return cell

        case "modified":
            let reuseID = NSUserInterfaceItemIdentifier("modifiedCell")
            let cell = (tableView.makeView(withIdentifier: reuseID, owner: self) as? SimpleTextCellView)
                ?? SimpleTextCellView(reuseID: reuseID, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), alignment: .left, lineBreak: .byTruncatingTail)
            let value = metadata[p]?.modified.map { dateFormat.string(from: Date(timeIntervalSince1970: $0)) } ?? "待刷新"
            cell.field.stringValue = value
            cell.toolTip = value
            return cell

        case "size":
            let reuseID = NSUserInterfaceItemIdentifier("sizeCell")
            let cell = (tableView.makeView(withIdentifier: reuseID, owner: self) as? SimpleTextCellView)
                ?? SimpleTextCellView(reuseID: reuseID, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), alignment: .right, lineBreak: .byTruncatingTail)
            let value: String
            if isDirectory { value = "—" }
            else if let bytes = metadata[p]?.size {
                value = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            } else { value = "待刷新" }
            cell.field.stringValue = value
            cell.toolTip = value
            return cell

        default:
            let reuseID = NSUserInterfaceItemIdentifier("pathCell")
            let cell = (tableView.makeView(withIdentifier: reuseID, owner: self) as? SimpleTextCellView)
                ?? SimpleTextCellView(reuseID: reuseID, font: .systemFont(ofSize: 12), alignment: .left, lineBreak: .byTruncatingMiddle)
            let parent = (p as NSString).deletingLastPathComponent
            let shortParent = PathDisplay.shorten(parent, home: homePath)
            if !displayPathTerms.isEmpty {
                cell.field.attributedStringValue = SearchHighlight.attributed(shortParent, terms: displayPathTerms, font: .systemFont(ofSize: 12), secondary: true)
            } else {
                cell.field.stringValue = shortParent
                cell.field.textColor = .secondaryLabelColor
            }
            cell.toolTip = p
            return cell
        }
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = GlassTableRowView()
        rv.isAlternateRow = (row % 2 == 1)
        return rv
    }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        if let rv = rowView as? GlassTableRowView {
            rv.isAlternateRow = (row % 2 == 1)
        }
    }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        matches.indices.contains(row) && snippets[matches[row]] != nil ? 54 : 36
    }
    func controlTextDidChange(_ obj: Notification) {
        hideHistoryDropdown()
        clearSearchButton.isHidden = search.stringValue.isEmpty
        searchDebounceTimer?.invalidate()
        searchDebounceTimer = nil
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if contentButton.isOn && !query.isEmpty {
            searchDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                self?.filter()
            }
        } else {
            filter()
        }
    }
    @objc func clearSearchField() {
        search.currentEditor()?.string = ""
        search.stringValue = ""
        clearSearchButton.isHidden = true
        hideHistoryDropdown()
        filter()
        focusSearch()
    }
    func controlTextDidEndEditing(_ obj: Notification) { recordCurrentSearch() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)) {
            hideHistoryDropdown()
            recordCurrentSearch()
            if !matches.isEmpty {
                window.makeFirstResponder(table)
                if table.selectedRowIndexes.isEmpty {
                    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                }
                table.scrollRowToVisible(table.selectedRow >= 0 ? table.selectedRow : 0)
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            handleEscape()
            return true
        }
        return false
    }
    @objc func focusSearch() {
        guard window != nil else { return }
        window.makeFirstResponder(search)
        search.currentEditor()?.selectAll(nil)
    }
    func handleEscape() {
        if historyDropdown.isVisible {
            hideHistoryDropdown()
            return
        }
        if !search.stringValue.isEmpty {
            search.stringValue = ""
            clearSearchButton.isHidden = true
            filter()
            focusSearch()
        } else {
            recordCurrentSearch()
            window.orderOut(nil)
            NSApp.hide(nil)
        }
    }
    func showHistoryDropdown() {
        guard window != nil, window.isVisible, let anchor = searchCapsule else { return }
        historyDropdown.show(below: anchor, in: window, history: searchHistory)
    }
    func hideHistoryDropdown() {
        historyDropdown.hide()
    }
    func windowDidResignKey(_ notification: Notification) {
        hideHistoryDropdown()
        recordCurrentSearch()
    }
    func windowWillClose(_ notification: Notification) {
        hideHistoryDropdown()
        recordCurrentSearch()
    }
    func windowDidResize(_ notification: Notification) {
        hideHistoryDropdown()
    }
    func rebuildActionMenu() {
        actionMenu.removeAllItems()
        let refreshItem = NSMenuItem(title: "刷新索引", action: #selector(refreshIndex), keyEquivalent: "")
        refreshItem.target = self
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        actionMenu.addItem(refreshItem)
        actionMenu.addItem(.separator())
        let clearHistoryItem = NSMenuItem(title: "清空搜索历史", action: #selector(clearSearchHistory), keyEquivalent: "")
        clearHistoryItem.target = self
        clearHistoryItem.isEnabled = !searchHistory.isEmpty
        clearHistoryItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        actionMenu.addItem(clearHistoryItem)
        let clearRecentItem = NSMenuItem(title: "清空最近打开", action: #selector(clearRecentOpened), keyEquivalent: "")
        clearRecentItem.target = self
        clearRecentItem.isEnabled = !recentOpenedPaths.isEmpty
        clearRecentItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        actionMenu.addItem(clearRecentItem)
        actionMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(showAppSettings), keyEquivalent: "")
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        actionMenu.addItem(settingsItem)
    }
    @objc func showActionMenu(_ sender: NSButton) {
        hideHistoryDropdown()
        rebuildActionMenu()
        actionMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }
    func recordCurrentSearch() {
        let updated = SearchHistory.add(search.stringValue, to: searchHistory)
        guard updated != searchHistory else { return }
        searchHistory = updated
        SearchHistory.save(updated)
        rebuildActionMenu()
    }
    @objc func clearSearchHistory() {
        searchHistory = []
        SearchHistory.save([])
        rebuildActionMenu()
        hideHistoryDropdown()
    }
    @objc func clearRecentOpened() {
        recentOpenedPaths = []
        RecentOpened.save([])
        rebuildActionMenu()
        filter()
    }
    @objc func togglePinSelected() {
        let selected = selectedPaths
        guard !selected.isEmpty else { return }
        pinnedPaths = PinnedItems.toggle(selected, in: pinnedPaths)
        PinnedItems.save(pinnedPaths)
        filter()
    }
    func recordRecentOpened(_ path: String) {
        let updated = RecentOpened.record(path, in: recentOpenedPaths)
        guard updated != recentOpenedPaths else { return }
        recentOpenedPaths = updated
        RecentOpened.save(updated)
        rebuildActionMenu()
        if !hasActiveQuery { filter() }
    }
    var selectedScope: String { scopeControl.indexOfSelectedItem <= 0 ? "" : (scopeControl.titleOfSelectedItem ?? "") }
    var selectedKind: SearchFileKind {
        let index = kindControl.indexOfSelectedItem
        return SearchFileKind.allCases.indices.contains(index) ? SearchFileKind.allCases[index] : .all
    }
    @objc func filtersChanged() {
        UserDefaults.standard.set(contentButton.isOn, forKey: "searchContent")
        UserDefaults.standard.set(selectedScope, forKey: "searchScope")
        UserDefaults.standard.set(selectedKind.rawValue, forKey: "searchFileKind")
        filter()
    }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        if let descriptor = tableView.sortDescriptors.first {
            UserDefaults.standard.set(descriptor.key, forKey: "sortColumn")
            UserDefaults.standard.set(descriptor.ascending, forKey: "sortAscending")
        }
        filter()
    }
    func selectedPreviewURL() -> NSURL? {
        let row = table.selectedRow
        return row >= 0 && row < matches.count ? NSURL(fileURLWithPath: matches[row]) : nil
    }
    func togglePreview() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            window.makeFirstResponder(table)
            return
        }
        guard let url = selectedPreviewURL() else { return }
        recordCurrentSearch()
        previewURL = url
        QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewURL }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        previewURL = selectedPreviewURL()
        if previewURL == nil { panel.orderOut(nil) }
        else { panel.reloadData() }
    }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 49 || event.keyCode == 53 {
            panel.orderOut(nil)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(table)
            return true
        }
        if event.keyCode == 125 || event.keyCode == 126 {
            table.keyDown(with: event)
            return true
        }
        return false
    }
    func filter() {
        searchDebounceTimer?.invalidate()
        searchDebounceTimer = nil
        if isDraggingResults { filterAfterDrag = true; return }
        generation += 1
        let current = generation
        activeSearch?.cancel()
        let cancellation = SearchCancellation()
        activeSearch = cancellation
        let criteria = SearchCriteria(query: search.stringValue, scope: selectedScope, kind: selectedKind)
        let filterLabel = [criteria.scope.isEmpty ? nil : criteria.scope, criteria.kind == .all ? nil : criteria.kind.title].compactMap { $0 }.joined(separator: " / ")
        let snapshot = entries
        let sourceIDs = sourceIDByPath
        let searchContent = contentButton.isOn && !criteria.terms.isEmpty
        let database = data.appendingPathComponent("content.sqlite3")
        let sorting = table.sortDescriptors.first
        let sortKey = sorting?.key
        let ascending = sorting?.ascending ?? true
        let selected = Set(selectedPaths)
        let pinnedOrder = Dictionary(uniqueKeysWithValues: pinnedPaths.enumerated().map { ($1, $0) })
        let recentOrder = Dictionary(uniqueKeysWithValues: recentOpenedPaths.enumerated().map { ($1, $0) })
        let isEmptyQuery = criteria.isEmptyQuery
        let date = stamp
        let sortLabel = sortKey.map { (ResultOrdering.titles[$0] ?? $0) + (ascending ? " ↑" : " ↓") } ?? ""
        info.stringValue = sortLabel.isEmpty ? "正在搜索…" : "正在排序：" + sortLabel
        queue.async {
            guard !cancellation.isCancelled else { return }
            var found = [SearchEntry]()
            for (index, entry) in snapshot.enumerated() {
                if index % 512 == 0 && cancellation.isCancelled { return }
                if criteria.includes(entry) { found.append(entry) }
            }
            var contentHits = [String: ContentSearch.Hit]()
            var errorMessage: String?
            if searchContent {
                do {
                    let eligible = Dictionary(uniqueKeysWithValues: snapshot.lazy.filter { criteria.allows($0) }.compactMap { entry in sourceIDs[entry.path].map { (entry.path, $0) } })
                    contentHits = try ContentSearch.search(database: database, allowedSources: eligible, terms: criteria.terms, excludedTerms: criteria.excludedTerms, isCancelled: { cancellation.isCancelled })
                    let existing = Set(found.map(\.path))
                    found.append(contentsOf: snapshot.filter { contentHits[$0.path] != nil && !existing.contains($0.path) })
                } catch {
                    if cancellation.isCancelled { return }
                    errorMessage = "正文检索不可用：" + error.localizedDescription
                }
            }
            var pinnedMatches = [SearchEntry]()
            var recentMatches = [SearchEntry]()
            var normalMatches = [SearchEntry]()
            for entry in found {
                if pinnedOrder[entry.path] != nil {
                    pinnedMatches.append(entry)
                } else if isEmptyQuery && recentOrder[entry.path] != nil {
                    recentMatches.append(entry)
                } else {
                    normalMatches.append(entry)
                }
            }
            pinnedMatches.sort { (pinnedOrder[$0.path] ?? 0) < (pinnedOrder[$1.path] ?? 0) }
            recentMatches.sort { (recentOrder[$0.path] ?? 0) < (recentOrder[$1.path] ?? 0) }
            let count = pinnedMatches.count + recentMatches.count + normalMatches.count
            let remainingLimit = max(0, 500 - pinnedMatches.count - recentMatches.count)
            let topNormals: [SearchEntry]
            if remainingLimit == 0 {
                topNormals = []
            } else if let key = sortKey {
                guard let selectedTop = ResultOrdering.top(normalMatches, limit: remainingLimit, key: key, ascending: ascending, isCancelled: { cancellation.isCancelled }) else { return }
                topNormals = selectedTop
            } else {
                topNormals = Array(normalMatches.prefix(remainingLimit))
            }
            let ordered = pinnedMatches + recentMatches + topNormals
            guard !cancellation.isCancelled else { return }
            let results = ordered.prefix(500).map(\.path)
            DispatchQueue.main.async {
                guard current == self.generation else { return }
                if self.isDraggingResults { self.filterAfterDrag = true; return }
                self.matches = results
                self.snippets = contentHits.mapValues(\.snippet)
                self.contentWarnings = contentHits.mapValues(\.warning)
                self.displayTerms = criteria.terms
                self.displayPathTerms = criteria.pathTerms
                self.hasActiveQuery = !isEmptyQuery
                self.contentError = errorMessage
                self.showSourceSummary()
                self.table.reloadData()
                self.table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<results.count))
                let selectedRows = IndexSet(results.indices.filter { selected.contains(results[$0]) })
                self.table.selectRowIndexes(selectedRows, byExtendingSelection: false)
                if !results.isEmpty { self.table.scrollRowToVisible(0) }
                self.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification))
                let labels = [filterLabel, sortLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                self.info.stringValue = "匹配 \(count) 项\(count > 500 ? "（前 500）" : "")\(labels.isEmpty ? "" : " · " + labels) · 共 \(snapshot.count) 项"
                self.info.toolTip = "匹配 \(count) 项\(count > 500 ? "（显示前 500 项）" : "")\(labels.isEmpty ? "" : " · " + labels) · 索引 \(snapshot.count) 项 · \(date)"
            }
        }
    }
    func showSourceSummary() {
        let disabled = SharedSources.readDisabled(in: data)
        let mounted = Set(SharedSources.mounted().map(\.id))
        var details = [String]()
        let summary = sourceSummaries.compactMap { source -> String? in
            let id = source["id"] as? String ?? ""
            guard !disabled.contains(id) else { return nil }
            let name = source["name"] as? String ?? "本地"
            let count = NumberFormatter.localizedString(from: NSNumber(value: source["count"] as? Int ?? 0), number: .decimal)
            let offline = id != "home" && !mounted.contains(id)
            let warning = source["warning"] as? String
            let state = offline ? "（未连接）" : (warning == nil ? "" : "（读取异常）")
            details.append(name + " · 最近刷新：" + (source["updated"] as? String ?? "尚未建立") + (warning.map { " · " + $0 } ?? ""))
            return "\(name) \(count) 项\(state)"
        }.joined(separator: " · ")
        var notices = [String]()
        if let raw = try? Data(contentsOf: data.appendingPathComponent("content-status.json")),
           let status = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
           let state = status["state"] as? String {
            if state == "running" {
                notices.append("正文刷新中：已处理 \(status["processed"] as? Int ?? 0) 项")
            } else if state == "error" {
                notices.append("正文刷新失败：" + (status["error"] as? String ?? "未知错误"))
            } else if state == "warning" {
                notices.append("正文刷新有异常：\(status["failed"] as? Int ?? 0) 项")
            }
        }
        if let error = contentError { notices.append(error) }
        if indexIsRunning && !scannerProgress.isEmpty { notices.append(scannerProgress) }
        if !summary.isEmpty { notices.append(summary) }
        progress.stringValue = notices.joined(separator: " · ")
        progress.toolTip = (notices + details).joined(separator: "\n")
    }
    func poll() {
        let db = data.appendingPathComponent("content.sqlite3")
        let dbFiles = [db.path, db.path + "-wal"]
        let dbKey = dbFiles.map { path -> String in
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let modified = (attrs?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return "\(modified):\(attrs?[.size] as? NSNumber ?? 0)"
        }.joined(separator: "|")
        let contentStatusURL = data.appendingPathComponent("content-status.json")
        let contentStatusData = try? Data(contentsOf: contentStatusURL)
        let contentStatus = contentStatusData.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let contentIsRunning = contentStatus?["state"] as? String == "running"
        let contentSearchEnabled = contentButton.isOn && !search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if contentRefreshTracker.shouldRefresh(key: dbKey, isRunning: contentIsRunning, searchEnabled: contentSearchEnabled) {
            filter()
        }
        indexIsRunning = false
        scannerProgress = ""
        if let raw = try? Data(contentsOf: data.appendingPathComponent("status.json")), let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            var message = obj["message"] as? String ?? ""
            if obj["state"] as? String == "running" {
                indexIsRunning = true
                message += " 已收录 \(obj["count"] as? Int ?? 0) 项。"
                if Date().timeIntervalSince1970 - (obj["updated"] as? Double ?? 0) > 120 { message += " 暂无新进度，可能正在等待网络。" }
            }
            scannerProgress = message
        }
        showSourceSummary()
        guard !loading else { return }
        let url = data.appendingPathComponent("index.json")
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let date = modified else { info.stringValue = "尚无索引，请点击刷新索引。共享盘需先连接。"; return }
        let key = String(date.timeIntervalSince1970)
        if lastKey == key { return }
        loading = true
        queue.async {
            var payload: IndexFilePayload?
            if let raw = try? Data(contentsOf: url) {
                payload = try? JSONDecoder().decode(IndexFilePayload.self, from: raw)
            }
            let attributes = payload?.metadata ?? [:]
            let sources = payload?.sources ?? []
            let disabled = SharedSources.readDisabled(in: self.data)
            var totalCount = 0
            for source in sources where !disabled.contains(source.id ?? "") {
                totalCount += source.paths?.count ?? 0
            }
            var list = [String]()
            list.reserveCapacity(totalCount)
            var sourceMap = [String: String](minimumCapacity: totalCount)
            var sourceIDs = [String: String](minimumCapacity: totalCount)
            var prepared = [SearchEntry]()
            prepared.reserveCapacity(totalCount)
            var summaries = [[String: Any]]()
            summaries.reserveCapacity(sources.count)
            for source in sources {
                let sid = source.id ?? ""
                let name = source.name ?? "本地"
                let sourcePaths = source.paths ?? []
                var summary: [String: Any] = ["id": sid, "name": name, "count": sourcePaths.count]
                if let root = source.root { summary["root"] = root }
                if let updated = source.updated { summary["updated"] = updated }
                summaries.append(summary)
                guard !disabled.contains(sid) else { continue }
                for path in sourcePaths {
                    list.append(path)
                    sourceMap[path] = name
                    sourceIDs[path] = sid
                    prepared.append(SearchEntry(path: path, meta: attributes[path], source: name, pinyin: nil))
                }
            }
            DispatchQueue.main.async {
                self.loading = false
                guard disabled == SharedSources.readDisabled(in: self.data) else { self.lastKey = ""; self.poll(); return }
                if let payload = payload {
                    self.indexLoadGeneration += 1
                    let loadGen = self.indexLoadGeneration
                    self.paths = list
                    self.entries = prepared
                    self.metadata = attributes
                    self.sourceByPath = sourceMap
                    self.sourceIDByPath = sourceIDs
                    self.sourceSummaries = summaries
                    self.showSourceSummary()
                    let selected = self.selectedScope.isEmpty ? (UserDefaults.standard.string(forKey: "searchScope") ?? "") : self.selectedScope
                    let names = Array(Set(sourceMap.values)).sorted()
                    self.scopeControl.removeAllItems()
                    self.scopeControl.addItems(withTitles: ["全部"] + names)
                    self.scopeControl.selectItem(withTitle: selected.isEmpty ? "全部" : selected)
                    if self.scopeControl.indexOfSelectedItem < 0 { self.scopeControl.selectItem(at: 0) }
                    self.stamp = payload.updated ?? ""
                    self.lastKey = key
                    self.filter()
                    DispatchQueue.global(qos: .utility).async {
                        let pinyin = PinyinConverter()
                        var pyByPath = [String: (String, String)]()
                        pyByPath.reserveCapacity(prepared.count / 2)
                        for entry in prepared {
                            let py = pinyin.convert(entry.name)
                            if !py.full.isEmpty || !py.initials.isEmpty {
                                pyByPath[entry.path] = py
                            }
                        }
                        DispatchQueue.main.async {
                            guard self.indexLoadGeneration == loadGen else { return }
                            for i in self.entries.indices where self.entries[i].pinyinFull.isEmpty {
                                if let py = pyByPath[self.entries[i].path] {
                                    self.entries[i].pinyinFull = py.0
                                    self.entries[i].pinyinInitials = py.1
                                }
                            }
                            if self.hasActiveQuery { self.filter() }
                        }
                    }
                }
            }
        }
    }
    var lastKey = ""
    func applyLocalDelta(_ delta: LocalIndexDelta) {
        if delta.requiresFullRefresh {
            refreshIndex()
            return
        }
        guard !delta.isEmpty, !lastKey.isEmpty, !SharedSources.readDisabled(in: data).contains("home") else { return }
        let newHomeCount = LocalIndexPatcher.apply(
            delta,
            entries: &entries,
            paths: &paths,
            metadata: &metadata,
            sourceByPath: &sourceByPath,
            sourceIDByPath: &sourceIDByPath
        )
        if let idx = sourceSummaries.firstIndex(where: { ($0["id"] as? String) == "home" }) {
            sourceSummaries[idx]["count"] = newHomeCount
        }
        showSourceSummary()
        filter()
        scheduleLocalDiskPersist(delta)
        scheduleLocalContentUpdate(delta)
    }

    private func scheduleLocalDiskPersist(_ delta: LocalIndexDelta) {
        pendingDiskDelta.merge(delta)
        diskPersistWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let batch = self.pendingDiskDelta
            guard !batch.isEmpty else { return }
            self.pendingDiskDelta = LocalIndexDelta()
            let expectedKey = self.lastKey
            let dataDir = self.data
            self.diskPersistQueue.async {
                let lockURL = dataDir.appendingPathComponent("refresh.lock")
                let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
                guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                    if fd >= 0 { close(fd) }
                    return
                }
                defer { flock(fd, LOCK_UN); close(fd) }

                let indexURL = dataDir.appendingPathComponent("index.json")
                guard let raw = try? Data(contentsOf: indexURL),
                      var obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
                      var sources = obj["sources"] as? [[String: Any]],
                      let homeIdx = sources.firstIndex(where: { ($0["id"] as? String) == "home" }) else { return }

                var homeSource = sources[homeIdx]
                var homePaths = homeSource["paths"] as? [String] ?? []
                var homeMeta = homeSource["metadata"] as? [String: Any] ?? [:]

                if !batch.removedPaths.isEmpty || !batch.removedSubtrees.isEmpty {
                    homePaths.removeAll { LocalIndexPatcher.matchesRemoval($0, removedPaths: batch.removedPaths, removedSubtrees: batch.removedSubtrees) }
                    for key in Array(homeMeta.keys) where LocalIndexPatcher.matchesRemoval(key, removedPaths: batch.removedPaths, removedSubtrees: batch.removedSubtrees) {
                        homeMeta.removeValue(forKey: key)
                    }
                }
                var existingSet = Set(homePaths)
                for entry in batch.upsertedEntries {
                    if !existingSet.contains(entry.path) {
                        homePaths.append(entry.path)
                        existingSet.insert(entry.path)
                    }
                    let meta = batch.upsertedMetadata[entry.path]
                        ?? IndexedFileMetadata(directory: entry.kind == .folder, modified: entry.modified, size: entry.size)
                    var dict: [String: Any] = ["directory": meta.directory == true]
                    if let mod = meta.modified { dict["modified"] = mod }
                    if meta.directory != true, let sz = meta.size { dict["size"] = Int64(sz) }
                    homeMeta[entry.path] = dict
                }
                let nowISO = ISO8601DateFormatter().string(from: Date())
                homeSource["paths"] = homePaths
                homeSource["metadata"] = homeMeta
                homeSource["updated"] = nowISO
                sources[homeIdx] = homeSource

                var allPaths = [String]()
                var seen = Set<String>()
                var allMeta = [String: Any]()
                for source in sources {
                    for path in source["paths"] as? [String] ?? [] where seen.insert(path).inserted {
                        allPaths.append(path)
                    }
                    for (path, val) in source["metadata"] as? [String: Any] ?? [:] {
                        allMeta[path] = val
                    }
                }
                obj["sources"] = sources
                obj["paths"] = allPaths
                obj["metadata"] = allMeta
                obj["count"] = allPaths.count
                obj["updated"] = nowISO
                obj["generation"] = UUID().uuidString

                guard let encoded = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                      (try? encoded.write(to: indexURL, options: .atomic)) != nil,
                      let modified = (try? indexURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return }
                let newKey = String(modified.timeIntervalSince1970)
                DispatchQueue.main.async {
                    if self.lastKey == expectedKey {
                        self.lastKey = newKey
                    }
                }
            }
        }
        diskPersistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    private func scheduleLocalContentUpdate(_ delta: LocalIndexDelta) {
        let hasContentChanges = !delta.changedDocPaths.isEmpty
            || !delta.deletedDocPaths.isEmpty
            || !delta.removedSubtrees.isEmpty
        guard hasContentChanges else { return }

        for p in delta.removedPaths { pendingContentUpserts.remove(p) }
        for sub in delta.removedSubtrees {
            for p in Array(pendingContentUpserts) where p == sub || p.hasPrefix(sub + "/") {
                pendingContentUpserts.remove(p)
            }
            pendingContentDeletePrefixes.insert(sub)
        }
        for p in delta.deletedDocPaths {
            pendingContentUpserts.remove(p)
            pendingContentDeletes.insert(p)
        }
        for p in delta.changedDocPaths {
            pendingContentDeletes.remove(p)
            pendingContentUpserts.insert(p)
        }

        triggerContentUpdateDebounced()
    }

    private func triggerContentUpdateDebounced() {
        contentUpdateWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.runPendingContentUpdate()
        }
        contentUpdateWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func runPendingContentUpdate() {
        guard contentUpdateProcess?.isRunning != true else {
            triggerContentUpdateDebounced()
            return
        }
        guard !pendingContentUpserts.isEmpty || !pendingContentDeletes.isEmpty || !pendingContentDeletePrefixes.isEmpty else { return }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("content/ContentIndex.py"),
              FileManager.default.fileExists(atPath: script.path),
              let helper = Bundle.main.resourceURL?.appendingPathComponent("Indexer"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let candidates = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        guard let python = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }

        let payload: [String: [String]] = [
            "upsert": Array(pendingContentUpserts),
            "delete": Array(pendingContentDeletes),
            "delete_prefixes": Array(pendingContentDeletePrefixes)
        ]
        pendingContentUpserts.removeAll()
        pendingContentDeletes.removeAll()
        pendingContentDeletePrefixes.removeAll()

        guard let payloadBytes = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = [script.path, "--update-paths", data.path, helper.path, "-"]
        let stdinPipe = Pipe()
        p.standardInput = stdinPipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.contentUpdateProcess = nil
                if !self.pendingContentUpserts.isEmpty || !self.pendingContentDeletes.isEmpty || !self.pendingContentDeletePrefixes.isEmpty {
                    self.triggerContentUpdateDebounced()
                }
            }
        }
        do {
            try p.run()
            contentUpdateProcess = p
            stdinPipe.fileHandleForWriting.write(payloadBytes)
            try? stdinPipe.fileHandleForWriting.close()
        } catch {
            contentUpdateProcess = nil
        }
    }
    @objc func refreshIndex() {
        if process?.isRunning == true { return }
        let p = Process()
        p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("Indexer")
        do { try p.run(); process = p; progress.stringValue = "已请求刷新；若已有扫描正在进行，将继续使用该扫描。" }
        catch { progress.stringValue = "无法启动刷新：\(error.localizedDescription)" }
    }
    @objc func openSelected() { recordCurrentSearch(); accessSelected(reveal: false) }
    @objc func revealSelected() {
        recordCurrentSearch()
        let selected = selectedPaths
        if selected.count > 1 {
            NSWorkspace.shared.activateFileViewerSelecting(selected.map { URL(fileURLWithPath: $0) })
        } else { accessSelected(reveal: true) }
    }
    var selectedPaths: [String] {
        table.selectedRowIndexes.compactMap { $0 < matches.count ? matches[$0] : nil }
    }
    @objc func copySelectedFiles() {
        recordCurrentSearch()
        let selected = selectedPaths
        guard !selected.isEmpty else { return }
        // File URLs let Finder perform its standard copy when the user pastes.
        // Do not read file contents or traverse SMB folders while copying references.
        let items = selected.map { path -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
            return item
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.writeObjects(items) { NSSound.beep() }
    }
    @objc func copySelectedPath() {
        recordCurrentSearch()
        let selected = selectedPaths
        guard !selected.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(selected.joined(separator: "\n"), forType: .string) { NSSound.beep() }
    }
    @objc func deleteSelectedFiles() {
        recordCurrentSearch()
        let selected = selectedPaths
        guard !selected.isEmpty else { return }
        let sourceIDs = sourceIDByPath
        DispatchQueue.global(qos: .userInitiated).async {
            var existing = [String]()
            var missing = [String]()
            for path in selected {
                if FileManager.default.fileExists(atPath: path) { existing.append(path) }
                else { missing.append(path) }
            }
            DispatchQueue.main.async {
                if existing.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "所选项目已不存在"
                    alert.informativeText = "文件可能已被移动或删除，已从当前结果中移除。"
                    alert.runModal()
                    self.removeDeletedPaths(Set(missing))
                    return
                }
                let hasNetwork = existing.contains { sourceIDs[$0] != "home" }
                let alert = NSAlert()
                alert.alertStyle = .warning
                if existing.count == 1 {
                    alert.messageText = "确定要将“\((existing[0] as NSString).lastPathComponent)”移到废纸篓吗？"
                } else {
                    alert.messageText = "确定要将选中的 \(existing.count) 个项目移到废纸篓吗？"
                }
                let details = existing.count == 1
                    ? existing[0]
                    : existing.prefix(5).map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
                        + (existing.count > 5 ? "\n等共 \(existing.count) 项" : "")
                alert.informativeText = details + "\n\n" + (hasNetwork ? "将优先移到废纸篓；若共享盘不支持废纸篓，会再次确认是否永久删除。" : "你可以在废纸篓中恢复已删除的项目。")
                let trashButton = alert.addButton(withTitle: "移到废纸篓")
                trashButton.hasDestructiveAction = true
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    var trashed = [String]()
                    var needsPermanent = [String]()
                    var failures = [(String, String)]()
                    for path in existing {
                        do {
                            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                            trashed.append(path)
                        } catch {
                            let nsError = error as NSError
                            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFeatureUnsupportedError)
                                || (sourceIDs[path] != "home" && FileManager.default.isDeletableFile(atPath: path)) {
                                needsPermanent.append(path)
                            } else {
                                failures.append((path, error.localizedDescription))
                            }
                        }
                    }
                    DispatchQueue.main.async {
                        let immediatelyRemoved = Set(trashed).union(missing)
                        if !immediatelyRemoved.isEmpty { self.removeDeletedPaths(immediatelyRemoved) }
                        if !needsPermanent.isEmpty {
                            let permAlert = NSAlert()
                            permAlert.alertStyle = .critical
                            permAlert.messageText = "以下共享盘项目不支持废纸篓，是否立即永久删除？"
                            let previewList = needsPermanent.count == 1
                                ? needsPermanent[0]
                                : needsPermanent.prefix(5).map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
                                    + (needsPermanent.count > 5 ? "\n等共 \(needsPermanent.count) 项" : "")
                            permAlert.informativeText = "永久删除后无法恢复：\n\n" + previewList
                            permAlert.addButton(withTitle: "取消")
                            let permButton = permAlert.addButton(withTitle: "永久删除")
                            permButton.hasDestructiveAction = true
                            if permAlert.runModal() == .alertSecondButtonReturn {
                                DispatchQueue.global(qos: .userInitiated).async {
                                    var permDeleted = [String]()
                                    var permFailures = [(String, String)]()
                                    for path in needsPermanent {
                                        do {
                                            try FileManager.default.removeItem(at: URL(fileURLWithPath: path))
                                            permDeleted.append(path)
                                        } catch {
                                            permFailures.append((path, error.localizedDescription))
                                        }
                                    }
                                    DispatchQueue.main.async {
                                        if !permDeleted.isEmpty { self.removeDeletedPaths(Set(permDeleted)) }
                                        let allFailures = failures + permFailures
                                        if !allFailures.isEmpty { self.showDeleteFailures(allFailures) }
                                    }
                                }
                            } else if !failures.isEmpty {
                                self.showDeleteFailures(failures)
                            }
                        } else if !failures.isEmpty {
                            self.showDeleteFailures(failures)
                        }
                    }
                }
            }
        }
    }
    func removeDeletedPaths(_ deleted: Set<String>) {
        guard !deleted.isEmpty else { return }
        var removedCounts = [String: Int]()
        for entry in entries where DeletionFilter.matches(entry.path, deleted: deleted) {
            if let sid = sourceIDByPath[entry.path] {
                removedCounts[sid, default: 0] += 1
            }
        }
        entries = DeletionFilter.removing(deleted, from: entries)
        paths.removeAll { DeletionFilter.matches($0, deleted: deleted) }
        for path in Array(metadata.keys) where DeletionFilter.matches(path, deleted: deleted) {
            metadata.removeValue(forKey: path)
        }
        for path in Array(sourceByPath.keys) where DeletionFilter.matches(path, deleted: deleted) {
            sourceByPath.removeValue(forKey: path)
        }
        for path in Array(sourceIDByPath.keys) where DeletionFilter.matches(path, deleted: deleted) {
            sourceIDByPath.removeValue(forKey: path)
        }
        for path in Array(snippets.keys) where DeletionFilter.matches(path, deleted: deleted) {
            snippets.removeValue(forKey: path)
        }
        for path in Array(contentWarnings.keys) where DeletionFilter.matches(path, deleted: deleted) {
            contentWarnings.removeValue(forKey: path)
        }
        for i in sourceSummaries.indices {
            if let sid = sourceSummaries[i]["id"] as? String,
               let delta = removedCounts[sid],
               let current = sourceSummaries[i]["count"] as? Int {
                sourceSummaries[i]["count"] = max(0, current - delta)
            }
        }
        let filteredPinned = pinnedPaths.filter { !DeletionFilter.matches($0, deleted: deleted) }
        if filteredPinned != pinnedPaths {
            pinnedPaths = filteredPinned
            PinnedItems.save(filteredPinned)
        }
        let filteredRecent = recentOpenedPaths.filter { !DeletionFilter.matches($0, deleted: deleted) }
        if filteredRecent != recentOpenedPaths {
            recentOpenedPaths = filteredRecent
            RecentOpened.save(filteredRecent)
            rebuildActionMenu()
        }
        showSourceSummary()
        filter()
    }
    func showDeleteFailures(_ failures: [(String, String)]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "部分项目未能删除"
        alert.informativeText = failures.prefix(5).map { "\(($0.0 as NSString).lastPathComponent)：\($0.1)" }.joined(separator: "\n")
            + (failures.count > 5 ? "\n等共 \(failures.count) 项失败" : "")
        alert.runModal()
    }
    func openWithApplication(_ url: URL, application: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error = error {
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = "无法打开这个文件或文件夹"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }
    func accessSelected(reveal: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < matches.count else { return }
        let path = matches[row]
        DispatchQueue.global(qos: .userInitiated).async {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            let directory = isDirectory.boolValue
            DispatchQueue.main.async {
                if exists {
                    let url = URL(fileURLWithPath: path)
                    if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    else {
                        self.recordRecentOpened(path)
                        if directory {
                            self.openWithApplication(url, application: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
                        }
                        else if Set(["doc", "docx", "docm", "dot", "dotx", "dotm", "wps", "wpt", "rtf", "txt", "xls", "xlsx", "xlsm", "xlt", "xltx", "xltm", "et", "ett", "csv", "ppt", "pptx", "pptm", "pps", "ppsx", "ppsm", "pot", "potx", "potm", "dps", "dpt", "pdf", "ofd"]).contains(url.pathExtension.lowercased()) {
                            if let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.kingsoft.wpsoffice.mac") { self.openWithApplication(url, application: application) }
                            else if !NSWorkspace.shared.open(url) { NSSound.beep() }
                        }
                        else if !NSWorkspace.shared.open(url) {
                            let alert = NSAlert()
                            alert.messageText = "无法打开这个文件"
                            alert.informativeText = "请确认已安装支持该格式的应用。也可以使用“在 Finder 中定位”选择打开方式。"
                            alert.runModal()
                        }
                    }
                }
                else {
                    let alert = NSAlert()
                    alert.messageText = "暂时无法访问这个文件"
                    alert.informativeText = "共享盘文件请确认对应共享盘已连接。文件也可能已被移动或删除，可刷新索引后重新搜索。"
                    alert.runModal()
                }
            }
        }
    }
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
