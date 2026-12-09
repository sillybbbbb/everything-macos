#!/usr/bin/env python3
import pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
source = (root / 'Sources/Search.swift').read_text().split('final class GlobalShortcut')[0]
checks = r'''
let a = SearchEntry(path: "/tmp/报告/无关.txt", metadata: ["modified": 10, "size": 5, "directory": false], source: "本地")
let b = SearchEntry(path: "/tmp/计划报告.txt", metadata: ["modified": 20, "size": 10, "directory": false], source: "共享盘")
let byName = SearchCriteria(terms: ["报告"], scope: "", kind: .all)
precondition(!byName.includes(a) && byName.includes(b), "must match filename only")
precondition(SearchCriteria(terms: ["报告", "计划"], scope: "共享盘", kind: .text).includes(b))
precondition(!SearchCriteria(terms: ["报告"], scope: "本地", kind: .all).includes(b))
precondition(ResultOrdering.precedes(b, a, key: "modified", ascending: false))
precondition(ResultOrdering.precedes(a, b, key: "size", ascending: true))
precondition(SearchHighlight.ranges("😀报告报告", terms: ["报告", "告报"]) == [NSRange(location: 2, length: 4)])
precondition(SearchHighlight.ranges("İstanbul ABC", terms: ["abc"]).first == NSRange(location: 9, length: 3))
precondition(!SearchCriteria(terms: ["报告", "缺失"], scope: "", kind: .all).includes(b))
let composed = SearchEntry(path: "/tmp/café.txt", metadata: [:], source: "本地")
precondition(!SearchCriteria(terms: ["cafe\u{301}"], scope: "", kind: .all).includes(composed))
precondition(SearchHighlight.ranges("café", terms: ["cafe\u{301}"]).isEmpty)
precondition(SearchHighlight.ranges("😀ABC", terms: ["abc"]) == [NSRange(location: 2, length: 3)])
var history = SearchHistory.add("   ", to: [])
precondition(history.isEmpty)
history = SearchHistory.add("  工作 报告  ", to: history, limit: 3)
history = SearchHistory.add("计划", to: history, limit: 3)
history = SearchHistory.add("工作 报告", to: history, limit: 3)
precondition(history == ["工作 报告", "计划"])
history = SearchHistory.add("合同", to: history, limit: 3)
history = SearchHistory.add("预算", to: history, limit: 3)
precondition(history == ["预算", "合同", "工作 报告"])
precondition(SearchHistory.remove("合同", from: history) == ["预算", "工作 报告"])
let dirEntry = SearchEntry(path: "/tmp/dir", metadata: ["directory": true], source: "本地")
let childEntry = SearchEntry(path: "/tmp/dir/a.txt", metadata: [:], source: "本地")
let nestedEntry = SearchEntry(path: "/tmp/dir/sub/b.txt", metadata: [:], source: "本地")
let siblingEntry = SearchEntry(path: "/tmp/dir2/a.txt", metadata: [:], source: "本地")
let remaining = DeletionFilter.removing(Set(["/tmp/dir"]), from: [dirEntry, childEntry, nestedEntry, siblingEntry])
precondition(remaining.map(\.path) == ["/tmp/dir2/a.txt"])
let parsed = SearchQuery.parse("工作 -草稿 path:2026 -path:备份 预算/汇总 -归档/2025")
precondition(parsed.terms == ["工作"])
precondition(parsed.excludedTerms == ["草稿"])
precondition(parsed.pathTerms == ["2026", "预算/汇总"])
precondition(parsed.excludedPathTerms == ["备份", "归档/2025"])
let report = SearchEntry(path: "/tmp/2026/工作报告.docx", metadata: [:], source: "本地")
let draft = SearchEntry(path: "/tmp/2026/工作报告-草稿.docx", metadata: [:], source: "本地")
let backup = SearchEntry(path: "/tmp/2026/备份/工作报告.docx", metadata: [:], source: "本地")
let otherReport = SearchEntry(path: "/tmp/2025/总结.txt", metadata: [:], source: "本地")
precondition(SearchCriteria(query: "工作 -草稿 path:2026 -备份", scope: "", kind: .all).includes(report))
precondition(!SearchCriteria(query: "工作 -草稿 path:2026 -备份", scope: "", kind: .all).includes(draft))
precondition(!SearchCriteria(query: "工作 -草稿", scope: "", kind: .all).includes(draft))
precondition(!SearchCriteria(query: "工作 -path:备份", scope: "", kind: .all).includes(backup))
precondition(SearchCriteria(query: "gzbg", scope: "", kind: .all).includes(report))
precondition(SearchCriteria(query: "gongzuo", scope: "", kind: .all).includes(report))
precondition(SearchCriteria(query: "g", scope: "", kind: .all).includes(report))
precondition(!SearchCriteria(query: "g", scope: "", kind: .all).includes(otherReport))
var pinned = [String]()
pinned = PinnedItems.toggle(["/tmp/a.txt", "/tmp/b.txt"], in: pinned)
precondition(pinned == ["/tmp/a.txt", "/tmp/b.txt"])
pinned = PinnedItems.toggle(["/tmp/a.txt", "/tmp/b.txt"], in: pinned)
precondition(pinned.isEmpty)
var recent = [String]()
recent = RecentOpened.record("/tmp/1.txt", in: recent, limit: 2)
recent = RecentOpened.record("/tmp/2.txt", in: recent, limit: 2)
recent = RecentOpened.record("/tmp/1.txt", in: recent, limit: 2)
precondition(recent == ["/tmp/1.txt", "/tmp/2.txt"])
recent = RecentOpened.record("/tmp/3.txt", in: recent, limit: 2)
precondition(recent == ["/tmp/3.txt", "/tmp/1.txt"])
precondition(PathDisplay.shorten("/Users/demo", home: "/Users/demo") == "~")
precondition(PathDisplay.shorten("/Users/demo/Docs/a.txt", home: "/Users/demo") == "~/Docs/a.txt")
precondition(PathDisplay.shorten("/Users/demo2/Docs", home: "/Users/demo") == "/Users/demo2/Docs")
precondition(PathDisplay.shorten("/Volumes/share/a", home: "/Users/demo") == "/Volumes/share/a")
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/Library/Caches/a", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/.Trash/x.txt", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/.gemini/antigravity/output.txt", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/.codex/output/a.json", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/.config/app.ini", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/proj/node_modules/a.js", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/proj/.git/HEAD", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/a/.DS_Store", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/a/._bar", home: "/Users/demo"))
precondition(LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/Demo.app/Contents/MacOS/Demo", home: "/Users/demo"))
precondition(!LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/Demo.app", home: "/Users/demo"))
precondition(!LocalIndexPolicy.shouldExcludeLocalPath("/Users/demo/Documents/合同.docx", home: "/Users/demo"))

let py = PinyinConverter()
var entries: [SearchEntry] = [
    SearchEntry(path: "/Users/demo/dir/a.txt", metadata: ["modified": 1, "size": 10], source: "本地", pinyin: py),
    SearchEntry(path: "/Users/demo/dir/sub/b.txt", metadata: ["modified": 2, "size": 20], source: "本地", pinyin: py),
    SearchEntry(path: "/Users/demo/dir2/keep.txt", metadata: ["modified": 3, "size": 30], source: "本地", pinyin: py),
    SearchEntry(path: "/Volumes/share/remote.txt", metadata: ["modified": 4, "size": 40], source: "share", pinyin: py)
]
var paths = entries.map(\.path)
var metadata: [String: IndexedFileMetadata] = [
    "/Users/demo/dir/a.txt": IndexedFileMetadata(directory: false, modified: 1, size: 10),
    "/Users/demo/dir/sub/b.txt": IndexedFileMetadata(directory: false, modified: 2, size: 20),
    "/Users/demo/dir2/keep.txt": IndexedFileMetadata(directory: false, modified: 3, size: 30),
    "/Volumes/share/remote.txt": IndexedFileMetadata(directory: false, modified: 4, size: 40)
]
var sourceByPath: [String: String] = [
    "/Users/demo/dir/a.txt": "本地",
    "/Users/demo/dir/sub/b.txt": "本地",
    "/Users/demo/dir2/keep.txt": "本地",
    "/Volumes/share/remote.txt": "share"
]
var sourceIDByPath: [String: String] = [
    "/Users/demo/dir/a.txt": "home",
    "/Users/demo/dir/sub/b.txt": "home",
    "/Users/demo/dir2/keep.txt": "home",
    "/Volumes/share/remote.txt": "share1"
]
var createDelta = LocalIndexDelta()
let newEntry = SearchEntry(path: "/Users/demo/新文件.txt", metadata: ["modified": 5, "size": 50], source: "本地", pinyin: py)
createDelta.upsertedEntries = [newEntry]
createDelta.upsertedMetadata[newEntry.path] = IndexedFileMetadata(directory: false, modified: 5, size: 50)
let count1 = LocalIndexPatcher.apply(createDelta, entries: &entries, paths: &paths, metadata: &metadata, sourceByPath: &sourceByPath, sourceIDByPath: &sourceIDByPath)
precondition(count1 == 4)
precondition(entries.contains { $0.path == "/Users/demo/新文件.txt" && SearchCriteria(query: "xwj", scope: "", kind: .all).includes($0) })

var deleteDirDelta = LocalIndexDelta()
deleteDirDelta.removedSubtrees.insert("/Users/demo/dir")
let count2 = LocalIndexPatcher.apply(deleteDirDelta, entries: &entries, paths: &paths, metadata: &metadata, sourceByPath: &sourceByPath, sourceIDByPath: &sourceIDByPath)
precondition(count2 == 2)
precondition(!entries.contains { $0.path.hasPrefix("/Users/demo/dir/") })
precondition(entries.contains { $0.path == "/Users/demo/dir2/keep.txt" })
precondition(entries.contains { $0.path == "/Volumes/share/remote.txt" })
print("search and sorting checks passed")
'''
with tempfile.TemporaryDirectory(dir='/private/tmp') as temp:
    p = pathlib.Path(temp); (p / 'main.swift').write_text(source + checks)
    subprocess.run(['swiftc', '-module-cache-path', str(p / 'cache'), str(root / 'Sources/SharedSources.swift'), str(p / 'main.swift'), '-o', str(p / 'test'), '-framework', 'Cocoa', '-framework', 'Quartz', '-framework', 'Carbon', '-framework', 'CoreServices'], check=True)
    subprocess.run([str(p / 'test')], check=True)
