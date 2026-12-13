import Foundation

public enum SaveJobState: String, Codable, Sendable {
    case pending, running, paused, completed, failed, cancelled

    public var title: String {
        switch self {
        case .pending: return "等待保存"
        case .running: return "正在保存"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "保存失败"
        case .cancelled: return "已取消"
        }
    }
    public var isFinished: Bool { [.completed, .failed, .cancelled].contains(self) }
}

public struct SaveJob: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let page: URL
    public let createdAt: Date
    public fileprivate(set) var state: SaveJobState
    public fileprivate(set) var detail: String

    fileprivate init(page: URL, now: Date) {
        id = UUID(); self.page = page; createdAt = now; state = .pending; detail = ""
    }
}

/// User-requested work only: bounded, short-lived link metadata, never media URLs or cookies.
public struct SaveQueue: Codable, Equatable, Sendable {
    public static let maximumJobs = 50
    public private(set) var jobs: [SaveJob] = []
    public private(set) var isPaused = false
    public var next: SaveJob? { isPaused ? nil : jobs.first { $0.state == .pending } }
    public var unfinishedCount: Int { jobs.filter { !$0.state.isFinished }.count }
    public var hasRunnableJobs: Bool { next != nil }

    public init() {}

    public enum QueueError: LocalizedError {
        case full, invalid
        public var errorDescription: String? {
            switch self {
            case .full: return "任务队列已满，最多保留 50 条。请先清理已结束的任务。"
            case .invalid: return "任务记录无效，请重新添加作品链接。"
            }
        }
    }

    private static func identity(_ page: URL) -> String {
        AlbumSavePolicy.workID(from: page).map { "work:" + $0 } ?? page.absoluteString
    }

    @discardableResult
    public mutating func enqueue(_ pages: [URL], now: Date = Date()) throws -> Int {
        guard !pages.isEmpty, pages.count <= Self.maximumJobs,
              pages.allSatisfy({ ShareLink.isAllowedPage($0) && $0.absoluteString.utf8.count <= 16_384 }) else {
            throw QueueError.invalid
        }
        var seen = Set(jobs.filter { !$0.state.isFinished }.map { Self.identity($0.page) })
        let incoming = pages.filter { seen.insert(Self.identity($0)).inserted }
        guard jobs.count + incoming.count <= Self.maximumJobs else { throw QueueError.full }
        var proposed = self
        proposed.jobs += incoming.map { SaveJob(page: $0, now: now) }
        // Reserve room for bounded failure details written as each task finishes.
        guard try JSONEncoder().encode(proposed).count <= 128 * 1024 else { throw QueueError.full }
        self = proposed
        return incoming.count
    }

    @discardableResult
    public mutating func start(_ id: UUID) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              [.pending, .paused].contains(jobs[index].state),
              !jobs.contains(where: { $0.id != id && $0.state == .running }) else { return false }
        jobs[index].state = .running; jobs[index].detail = ""
        return true
    }

    public mutating func finish(_ id: UUID, state: SaveJobState, detail: String = "") {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              [.running, .paused].contains(jobs[index].state), state != .running && state != .pending else { return }
        jobs[index].state = state
        jobs[index].detail = String(SaveDiagnostics.redacted(detail).prefix(500))
    }

    public mutating func pause(_ value: Bool) { isPaused = value }

    @discardableResult
    public mutating func retry(_ id: UUID) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(jobs[index].state) else { return false }
        jobs[index].state = .pending; jobs[index].detail = ""
        return true
    }

    public mutating func remove(_ id: UUID) { jobs.removeAll { $0.id == id && $0.state != .running } }
    public mutating func clearFinished() { jobs.removeAll { $0.state.isFinished } }

    public static func decode(_ data: Data, now: Date = Date()) throws -> SaveQueue {
        guard data.count <= 256 * 1024 else { throw QueueError.invalid }
        var queue = try JSONDecoder().decode(Self.self, from: data)
        guard queue.jobs.count <= maximumJobs, Set(queue.jobs.map(\.id)).count == queue.jobs.count,
              queue.jobs.allSatisfy({ ShareLink.isAllowedPage($0.page) && $0.page.absoluteString.utf8.count <= 16_384 &&
                  $0.detail.utf8.count <= 12_000 && $0.createdAt.timeIntervalSince(now) <= 300 }) else { throw QueueError.invalid }
        queue.jobs.removeAll { now.timeIntervalSince($0.createdAt) > 86_400 }
        for i in queue.jobs.indices {
            // A process death doesn't mean Photos finished. The success ledger decides on retry.
            if queue.jobs[i].state == .running { queue.jobs[i].state = .pending }
            queue.jobs[i].detail = String(SaveDiagnostics.redacted(queue.jobs[i].detail).prefix(500))
        }
        return queue
    }
}
