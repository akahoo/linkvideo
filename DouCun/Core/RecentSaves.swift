import Foundation

/// A disposable, bounded index. Never used to decide whether to write to Photos.
struct RecentSaves: Codable {
    struct Entry: Identifiable, Codable {
        let id: String
        var date: Date
        var cover: Data?
        var duration: Int?
        var keys: Set<String> = []
        var live = false
        var video = false
    }

    private(set) var entries: [Entry] = []

    mutating func add(work: String, key: String, cover: Data?, video: Bool, duration: Int?, live: Bool, now: Date = Date()) {
        guard !work.isEmpty, !key.isEmpty else { return }
        var entry = Entry(id: work, date: now)
        if let index = entries.firstIndex(where: { $0.id == work }) {
            entry = entries.remove(at: index)
        }
        entry.date = now
        entry.keys.insert(key)
        entry.live = entry.live || live
        entry.video = entry.video || video
        entry.duration = duration ?? entry.duration
        if entry.cover == nil { entry.cover = cover }
        entries.insert(entry, at: 0)
        entries = Array(entries.prefix(20))
    }

    static func load(from file: URL) -> Self {
        guard let data = try? Data(contentsOf: file),
              let result = try? PropertyListDecoder().decode(Self.self, from: data),
              result.entries.count <= 20 else { return Self() }
        return result
    }

    func write(to file: URL) throws {
        if entries.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(self).write(to: file, options: .atomic)
        }
    }
}
