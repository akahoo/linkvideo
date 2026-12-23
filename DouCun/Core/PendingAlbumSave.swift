import Foundation

/// The active page has its own PendingAlbumSave checkpoint. Only trusted work
/// links wait here, never downloaded media URLs or the rest of the clipboard.
struct DownloadQueue: Equatable {
    private(set) var waiting: [URL] = []
    private(set) var failed: [URL] = []
    private struct Pages: Codable {
        let waiting: [URL]
        let failed: [URL]
    }
    static func key(_ url: URL) -> String {
        if let id = AlbumSavePolicy.workID(from: url) { return "work:" + id }
        if url.host?.lowercased() == "v.douyin.com" { return "short:" + url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        return url.absoluteString
    }
    @discardableResult mutating func offer(_ page: URL, active: [URL] = []) -> Bool {
        guard ShareLink.isAllowedPage(page), page.absoluteString.utf8.count <= 16_384 else { return false }
        let id = Self.key(page)
        guard !active.contains(where: { Self.key($0) == id }),
              !waiting.contains(where: { Self.key($0) == id }) else { return false }
        failed.removeAll { Self.key($0) == id }
        waiting.append(page)
        return true
    }
    mutating func remove(_ url: URL) {
        let id = Self.key(url)
        waiting.removeAll { Self.key($0) == id }
        failed.removeAll { Self.key($0) == id }
    }
    mutating func record(_ url: URL, failure: Bool, resolved: URL? = nil) {
        guard ShareLink.isAllowedPage(url), url.absoluteString.utf8.count <= 16_384 else { return }
        remove(url)
        if let resolved, let id = AlbumSavePolicy.workID(from: resolved),
           (url.host?.lowercased() == "v.douyin.com" || AlbumSavePolicy.workID(from: url) == id),
           let link = FailureLog.publicLink(resolved), let work = URL(string: link),
           AlbumSavePolicy.workID(from: work) == id {
            failed.removeAll { Self.key($0) == Self.key(work) }
            if failure { failed.append(work) }
        } else if failure { failed.append(url) }
    }
    mutating func retryFailures() {
        for url in failed { offer(url) }
    }
    mutating func clearWaiting() { waiting.removeAll() }
    func write(to file: URL) throws {
        let data = try JSONEncoder().encode(Pages(waiting: waiting, failed: failed))
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func load(from file: URL, active: [URL], history: FailureLog = FailureLog()) throws -> Self {
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        let pages = try JSONDecoder().decode(Pages.self, from: Data(contentsOf: file))
        var result = Self()
        for url in pages.failed where ShareLink.isAllowedPage(url) && url.absoluteString.utf8.count <= 16_384 {
            result.record(url, failure: true, resolved: history.confirmedPage(for: url))
        }
        for url in pages.waiting { result.offer(url, active: active) }
        return result
    }
}

/// A short-lived recovery intent, not downloaded media or a persistent cookie jar.
/// nil keys means resolution is unfinished; an empty selection means all items were processed.
public struct PendingAlbumSave: Codable, Equatable, Sendable {
    public let page: URL
    public private(set) var remainingKeys: [String]?
    public let fromShare: Bool?
    public let force: Bool
    public let queueID: UUID?
    public private(set) var pausedByUser: Bool?
    public let createdAt: Date
    public var isComplete: Bool { remainingKeys?.isEmpty == true }

    public init?(page: URL, remainingKeys: [String]?, force: Bool, fromShare: Bool? = nil, queueID: UUID? = nil, pausedByUser: Bool = false,
                 createdAt: Date = Date(), now: Date = Date()) {
        guard ShareLink.isAllowedPage(page), page.absoluteString.utf8.count <= 16_384,
              now.timeIntervalSince(createdAt) <= 86_400,
              createdAt.timeIntervalSince(now) <= 300 else { return nil }
        if let remainingKeys {
            guard remainingKeys.count <= 100, Set(remainingKeys).count == remainingKeys.count,
                  let workID = AlbumSavePolicy.workID(from: page),
                  remainingKeys.allSatisfy({ key in
                      AlbumSavePolicy.isPersistableItemKey(key) && key.split(separator: ":")[1] == Substring(workID)
                  }) else { return nil }
        }
        self.page = page; self.remainingKeys = remainingKeys; self.force = force; self.queueID = queueID; self.createdAt = createdAt
        self.fromShare = fromShare
        self.pausedByUser = pausedByUser
    }

    func shouldExportVideo(enabled: Bool, alreadyDownloaded: Bool) -> Bool {
        fromShare == true && enabled && !force && !alreadyDownloaded
    }

    public mutating func markProcessed(_ key: String) {
        remainingKeys?.removeAll { $0 == key }
    }

    public mutating func setUserPaused(_ paused: Bool) { pausedByUser = paused }

    public enum SelectionError: LocalizedError {
        case differentWork, missingItems

        public var errorDescription: String? {
            switch self {
            case .differentWork:
                return "重新解析的页面不是原来的作品，已停止重试。请检查原作品链接。"
            case .missingItems:
                return "部分未完成项目未能重新取得，请使用手动网页处理后重试。"
            }
        }
    }

    /// Match stable item identities against fresh media, never cached signed URLs.
    /// Validate the entire selection before the caller starts any Photos writes.
    public func selectCandidates(from candidates: [VideoCandidate], resolvedPage: URL) throws -> [VideoCandidate] {
        guard let resolvedWork = AlbumSavePolicy.workID(from: resolvedPage),
              AlbumSavePolicy.workID(from: page).map({ $0 == resolvedWork }) ?? true else {
            throw SelectionError.differentWork
        }
        let preferred = AlbumSavePolicy.preferredCandidates(candidates)
        guard let remainingKeys else { return preferred }
        let wanted = Set(remainingKeys)
        let selected = preferred.enumerated().filter { index, candidate in
            wanted.contains(AlbumSavePolicy.itemKey(workID: resolvedWork, candidate: candidate, fallbackIndex: index + 1))
        }
        let found = Set(selected.map { index, candidate in
            AlbumSavePolicy.itemKey(workID: resolvedWork, candidate: candidate, fallbackIndex: index + 1)
        })
        guard found == wanted else { throw SelectionError.missingItems }
        return selected.map(\.element)
    }

    public static func decode(_ data: Data, now: Date = Date()) throws -> PendingAlbumSave {
        guard data.count <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let raw = try JSONDecoder().decode(Self.self, from: data)
        guard let validated = Self(page: raw.page, remainingKeys: raw.remainingKeys, force: raw.force, fromShare: raw.fromShare, queueID: raw.queueID, pausedByUser: raw.pausedByUser ?? false,
                                   createdAt: raw.createdAt, now: now) else { throw CocoaError(.fileReadCorruptFile) }
        // The retired single-photo soundtrack task now resumes as the original still.
        var seen = Set<String>()
        let keys = validated.remainingKeys.map { keys in keys.map { key -> String in
            let parts = key.split(separator: ":")
            return parts[0] == "v3" ? "v1:\(parts[1]):image:1" : key
        }.filter { seen.insert($0).inserted } }
        guard let migrated = Self(page: validated.page, remainingKeys: keys, force: validated.force, fromShare: validated.fromShare, queueID: validated.queueID, pausedByUser: validated.pausedByUser ?? false,
                                  createdAt: validated.createdAt, now: now) else { throw CocoaError(.fileReadCorruptFile) }
        return migrated
    }
}
