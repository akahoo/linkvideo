import Foundation

public struct SharedLinkBatch: Codable, Identifiable, Sendable {
    public let id: UUID
    public let pages: [URL]
    public let createdAt: Date

    public init(pages: [URL], now: Date = Date()) throws {
        guard !pages.isEmpty, pages.count <= 50,
              pages.allSatisfy({ ShareLink.isAllowedPage($0) && $0.absoluteString.utf8.count <= 16_384 }) else {
            throw DouCunError.invalidLink
        }
        id = UUID(); self.pages = pages; createdAt = now
    }

    public static func decode(_ data: Data, now: Date = Date()) throws -> SharedLinkBatch {
        guard data.count <= 128 * 1024 else { throw DouCunError.inputTooLong }
        let batch = try JSONDecoder().decode(Self.self, from: data)
        _ = try SharedLinkBatch(pages: batch.pages, now: now)
        guard now.timeIntervalSince(batch.createdAt) <= 86_400,
              batch.createdAt.timeIntervalSince(now) <= 300 else { throw DouCunError.invalidLink }
        return batch
    }
}

/// Unique atomic files avoid read/modify/write races between the extension and host.
public enum ShareInbox {
    private static func directory(_ container: URL) throws -> URL {
        let root = container.appendingPathComponent("DouCunShareInbox", isDirectory: true)
        if FileManager.default.fileExists(atPath: root.path),
           (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { throw DouCunError.unsafeURL }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var copy = root, values = URLResourceValues(); values.isExcludedFromBackup = true
        try copy.setResourceValues(values)
        return root
    }

    @discardableResult
    public static func write(_ batch: SharedLinkBatch, in container: URL) throws -> URL {
        let root = try directory(container)
        let count = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }.count
        guard count < 50 else { throw DouCunError.tooManyLinks }
        let data = try JSONEncoder().encode(batch)
        _ = try SharedLinkBatch.decode(data)
        let file = root.appendingPathComponent(batch.id.uuidString).appendingPathExtension("json")
        try data.write(to: file, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
        return file
    }

    public static func pending(in container: URL, now: Date = Date()) throws -> [(URL, SharedLinkBatch)] {
        let root = try directory(container)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        var batches = [(URL, SharedLinkBatch)]()
        for file in files where file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            guard (info.fileSize ?? Int.max) <= 128 * 1024,
                  let data = try? Data(contentsOf: file), let batch = try? SharedLinkBatch.decode(data, now: now),
                  file.deletingPathExtension().lastPathComponent == batch.id.uuidString else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            batches.append((file, batch))
        }
        return batches.sorted { $0.1.createdAt < $1.1.createdAt }
    }

    public static func acknowledge(_ file: URL, in container: URL) throws {
        let root = try directory(container)
        guard file.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { throw DouCunError.unsafeURL }
        try FileManager.default.removeItem(at: file)
    }
}
