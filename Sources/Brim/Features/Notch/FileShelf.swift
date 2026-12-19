import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Stores file references only. Adding/removing an item never copies, moves or deletes the source.
@MainActor @Observable
final class FileShelf {
    private(set) var files: [ShelfFile] = [] {
        didSet {
            guard files != oldValue else { return }
            cachedPositions = nil
            invalidateSelection()
            save()
        }
    }

    /// The collection can report many selection changes between edits. Build
    /// the lookup on first use and invalidate it alongside bookmark persistence.
    @ObservationIgnored private var cachedPositions: [URL: Int]?
    private var positions: [URL: Int] {
        if let cachedPositions { return cachedPositions }
        let index = Dictionary(files.enumerated().lazy.map { ($0.element.url, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        cachedPositions = index
        return index
    }

    /// When set, the shelf remembers its files across relaunches as bookmarks (references that follow a
    /// moved or renamed file), never as copies. Clearing it forgets the saved list.
    @ObservationIgnored private var attachedDefaults: UserDefaults?
    @ObservationIgnored private var loading: ShelfRead<RestoredShelf>?
    var persistence: UserDefaults? {
        get { attachedDefaults }
        set {
            if let defaults = newValue {
                attach(defaults)
                finishRestore()
            } else {
                finishRestore()
                bookmarks = ShelfBookmarks()
                attachedDefaults?.removeObject(forKey: Self.storageKey)
                attachedDefaults = nil
            }
        }
    }

    func attach(_ defaults: UserDefaults) {
        guard attachedDefaults !== defaults else { return }
        finishRestore()
        attachedDefaults = defaults
        guard files.isEmpty else { save(); return }
        guard let saved = defaults.array(forKey: Self.storageKey) as? [Data], !saved.isEmpty else { return }
        loading = ShelfRead(load: { RestoredShelf(saved) }) { [weak self] read in
            guard let self, self.loading === read else { return }
            self.finishRestore()
        }
    }

    private func finishRestore() {
        guard let loading else { return }
        let restored = loading.value()
        // While loading is set, installing the snapshot cannot save over itself.
        install(restored)
        self.loading = nil
        if restored.needsRepair { save() }
    }

    static let storageKey = "fileShelfBookmarks"
    /// The last bookmark made for each file, kept so one moved while Brim runs is still saved and found again.
    @ObservationIgnored private var bookmarks = ShelfBookmarks()
    var message: String?
    private(set) var selectedURLs: Set<URL> = [] {
        didSet { if selectedURLs != oldValue { invalidateSelection() } }
    }
    @ObservationIgnored private var cachedIndexes: [Int]?
    private(set) var selectionRevision = 0
    private var checkedSelection: [URL]?
    private func invalidateSelection() {
        cachedIndexes = nil
        checkedSelection = nil
        selectionRevision += 1
    }
    var systemUIActive = false
    var compressing = false
    let actions: FileShelfActions
    init() { actions = FileShelfActions(); actions.shelf = self }
    /// Keep shelf order for Quick Look, sharing and batch actions. Large
    /// selections are cheaper to scan once than to collect and sort.
    var selectedIndexes: [Int] {
        let selection = selectedURLs
        guard !selection.isEmpty else { return [] }
        let snapshot = files
        if let cachedIndexes { return cachedIndexes }
        let indexes: [Int]
        if selection.count > snapshot.count / 4 {
            indexes = snapshot.indices.filter { selection.contains(snapshot[$0].url) }
        } else {
            let index = positions
            indexes = selection.compactMap { index[$0] }.sorted()
        }
        cachedIndexes = indexes
        return indexes
    }

    private var selection: [URL] {
        let snapshot = files
        return selectedURLs.isEmpty ? snapshot.prefix(1).map(\.url) : selectedIndexes.map { snapshot[$0].url }
    }

    // Rendering must never probe the filesystem. Actions still revalidate
    // at invocation, including when a volume disappeared with the menu open.
    var menuSelection: [URL] { checkedSelection ?? selection }
    var availableSelection: [URL] { selection.filter { FileManager.default.fileExists(atPath: $0.path) } }

    func checkSelection() async {
        let revision = selectionRevision
        let urls = selection
        let available = await ShelfFile.accessible(urls)
        guard !Task.isCancelled, revision == selectionRevision else { return }
        if checkedSelection != available { checkedSelection = available }
    }

    func select(_ urls: Set<URL>) {
        if urls.isEmpty {
            if !selectedURLs.isEmpty { selectedURLs.removeAll() }
            return
        }
        let index = positions
        let snapshot = files
        let valid = Set(urls.compactMap { url -> URL? in
            guard let position = index[url] ?? index[url.standardizedFileURL] else { return nil }
            return snapshot[position].url
        })
        if valid != selectedURLs { selectedURLs = valid }
    }
    func removeSelection() { files.removeAll { selectedURLs.contains($0.url) }; selectedURLs.removeAll() }
    @discardableResult func add(_ urls: [URL]) -> Int {
        finishRestore()
        let next = ShelfFile.adding(urls, to: files)
        let inserted = next.count - files.count
        // Assigned once: every change to the list saves it again.
        if inserted > 0 { files = next }
        message = inserted > 0 ? nil : String(localized: "No new accessible files were added.")
        return inserted
    }
    func remove(_ file: ShelfFile) { files.removeAll { $0.id == file.id }; selectedURLs.remove(file.url) }
    /// Points an existing shelf entry at a renamed file, keeping its place and selection.
    func replace(_ old: URL, with new: URL) {
        let previous = old.standardizedFileURL
        guard let index = positions[previous] else { return }
        let normalized = new.standardizedFileURL
        files[index] = ShelfFile(url: normalized)
        if selectedURLs.remove(previous) != nil { selectedURLs.insert(normalized) }
    }
    @ObservationIgnored private var dropGeneration = 0

    func clear() {
        finishRestore()
        dropGeneration += 1
        files.removeAll()
        selectedURLs.removeAll()
        message = nil
    }
    private func save() {
        guard loading == nil, let persistence else { return }
        let saved = bookmarks.snapshot(for: files) { url in
            try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        if saved.isEmpty { persistence.removeObject(forKey: Self.storageKey) } else { persistence.set(saved, forKey: Self.storageKey) }
    }
    /// Returns whether stale, duplicate or missing references need repair.
    @discardableResult func restore(from defaults: UserDefaults) -> Bool {
        guard files.isEmpty, let saved = defaults.array(forKey: Self.storageKey) as? [Data] else { return false }
        let restored = RestoredShelf(saved)
        install(restored)
        return restored.needsRepair
    }
    private func install(_ restored: RestoredShelf) {
        bookmarks = restored.bookmarks
        if !restored.files.isEmpty { files = restored.files; message = nil }
    }
    /// Providers can finish in any order. Keep the order supplied by Finder.
    @MainActor private final class DropBatch {
        var urls: [URL?]
        var remaining: Int
        init(count: Int) {
            urls = Array(repeating: nil, count: count)
            remaining = count
        }
    }

    /// Resolving paths, checking remote volumes and making bookmarks must not
    /// block pointer handling or layout. Only the final merge touches the UI.
    @concurrent private static func prepareDrop(_ urls: [URL], existing: [ShelfFile], persist: Bool) async -> [(ShelfFile, Data?)] {
        let next = ShelfFile.adding(urls, to: existing)
        return next.dropFirst(existing.count).map { file in
            let reference = persist ? try? file.url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) : nil
            return (file, reference)
        }
    }

    private func finishDrop(_ urls: [URL], generation: Int, completion: @MainActor ([URL]) -> Void) async {
        guard generation == dropGeneration, !urls.isEmpty else { return }
        let existing = files
        let prepared = await Self.prepareDrop(urls, existing: existing, persist: persistence != nil)
        guard generation == dropGeneration, !Task.isCancelled else { return }
        // A second drop may have finished, or the user may have edited the shelf.
        // Never restore an old snapshot over those changes.
        finishRestore()
        let current = existing == files || prepared.isEmpty ? nil : positions
        var additions: [ShelfFile] = []
        for (file, data) in prepared where current?[file.url] == nil {
            if let data, persistence != nil { bookmarks.restore(data, for: file.url, isStale: false) }
            additions.append(file)
        }
        if !additions.isEmpty { files.append(contentsOf: additions) }
        message = additions.isEmpty ? String(localized: "No new accessible files were added.") : nil
        completion(urls)
    }

    func accept(_ providers: [NSItemProvider], then completion: @escaping @MainActor ([URL]) -> Void = { _ in }) -> Bool {
        let compatible = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        let batch = DropBatch(count: compatible.count)
        let generation = dropGeneration
        for (index, provider) in compatible.enumerated() {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                let url: URL?
                if let value = item as? URL { url = value }
                else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let text = item as? String { url = URL(string: text) }
                else { url = nil }
                Task { @MainActor in
                    if let url, url.isFileURL { batch.urls[index] = url }
                    batch.remaining -= 1
                    if batch.remaining == 0 {
                        await self?.finishDrop(batch.urls.compactMap { $0 }, generation: generation, completion: completion)
                    }
                }
            }
        }
        return !compatible.isEmpty
    }
}

struct ShelfDropDelegate: DropDelegate {
    let controller: NotchController
    /// The island's width, to tell the shelf half from the AirDrop half.
    let width: CGFloat
    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL]) ? controller.shows(.files) : controller.shows(.clipboard) && info.hasItemsConforming(to: [.url, .plainText, .image])
    }
    func dropEntered(info: DropInfo) {
        controller.setDropTargeted(true, clipboard: !info.hasItemsConforming(to: [.fileURL]))
        controller.updateDropZone(x: info.location.x, width: width)
    }
    func dropExited(info: DropInfo) { controller.setDropTargeted(false) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        controller.updateDropZone(x: info.location.x, width: width)
        return DropProposal(operation: .copy)
    }
    func performDrop(info: DropInfo) -> Bool {
        let files = info.hasItemsConforming(to: [.fileURL])
        if files, controller.dropZone == .airDrop {
            let accepted = controller.airDrop(info.itemProviders(for: [.fileURL]))
            controller.finishFileDrop()
            return accepted
        }
        let accepted = files ? controller.shelf.accept(info.itemProviders(for: [.fileURL])) : controller.clipboard.accept(info.itemProviders(for: [.url, .plainText, .image]))
        controller.finishFileDrop(clipboard: !files)
        return accepted
    }
}

struct FileShelfView: View {
    @Bindable var shelf: FileShelf
    let dropTargeted: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !shelf.files.isEmpty {
                let selection = shelf.menuSelection
                IslandPaneHeader {
                    if shelf.selectedURLs.count > 1 {
                        Text("\(shelf.selectedURLs.count)").monospacedDigit().foregroundStyle(.tertiary)
                    }
                    Menu {
                        Button("AirDrop…", systemImage: "dot.radiowaves.up.forward") { shelf.actions.airDrop() }
                            .disabled(!shelf.actions.canAirDrop(selection))
                        Button("Compress…", systemImage: "doc.zipper") { shelf.actions.chooseArchiveDestination() }
                        Button("Copy Files", systemImage: "doc.on.doc") { shelf.actions.copy() }
                        Button("Copy Path", systemImage: "link") { shelf.actions.copyPaths() }
                        Button("Reveal in Finder", systemImage: "folder") { shelf.actions.reveal() }
                        Button("Copy to Folder…", systemImage: "folder.badge.plus") { shelf.actions.copyToFolder() }
                        Button("Rename…", systemImage: "pencil") { shelf.actions.rename() }
                        Menu("Image Tools", systemImage: "photo") {
                            Button("Convert to PNG") { shelf.actions.convertImages(to: .png) }
                            Button("Convert to JPEG") { shelf.actions.convertImages(to: .jpeg) }
                            Button("Convert to HEIC") { shelf.actions.convertImages(to: .heic) }
                            Divider()
                            Menu("Resize") {
                                ForEach(ShelfImageTools.resizeOptions, id: \.self) { side in
                                    Button("Longest Side \(side) px") { shelf.actions.resizeImages(longestSide: side) }
                                }
                                Button("Half Size") { shelf.actions.resizeImages(scale: 0.5) }
                            }
                            Divider()
                            Button("Remove Metadata") { shelf.actions.stripImageMetadata() }
                        }.disabled(!selection.contains(where: ShelfImageTools.isImage))
                    } label: {
                        Image(systemName: shelf.compressing ? "hourglass" : "ellipsis.circle").frame(width: 20, height: 20)
                    }.menuStyle(.borderlessButton).fixedSize()
                        .disabled(selection.isEmpty || shelf.compressing)
                        .help("Actions for selected files").accessibilityLabel("File actions")
                    Button { shelf.actions.preview() } label: { Image(systemName: "eye").frame(width: 20, height: 20) }
                        .help("Quick Look · Space").accessibilityLabel("Quick Look").disabled(shelf.files.isEmpty)
                    FileShareButton(shelf: shelf).frame(width: 20, height: 20)
                    Button("Clear") { shelf.clear() }.disabled(shelf.compressing)
                }
            }
            if shelf.files.isEmpty {
                IslandEmptyState(symbol: dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down",
                                 title: dropTargeted ? "Release to Keep Files Here" : "Drop Files Here",
                                 detail: "Drag them out anywhere. They wait while you switch windows or Spaces.", minHeight: 140)
                    .background(.white.opacity(dropTargeted ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: IslandStyle.largeRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: IslandStyle.largeRadius, style: .continuous)
                        .strokeBorder(dropTargeted ? Color.accentColor : .white.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: dropTargeted ? [] : [4, 3])))
                    .animation(IslandStyle.quick, value: dropTargeted)
            } else {
                FileCollection(shelf: shelf).frame(height: 103)
            }
            if let message = shelf.message { Text(message).font(.system(size: 10)).foregroundStyle(.secondary) }
        }.foregroundStyle(.white)
        .task(id: shelf.selectionRevision) { await shelf.checkSelection() }
    }
}
