import Foundation
#if canImport(os)
import os
#endif

struct ClipboardPin: Identifiable, Equatable, Sendable {
    enum Payload: Equatable, Sendable { case text(String), link(URL), image(Data) }
    let id: UUID
    let payload: Payload
    init(id: UUID = UUID(), payload: Payload) { self.id = id; self.payload = payload }
}

/// Pinned clips on disk: a small index plus one PNG per image pin, in a folder only Brim uses.
/// Text and links are only written here because you pinned them.
struct ClipboardPinStore: Sendable {
    let directory: URL
    private var index: URL { directory.appendingPathComponent("pins.json", isDirectory: false) }
    private struct Entry: Codable { let id: UUID; let kind: String; let value: String }

    func save(_ pins: [ClipboardPin]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var entries: [Entry] = []
        var images: Set<String> = []
        for pin in pins {
            switch pin.payload {
            case .text(let text): entries.append(Entry(id: pin.id, kind: "text", value: text))
            case .link(let url): entries.append(Entry(id: pin.id, kind: "link", value: url.absoluteString))
            case .image(let data):
                let name = pin.id.uuidString + ".png"
                images.insert(name)
                let file = directory.appendingPathComponent(name, isDirectory: false)
                // Images never change once pinned, so each is written only once.
                if !manager.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
                entries.append(Entry(id: pin.id, kind: "image", value: name))
            }
        }
        try JSONEncoder().encode(entries).write(to: index, options: .atomic)
        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".png") && !images.contains(name) {
            try? manager.removeItem(at: directory.appendingPathComponent(name, isDirectory: false))
        }
    }
    /// nil when there is an index Brim can't read, so nothing is saved over it and its images stay.
    func load() -> [ClipboardPin]? {
        guard let data = try? Data(contentsOf: index) else { return FileManager.default.fileExists(atPath: index.path) ? nil : [] }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        return entries.compactMap { entry in
            switch entry.kind {
            case "text": return ClipboardPin(id: entry.id, payload: .text(entry.value))
            case "link": return URL(string: entry.value).map { ClipboardPin(id: entry.id, payload: .link($0)) }
            case "image":
                // Only a plain file name inside the store; never follow a path out of it.
                // Mapped, not read: the image stays on disk until it's copied or dragged out.
                guard !entry.value.contains("/"), let image = try? Data(contentsOf: directory.appendingPathComponent(entry.value, isDirectory: false), options: .alwaysMapped) else { return nil }
                return ClipboardPin(id: entry.id, payload: .image(image))
            default: return nil
            }
        }
    }
    func erase() { try? FileManager.default.removeItem(at: directory) }
}

/// Keep atomic replacements ordered, including when a pin is removed while
/// its PNG is still being written. Drain before erasing or quitting.
final class ClipboardWriter: Sendable {
    private let queue = DispatchQueue(label: "Brim.Clipboard.save", qos: .utility)

    func save(_ pins: [ClipboardPin], to store: ClipboardPinStore) {
        queue.async {
            do { try store.save(pins) }
            catch {
                #if canImport(os)
                Log.shelf.error("Clipboard pins couldn’t be saved")
                #endif
            }
        }
    }

    func flush() { queue.sync {} }
}
