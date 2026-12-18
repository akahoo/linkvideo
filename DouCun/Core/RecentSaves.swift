import Foundation
import UniformTypeIdentifiers
import CryptoKit

/// Content identity survives a fresh download. A paired movie is part of a Live Photo.
enum AlbumExport {
    struct Plan: Equatable {
        var missing = [Int]()
        var existing = 0
        var unverified = 0
        var separated = 0
        var silent = 0
        var unrecognized = 0
        var unchecked = 0
    }
    static func fingerprint(_ item: RecentMediaCache.AlbumItem) throws -> String {
        func digest(_ url: URL) throws -> String {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        let primary = try digest(item.primary)
        if let motion = item.motion { return primary + "-" + (try digest(motion)) }
        return primary
    }
    static func plan(keys: [String], receipts: [String:String], present: Set<String>, fullAccess: Bool) -> Plan {
        var result = Plan()
        var seen = Set<String>()
        for (i,key) in keys.enumerated() {
            if let identifier = receipts[key] {
                if present.contains(identifier) { result.existing += 1; continue }
                if !fullAccess { result.unverified += 1; continue }
            }
            if seen.insert(key).inserted { result.missing.append(i) }
        }
        return result
    }
}

/// Private downloads managed separately from Photos and temporary sharing files.
struct RecentMediaCache: Sendable {
    static let local = Self(root: URL.applicationSupportDirectory.appendingPathComponent("DouCun/RecentMedia", isDirectory: true))
    static let io = DispatchQueue(label: "DouCun.recentFiles", qos: .utility)
    let root: URL
    static var maxBytes: Int64 {
        let value = UserDefaults.standard.integer(forKey: "cacheGB")
        return Int64([1,5,10].contains(value) ? value : 1) * 1_000_000_000
    }
    static var days: Int {
        let value = UserDefaults.standard.integer(forKey: "cacheDays")
        return [7, 15, 30].contains(value) ? value : 15
    }
    struct File: Codable, Sendable {
        let token: UUID
        let ext: String
        let bytes: Int64
        var name: String { token.uuidString + "." + ext }
    }
    struct Copy: Codable, Sendable {
        let primary: File
        let motion: File?
        let saved: Date
        var poster: File? = nil
        var names: [String] { [primary.name] + [motion?.name, poster?.name].compactMap { $0 } }
        func valid(days: Int, now: Date) -> Bool {
            now.timeIntervalSince(saved) < Double(days) * 86_400
        }
    }
    private func fileURL(_ file: File) -> URL? {
        guard file.ext.range(of: #"^[a-z0-9]{1,10}$"#, options: .regularExpression) != nil,
              file.bytes > 0 else { return nil }
        return root.appendingPathComponent(file.name)
    }
    func resolve(_ copy: Copy?, motion: Bool = false, days: Int = Self.days, now: Date = Date()) -> URL? {
        guard let copy, copy.valid(days: days, now: now),
              let file = motion ? copy.motion : copy.primary, let url = fileURL(file),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == Int(file.bytes) else { return nil }
        return url
    }
    func poster(_ copy: Copy) -> Data? {
        guard copy.valid(days: Self.days, now: Date()), let file = copy.poster, let url = fileURL(file),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == Int(file.bytes) else { return nil }
        return try? Data(contentsOf: url)
    }
    func store(_ source: URL, motion: URL? = nil, now: Date = Date(), cover: Data? = nil) throws -> Copy {
        let fm = FileManager.default
        var dir = root
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try dir.setResourceValues(settings)
        let total = try ([source] + [motion].compactMap { $0 }).reduce(Int64(0)) {
            try $0 + Int64($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        guard total <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        func save(_ url: URL) throws -> File {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            let file = File(token: UUID(), ext: url.pathExtension.lowercased(), bytes: Int64(size))
            guard let target = fileURL(file) else { throw CocoaError(.fileReadCorruptFile) }
            if let space = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               space < size + 128 * 1024 * 1024 { throw CocoaError(.fileWriteOutOfSpace) }
            do {
                try fm.copyItem(at: url, to: target)
                guard try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else { throw CocoaError(.fileReadCorruptFile) }
                return file
            } catch { try? fm.removeItem(at: target); throw error }
        }
        let primary = try save(source)
        do {
            var copy = Copy(primary: primary, motion: try motion.map(save), saved: now)
            if let cover, Int64(cover.count) <= Self.maxBytes - total {
                let file = File(token: UUID(), ext: "jpg", bytes: Int64(cover.count))
                if let url = fileURL(file), (try? cover.write(to: url, options: .atomic)) != nil { copy.poster = file }
            }
            return copy
        }
        catch { if let url = fileURL(primary) { try? fm.removeItem(at: url) }; throw error }
    }
    /// Keep the consumer's URL alive if the user clears the cache during a share.
    func stage(_ copy: Copy?, motion: Bool = false, to target: URL) throws {
        guard let url = resolve(copy, motion: motion) else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        do { try fm.linkItem(at: url, to: target) }
        catch { try fm.copyItem(at: url, to: target) }
    }
    struct AlbumItem: Sendable {
        let primary: URL
        let video: Bool
        let motion: URL?
    }

    /// Prepare a complete selection before starting Photos transactions.
    func albumItems(_ entries: [RecentSaves.Entry], in folder: URL) throws -> [AlbumItem] {
        let fm = FileManager.default
        guard !entries.isEmpty, !fm.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            return try entries.map { entry in
                guard let copy = entry.cache, entry.live == (copy.motion != nil) else { throw CocoaError(.fileNoSuchFile) }
                let primary = folder.appendingPathComponent(copy.primary.name)
                try stage(copy, to: primary)
                let motion = try copy.motion.map { file in
                    let url = folder.appendingPathComponent(file.name)
                    try stage(copy, motion: true, to: url)
                    return url
                }
                return AlbumItem(primary: primary, video: entry.isVideo, motion: motion)
            }
        } catch { try? fm.removeItem(at: folder); throw error }
    }
    func sweep(keeping names: Set<String>) throws -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        var sum: Int64 = 0
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
            guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { continue }
            let properties = try url.resourceValues(forKeys: keys)
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else { continue }
            if names.contains(url.lastPathComponent) { sum += Int64(properties.fileSize ?? 0) }
            else { try fm.removeItem(at: url) }
        }
        return sum
    }
}

/// History and album duplicate detection are independent of local file eviction.
struct RecentSaves: Codable {
    struct Entry: Identifiable, Codable {
        let id: String
        // Optional for caches from builds that only stored one cover per work.
        var workID: String?
        var assetID: String?
        var cache: RecentMediaCache.Copy?
        var expired: Bool { cache == nil && assetID == nil && cover == nil && workID != nil }
        var hasOriginalID: Bool { assetID?.isEmpty == false || cache != nil }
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
            } else if covers.count < 12 {
                covers.append(entry)
            }
        }
        return covers
    }

    /// Keep tap order independent of new downloads moving to the front of the grid.
    func retainedSelection(_ selection: [String]) -> [String] {
        let available = Set(entries.filter(\.hasOriginalID).map(\.id))
        return selection.filter { available.contains($0) }
    }

    /// Initial selection and scroll target when the picker opens.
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
                      assetID: String? = nil, position: Int? = nil, now: Date = Date(), cache: RecentMediaCache.Copy? = nil) {
        guard !work.isEmpty, !key.isEmpty else { return }
        // Store both originals atomically, then expose them as independent exportable items.
        let companion = key + ":motion-original"
        let split = !live && !video && cache?.motion != nil
        var group = entries.filter {
            $0.workID == work && !$0.keys.contains(key) &&
            (!(split || live) || !$0.keys.contains(companion))
        }
        entries.removeAll { ($0.workID ?? $0.id) == work }
        var primary = cache
        if split, let copy = cache, let clip = copy.motion {
            primary = .init(primary: copy.primary, motion: nil, saved: copy.saved, poster: copy.poster)
            let movie = RecentMediaCache.Copy(primary: clip, motion: nil, saved: copy.saved)
            group.append(Entry(id: work + "|" + companion, workID: work, cache: movie, position: position,
                               date: now, keys: [companion], video: true))
        }
        group.append(Entry(id: work + "|" + key, workID: work, assetID: assetID, cache: primary, position: position,
                           date: now, cover: cover, duration: duration, keys: [key], live: live, video: video))
        group.sort { ($0.position ?? Int.max) < ($1.position ?? Int.max) }
        entries.insert(contentsOf: group, at: 0)
    }

    @discardableResult
    mutating func expire(days: Int, now: Date = Date(), clear: Bool = false,
                         maxBytes: Int64 = RecentMediaCache.maxBytes) -> Bool {
        var bytes: Int64 = 0
        var changed = false
        var copies: [(index: Int, date: Date, bytes: Int64)] = []
        for i in entries.indices {
            let copy = entries[i].cache
            guard copy != nil || entries[i].cover != nil else { continue }
            let date = copy?.saved ?? entries[i].date
            if clear || now.timeIntervalSince(date) >= Double(days) * 86_400 {
                entries[i].cache = nil
                entries[i].cover = nil
                changed = true
                continue
            }
            let media = (copy?.primary.bytes ?? 0) + (copy?.motion?.bytes ?? 0)
            let size = media + (copy?.poster?.bytes ?? 0) + Int64(entries[i].cover?.count ?? 0)
            copies.append((i,date,size))
            bytes += size
        }
        if bytes > maxBytes {
            copies.sort { $0.date == $1.date ? $0.index > $1.index : $0.date < $1.date }
            for copy in copies {
                if bytes <= maxBytes { break }
                entries[copy.index].cache = nil
                entries[copy.index].cover = nil
                bytes -= copy.bytes
                changed = true
            }
        }
        return changed
    }

    static func load(from file: URL) -> Self {
        guard let data = try? Data(contentsOf: file),
              let result = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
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
    // Recompute from touch-down so reversing restores the previous order.
    static func swipe(_ original: [String], ids: [String?], from start: Int, to end: Int) -> [String] {
        guard ids.indices.contains(start), ids.indices.contains(end), let first = ids[start] else { return original }
        let range = stride(from: start, through: end, by: start <= end ? 1 : -1).compactMap { ids[$0] }
        if original.contains(first) {
            let removed = Set(range)
            return original.filter { !removed.contains($0) }
        }
        var seen = Set(original)
        return original + range.filter { seen.insert($0).inserted }
    }

    static func ordered(_ selected: [String], in entries: [RecentSaves.Entry]) -> [RecentSaves.Entry]? {
        guard !selected.isEmpty, Set(selected).count == selected.count else { return nil }
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let result = selected.compactMap { byID[$0] }
        guard result.count == selected.count, result.allSatisfy(\.hasOriginalID) else { return nil }
        let assets = result.compactMap(\.assetID).filter { !$0.isEmpty }
        return Set(assets).count == assets.count ? result : nil
    }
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
