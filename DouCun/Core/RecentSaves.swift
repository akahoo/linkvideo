import Foundation
import UniformTypeIdentifiers

/// A disposable, bounded index. Never used to decide whether to write to Photos.
struct RecentSaves: Codable {
    struct Entry: Identifiable, Codable {
        let id: String
        // Optional for caches from builds that only stored one cover per work.
        var workID: String?
        var assetID: String?
        var hasOriginalID: Bool { assetID?.isEmpty == false }
        var position: Int?
        var date: Date
        var cover: Data?
        var duration: Int?
        var keys: Set<String> = []
        var live = false
        var video = false

        // Legacy entries may retain duration or a video key without the flag.
        var isVideo: Bool {
            video || duration != nil || (keys.count == 1 && keys.first?.contains(":video:") == true)
        }
        var previewPriority: Int {
            guard hasOriginalID else { return 0 }
            return isVideo ? 3 : live ? 2 : 1
        }
    }

    private(set) var entries: [Entry] = []

    /// One preview per work, in recency order. The picker uses the untouched entries.
    var homeCovers: [Entry] {
        var covers: [Entry] = []
        for entry in entries {
            let work = entry.workID ?? entry.id
            if let index = covers.firstIndex(where: { ($0.workID ?? $0.id) == work }) {
                let keys = covers[index].keys.union(entry.keys)
                let current = covers[index]
                if entry.previewPriority > current.previewPriority ||
                    (entry.previewPriority == current.previewPriority && current.cover == nil && entry.cover != nil) {
                    covers[index] = entry
                }
                covers[index].keys = keys
            } else if covers.count < 6 {
                covers.append(entry)
            }
        }
        return covers
    }

    /// A snapshot keeps preselection and the grid in sync while a save finishes.
    struct SharingSession: Identifiable {
        let id = UUID()
        let entries: [Entry]
        let selection: [String]
        let focusIndex: Int?
    }

    func sharingSession(for cover: Entry? = nil) -> SharingSession {
        let group = cover.map { $0.workID ?? $0.id }
        let indices = entries.indices.filter { (entries[$0].workID ?? entries[$0].id) == group }
        let selection = indices.compactMap { index -> String? in
            guard entries[index].hasOriginalID else { return nil }
            return entries[index].id
        }
        return SharingSession(entries: entries, selection: selection, focusIndex: indices.first)
    }

    mutating func add(work: String, key: String, cover: Data?, video: Bool, duration: Int?, live: Bool,
                      assetID: String? = nil, position: Int? = nil, now: Date = Date()) {
        guard !work.isEmpty, !key.isEmpty else { return }
        var group = entries.filter { $0.workID == work && !$0.keys.contains(key) }
        entries.removeAll { ($0.workID ?? $0.id) == work }
        group.append(Entry(id: work + "|" + key, workID: work, assetID: assetID, position: position,
                           date: now, cover: cover, duration: duration, keys: [key], live: live, video: video))
        group.sort { ($0.position ?? Int.max) < ($1.position ?? Int.max) }
        entries.insert(contentsOf: group, at: 0)
        // Drop the oldest works together, never split a gallery at the cache boundary.
        var works = Set<String>()
        entries = Array(entries.prefix { item in
            works.insert(item.workID ?? item.id)
            return works.count <= 20
        })
    }

    static func load(from file: URL) -> Self {
        guard let data = try? Data(contentsOf: file),
              let result = try? PropertyListDecoder().decode(Self.self, from: data),
              Set(result.entries.map { $0.workID ?? $0.id }).count <= 20 else { return Self() }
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

/// Resolve the whole selection before handing anything to another app.
enum ShareSelection {
    enum Route {
        case files, singleFile, media, compatible

        var isWeChat: Bool { self == .media || self == .compatible }

        func representation(video: Bool) -> Representation {
            switch self {
            case .files, .singleFile: return .original
            case .media: return video ? .movie : .image
            case .compatible: return video ? .compatibleMovie : .original
            }
        }
    }

    enum Representation {
        case original, image, movie, compatibleMovie
    }

    struct ExportedFile {
        let url: URL
        let type: String
        let representation: Representation
    }

    enum ActivityItems {
        case fileURLs([URL])
        case providers([NSItemProvider])
    }

    static func activityItems(for files: [ExportedFile]) -> ActivityItems {
        // Original files and the explicit MP4 retry use UIKit's native file URL path.
        if files.contains(where: { $0.representation == .original || $0.representation == .compatibleMovie }) {
            return .fileURLs(files.map(\.url))
        }
        return .providers(files.map(mediaProvider))
    }

    private static func mediaProvider(_ file: ExportedFile) -> NSItemProvider {
        if file.representation == .movie {
            // One attachment, two ways to request its URL. Don't advertise a generic document.
            let url = file.url
            let provider = NSItemProvider(item: url as NSURL, typeIdentifier: file.type)
            provider.suggestedName = url.lastPathComponent
            if file.type != UTType.movie.identifier {
                provider.registerItem(forTypeIdentifier: UTType.movie.identifier) { completion, _, _ in
                    completion?(url as NSURL, nil)
                }
            }
            return provider
        }
        let provider = NSItemProvider()
        provider.suggestedName = file.url.lastPathComponent
        // Supply original bytes without decoding a whole gallery into UIImages.
        provider.registerDataRepresentation(forTypeIdentifier: file.type, visibility: .all) { callback in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try Data(contentsOf: file.url, options: .mappedIfSafe) }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let data): callback(data, nil)
                    case .failure(let error): callback(nil, error)
                    }
                }
            }
            return nil
        }
        return provider
    }

    static func toggle(_ entry: RecentSaves.Entry, in selection: inout [String]) {
        guard entry.hasOriginalID else { return }
        if let index = selection.firstIndex(of: entry.id) { selection.remove(at: index) }
        else { selection.append(entry.id) }
    }

    static func assetIDs(_ selected: [String], in entries: [RecentSaves.Entry]) -> [String]? {
        guard !selected.isEmpty else { return nil }
        var lookup = [String: String]()
        for entry in entries {
            if let id = entry.assetID, !id.isEmpty { lookup[entry.id] = id }
        }
        let ids = selected.compactMap { lookup[$0] }
        guard ids.count == selected.count, Set(ids).count == ids.count else { return nil }
        return ids
    }
}

/// The activity callback and the sheet dismissal can arrive in either order.
struct ShareContinuation {
    let id: URL
    private var next: Int?
    private var dismissed = false

    private var pendingWeChatShare: Bool

    init(id: URL, weChat: Bool = false) {
        self.id = id
        pendingWeChatShare = weChat
    }

    var offerWeChatFallback: Bool { dismissed && pendingWeChatShare }

    mutating func finish(completed: Bool, failed: Bool, index: Int?, count: Int) {
        if completed && !failed { pendingWeChatShare = false }
        guard completed, !failed, let index, index >= 0, index + 1 < count else {
            next = nil
            return
        }
        next = index + 1
    }

    mutating func sheetClosed() { dismissed = true }

    mutating func takeNext(active: Bool) -> Int? {
        guard active, dismissed else { return nil }
        defer { next = nil }
        return next
    }
}
