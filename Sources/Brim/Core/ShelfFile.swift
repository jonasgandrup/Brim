import Foundation

struct ShelfFile: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }

    @concurrent static func accessible(_ urls: [URL]) async -> [URL] {
        var result: [URL] = []
        result.reserveCapacity(urls.count)
        for url in urls {
            guard !Task.isCancelled else { break }
            if FileManager.default.fileExists(atPath: url.path) { result.append(url) }
        }
        return result
    }

    /// A single addition needs at most one scan, even on a large shelf.
    /// Index larger batches once so duplicate checks stay linear.
    static func adding(_ urls: [URL], to files: [Self]) -> [Self] {
        var next = files
        var seen = urls.count > 1 && files.count + urls.count > 8 ? Set(files.lazy.map(\.url)) : nil
        if files.isEmpty { seen?.reserveCapacity(urls.count) }
        for url in urls where url.isFileURL {
            // Finder can send the exact URL already on the shelf. Standardization
            // can touch the volume, so only resolve paths we haven't seen.
            if !files.isEmpty, seen?.contains(url) == true { continue }
            let normalized = url.standardizedFileURL
            let isNew = seen?.insert(normalized).inserted ?? !next.contains { $0.url == normalized }
            guard isNew, FileManager.default.fileExists(atPath: normalized.path) else { continue }
            next.append(Self(url: normalized))
        }
        return next
    }

    typealias Prepared = (file: ShelfFile, bookmark: Data?)
    @concurrent static func prepareDrop(_ urls: [URL], existing: [Self],
                                      bookmark: @escaping @Sendable (URL) -> Data?) async -> [Prepared] {
        let next = ShelfFile.adding(urls, to: existing)
        return next.dropFirst(existing.count).map { ($0, bookmark($0.url)) }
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
        kept.reserveCapacity(files.count)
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
        if !stale.isEmpty { stale.formIntersection(kept.keys) }
        return saved
    }
}
