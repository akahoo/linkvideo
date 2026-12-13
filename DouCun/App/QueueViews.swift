import SwiftUI
import UIKit

struct SaveStageProgress: View {
    let stage: SaveStage
    private var position: Int {
        switch stage {
        case .parsing, .ready: return 0
        case .downloading, .preparing: return 1
        case .writing: return 2
        case .completed: return 3
        default: return -1
        }
    }
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(["解析", "下载", "存入相册"].enumerated()), id: \.offset) { index, title in
                Label(title, systemImage: position > index ? "checkmark.circle.fill" : (position == index ? "circle.inset.filled" : "circle"))
                    .font(.caption.weight(position == index ? .semibold : .regular))
                    .foregroundStyle(position >= index ? Color.teal : Color.secondary)
                if index < 2 { Spacer(minLength: 2) }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(stage.rawValue)
    }
}

struct QueueInputSheet: View {
    @ObservedObject var store: VideoStore
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var submitted = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 160)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("批量作品链接")
                        .accessibilityIdentifier("queue-links-input")
                } header: { Text("粘贴作品链接") }
                  footer: { Text("一行一个链接，也可粘贴多段分享文案。最多保留 50 个任务，按顺序保存。") }
                Section {
                    Button("加入队列") {
                        submitted = true
                        if store.enqueueLinks(text, using: browser) { dismiss() }
                    }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("submit-save-jobs")
                    if submitted { Text(store.queueNotice).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("添加保存任务").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }.tint(.teal)
    }
}

struct QueuedJobsSection: View {
    @ObservedObject var store: VideoStore
    let browser: BrowserModel

    var body: some View {
        Section {
            HStack {
                Text("未完成 \(store.queue.unfinishedCount) / 共 \(store.queue.jobs.count) 个")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if store.queue.unfinishedCount > 0 {
                    Button(store.queue.isPaused ? "继续队列" : "暂停队列") {
                        if store.queue.isPaused { store.resumeQueue(using: browser) }
                        else { store.pauseQueue() }
                    }.font(.subheadline)
                }
            }
            ForEach(store.queue.jobs) { job in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label(job.state.title, systemImage: symbol(job.state))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(job.state == .failed ? Color.orange : Color.teal)
                        Spacer()
                        Text(job.createdAt, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(AlbumSavePolicy.workID(from: job.page).map { "作品 " + $0 } ?? job.page.absoluteString)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if job.state == .failed && !job.detail.isEmpty {
                        Text(job.detail).font(.caption).foregroundStyle(.orange).lineLimit(3)
                    }
                    if [.failed, .cancelled].contains(job.state) {
                        HStack {
                            Button("重新排队") { store.retryQueuedJob(job.id, using: browser) }
                            if !job.detail.isEmpty {
                                Button("复制错误") { UIPasteboard.general.string = "DouCun 任务诊断\n" + SaveDiagnostics.redacted(job.detail) }
                            }
                        }.font(.caption).buttonStyle(.bordered)
                    }
                }.padding(.vertical, 3)
                .swipeActions {
                    Button("移除", role: .destructive) { store.removeQueuedJob(job.id) }
                        .disabled(store.isActiveQueueJob(job.id))
                }
            }
            if !store.queueNotice.isEmpty { Text(store.queueNotice).font(.caption).foregroundStyle(.secondary) }
            if store.queue.jobs.contains(where: { $0.state.isFinished }) {
                Button("清理已结束的任务") { store.clearFinishedJobs() }.font(.footnote)
            }
        } header: { Text("任务队列") }
          footer: { Text("只记录链接和状态，有效期 24 小时。失败任务可单独重新排队；已保存项目仍会跳过。") }
    }

    private func symbol(_ state: SaveJobState) -> String {
        switch state {
        case .pending: return "clock"
        case .running: return "arrow.down.circle"
        case .paused: return "pause.circle"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle"
        case .cancelled: return "xmark.circle"
        }
    }
}
