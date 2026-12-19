import Foundation

struct ShelfFile: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }

    /// Tiny drops can scan the handful of entries directly. Index larger batches
    /// once so checking for duplicates stays linear across the drop.
    static func adding(_ urls: [URL], to files: [Self]) -> [Self] {
        var next = files
        var seen = files.count + urls.count > 8 ? Set(files.lazy.map(\.url)) : nil
        for url in urls where url.isFileURL {
            let normalized = url.standardizedFileURL
            let isNew = seen?.insert(normalized).inserted ?? !next.contains { $0.url == normalized }
            guard isNew, FileManager.default.fileExists(atPath: normalized.path) else { continue }
            next.append(Self(url: normalized))
        }
        return next
    }
}

/// Bookmark creation can touch slow volumes. Keep the original file reference
/// across unrelated edits, including when a file has moved while Brim is open.
struct ShelfBookmarks {
    private var entries: [URL: Data] = [:]
    private var stale: Set<URL> = []

    mutating func restore(_ data: Data, for url: URL, isStale: Bool) {
        entries[url] = data
        if isStale { stale.insert(url) }
    }

    mutating func snapshot(for files: [ShelfFile], create: (URL) -> Data?) -> [Data] {
        var kept: [URL: Data] = [:]
        var saved: [Data] = []
        saved.reserveCapacity(files.count)
        for file in files {
            let url = file.url
            var data = entries[url]
            if data == nil || stale.contains(url), let fresh = create(url) {
                stale.remove(url)
                data = fresh
            }
            if let data {
                kept[url] = data
                saved.append(data)
            }
        }
        entries = kept
        stale.formIntersection(kept.keys)
        return saved
    }
}
