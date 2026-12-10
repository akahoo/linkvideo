import Foundation

/// A short-lived recovery intent, not downloaded media or a persistent cookie jar.
/// nil keys means resolution is unfinished; an empty selection means all items were processed.
public struct PendingAlbumSave: Codable, Equatable, Sendable {
    public let page: URL
    public private(set) var remainingKeys: [String]?
    public let force: Bool
    public let createdAt: Date
    public var isComplete: Bool { remainingKeys?.isEmpty == true }

    public init?(page: URL, remainingKeys: [String]?, force: Bool,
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
        self.page = page; self.remainingKeys = remainingKeys; self.force = force; self.createdAt = createdAt
    }

    public mutating func markProcessed(_ key: String) {
        remainingKeys?.removeAll { $0 == key }
    }

    public static func decode(_ data: Data, now: Date = Date()) throws -> PendingAlbumSave {
        guard data.count <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let raw = try JSONDecoder().decode(Self.self, from: data)
        guard let validated = Self(page: raw.page, remainingKeys: raw.remainingKeys, force: raw.force,
                                   createdAt: raw.createdAt, now: now) else { throw CocoaError(.fileReadCorruptFile) }
        return validated
    }
}
