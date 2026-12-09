import Foundation
import Darwin
import CryptoKit

struct SharedLocation {
    let id: String
    let name: String
    let root: String
    let connected: Bool
}

enum SharedSources {
    static func cstring<T>(_ value: T) -> String {
        var v = value
        return withUnsafePointer(to: &v) { ptr in ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) } }
    }
    static func mounted() -> [SharedLocation] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts = mounts else { return [] }
        return (0..<Int(count)).compactMap { i in
            let mount = mounts[i]
            guard cstring(mount.f_fstypename) == "smbfs" else { return nil }
            let root = cstring(mount.f_mntonname)
            let digest = SHA256.hash(data: Data(cstring(mount.f_mntfromname).utf8)).map { String(format: "%02x", $0) }.joined()
            return SharedLocation(id: digest, name: URL(fileURLWithPath: root).lastPathComponent, root: root, connected: true)
        }
    }
    static func readDisabled(in data: URL) -> Set<String> {
        guard let bytes = try? Data(contentsOf: data.appendingPathComponent("shared-selection.json")),
              let ids = try? JSONDecoder().decode([String].self, from: bytes) else { return [] }
        return Set(ids)
    }
    static func saveDisabled(_ ids: Set<String>, in data: URL) throws {
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: data.appendingPathComponent("shared-selection.json"), options: .atomic)
    }
    static func known(in data: URL) -> [SharedLocation] {
        var result = mounted()
        if let bytes = try? Data(contentsOf: data.appendingPathComponent("index.json")),
           let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let sources = object["sources"] as? [[String: Any]] {
            for source in sources {
                guard let id = source["id"] as? String, id != "home", let root = source["root"] as? String,
                      !result.contains(where: { $0.id == id || $0.root == root }) else { continue }
                result.append(SharedLocation(id: id, name: source["name"] as? String ?? URL(fileURLWithPath: root).lastPathComponent, root: root, connected: false))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum LocalIndexPolicy {
    static let cacheNames: Set<String> = [
        ".cache", "Caches", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
        ".npm", ".pnpm-store", "node_modules", ".git", ".venv", "venv", ".build",
        "DerivedData", ".gradle", ".tox", ".eggs", ".next", ".nuxt"
    ]
    static let excludedRelativePaths: [String] = [
        "Library", ".Trash", ".codex/plugins/cache", ".codex/tmp", ".swiftpm/cache"
    ]
    static let fsEventExclusionPaths: [String] = [
        "Library", ".Trash", ".gemini", ".codex"
    ]
    static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "photoslibrary", "photolibrary", "musiclibrary", "pvm"
    ]
    static let contentExtensions: Set<String> = [
        "doc", "docx", "wps", "xls", "xlsx", "et", "pdf", "pptx", "ppt", "dps", "txt", "md", "markdown"
    ]

    static func isIgnoredName(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._")
    }

    static func isPackageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && packageExtensions.contains(ext)
    }

    static func isContentIndexableFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix("~$") || name.hasPrefix("._") { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && contentExtensions.contains(ext)
    }

    static func shouldExcludeLocalPath(_ path: String, home: String) -> Bool {
        let prefix = home.hasSuffix("/") ? home : home + "/"
        guard path.hasPrefix(prefix), path.count > prefix.count else { return true }
        let rel = String(path.dropFirst(prefix.count))
        if rel.hasPrefix(".") { return true }
        for ex in excludedRelativePaths {
            if rel == ex || rel.hasPrefix(ex + "/") { return true }
        }
        let parts = rel.split(separator: "/")
        guard !parts.isEmpty else { return true }
        for (i, partSub) in parts.enumerated() {
            let part = String(partSub)
            if isIgnoredName(part) || cacheNames.contains(part) { return true }
            if i < parts.count - 1 && isPackageName(part) { return true }
        }
        return false
    }
}
