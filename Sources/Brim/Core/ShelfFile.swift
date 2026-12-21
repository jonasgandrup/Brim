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
        // Finder often repeats the last batch in the same order. Check that
        // suffix before allocating an index for the entire shelf.
        if repeatsLastDrop(urls, in: files) { return files }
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

    /// Resolve large Finder batches in at most four chunks, never on the
    /// main actor. Merge in source order so the first spelling of a path wins.
    @concurrent static func prepareDrop(_ urls: [URL], existing: [Self],
                                       bookmark: @escaping @Sendable (URL) -> Data?) async -> [Prepared] {
        guard !Task.isCancelled else { return [] }
        if urls.count < 128 {
            return adding(urls, to: existing).dropFirst(existing.count).map { ($0, bookmark($0.url)) }
        }
        if repeatsLastDrop(urls, in: existing) { return [] }
        let known = Set(existing.lazy.map(\.url))
        let size = max(64, (urls.count + 3) / 4)
        return await withTaskGroup(of: (Int, [Prepared]).self) { group in
            var chunks = [[Prepared]]()
            for start in stride(from: 0, to: urls.count, by: size) {
                let index = chunks.count
                chunks.append([])
                group.addTask {
                    let slice = urls[start..<min(start + size, urls.count)]
                    let batch = known.isEmpty ? Array(slice) : slice.filter { !known.contains($0) }
                    var items = [Prepared]()
                    items.reserveCapacity(batch.count)
                    for file in adding(batch, to: []) where !known.contains(file.url) {
                        if Task.isCancelled { break }
                        items.append((file, bookmark(file.url)))
                    }
                    return (index, items)
                }
            }
            for await (index, items) in group { chunks[index] = items }
            guard !Task.isCancelled else { return [] }
            var seen = Set<URL>()
            seen.reserveCapacity(urls.count)
            var result = [Prepared]()
            result.reserveCapacity(urls.count)
            for chunk in chunks {
                for item in chunk where seen.insert(item.file.url).inserted { result.append(item) }
            }
            return result
        }
    }

    private static func repeatsLastDrop(_ urls: [URL], in files: [Self]) -> Bool {
        urls.count <= files.count && files.suffix(urls.count).elementsEqual(urls, by: { $0.url == $1 })
    }
}

/// Bookmark creation can touch slow volumes. Keep the original file reference
/// across unrelated edits, including when a file has moved while Brim is open.
struct ShelfBookmarks {
    private var entries: [URL: Data] = [:]
    private var stale: Set<URL> = []

    // A complete, up-to-date snapshot can be extended or trimmed at the
    // tail without rebuilding the URL index for every retained bookmark.
    private var order: [ShelfFile] = []
    private var saved: [Data] = []

    mutating func restore(_ data: Data, for url: URL, isStale: Bool) {
        order = []
        saved = []
        entries[url] = data
        if isStale { stale.insert(url) } else { stale.remove(url) }
    }

    mutating func snapshot(for files: [ShelfFile], create: (URL) -> Data?) -> [Data] {
        if files.isEmpty {
            self = Self()
            return []
        }
        if !order.isEmpty {
            if files == order { return saved }
            if files.count < order.count, order.starts(with: files) {
                for file in order.dropFirst(files.count) { entries[file.url] = nil }
                saved.removeLast(order.count - files.count)
                order = files
                return saved
            }
            if files.count > order.count, files.starts(with: order) {
                for file in files.dropFirst(order.count) {
                    if let data = entries[file.url] ?? create(file.url) {
                        entries[file.url] = data
                        saved.append(data)
                    }
                }
                return remember(files, data: saved)
            }
        }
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
        return remember(files, data: saved)
    }

    private mutating func remember(_ files: [ShelfFile], data: [Data]) -> [Data] {
        let complete = stale.isEmpty && entries.count == files.count
        order = complete ? files : []
        saved = complete ? data : []
        return data
    }
}
