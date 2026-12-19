import Foundation

/// A complete snapshot can be resolved on a worker without touching the live
/// collection, UserDefaults or the main actor.
struct RestoredShelf: Sendable {
    private(set) var files: [ShelfFile] = []
    private(set) var bookmarks = ShelfBookmarks()
    private(set) var needsRepair = false

    init(_ saved: [Data]) {
        var seen = Set<URL>()
        for data in saved {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL else { continue }
            let file = url.standardizedFileURL
            guard seen.insert(file).inserted, FileManager.default.fileExists(atPath: file.path) else { continue }
            files.append(ShelfFile(url: file))
            bookmarks.restore(data, for: file, isStale: stale)
            if stale { needsRepair = true }
        }
        if files.count != saved.count { needsRepair = true }
        let count = files.count
        Log.shelf.debug("Restored \(count) of \(saved.count) shelf files")
    }
}
