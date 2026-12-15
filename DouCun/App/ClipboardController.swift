import Foundation
import Combine
@preconcurrency import UIKit

/// Foreground activation checks only: no pasteboard observers, polling, persistence or writes.
@MainActor
final class ClipboardController: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var hint = "自动检查只识别网页链接；其他剪贴板内容不会填入或保存。"

    private struct Inspection {
        let token: UUID
        let changeCount: Int
        var readAttempted = false
    }
    private enum ClipboardRead {
        case text(String)
        case unavailable
        case oversized
    }

    private static let maximumTextBytes = 16 * 1024
    private var changes = ClipboardChangeGate()
    private var tickets = ResolutionTicketGate()
    private var inspection: Inspection?
    private var inspectionTask: Task<Void, Never>?
    private var metadataTimeoutTask: Task<Void, Never>?
    private var pendingActivation = false
    private var latestEnabled = false
    private var latestAllowed = true
    private var manualReadInFlight = false
    // This is only the normalized link last inserted by this controller, held in memory.
    private var lastInsertedLink: String?

    /// Call for foreground activation or an explicit enable action, not ordinary clipboard changes.
    func considerAutomaticSave(store: VideoStore, browser: BrowserModel, enabled: Bool, allowed: Bool = true) {
        latestEnabled = enabled
        latestAllowed = allowed
        guard !manualReadInFlight else { return }
        guard enabled else {
            pendingActivation = false
            suspendAutomaticCheck()
            hint = "自动保存已关闭，可点保存按钮手动处理。"
            return
        }
        guard UIApplication.shared.applicationState == .active else {
            suspendAutomaticCheck()
            return
        }
        guard allowed, !store.busy else {
            // An activation was requested, but its changeCount has not been consumed for a read.
            pendingActivation = true
            suspendAutomaticCheck()
            hint = "当前操作结束后再检查本次返回时的剪贴板。"
            return
        }
        pendingActivation = false
        startAutomaticInspection(store: store, browser: browser)
    }

    func resumePendingAutomaticSave(store: VideoStore, browser: BrowserModel, enabled: Bool, allowed: Bool = true) {
        // Always refresh policy, even if no deferred activation exists. Never turn a normal UI
        // update into a new clipboard inspection.
        latestEnabled = enabled
        latestAllowed = allowed
        guard !manualReadInFlight else { return }
        guard enabled else {
            pendingActivation = false
            suspendAutomaticCheck()
            hint = "自动保存已关闭，可点保存按钮手动处理。"
            return
        }
        if !allowed || store.busy {
            if inspection != nil { pendingActivation = true }
            suspendAutomaticCheck()
            return
        }
        guard pendingActivation, UIApplication.shared.applicationState == .active else { return }
        pendingActivation = false
        startAutomaticInspection(store: store, browser: browser)
    }

    /// Invalidate the current request before canceling tasks. An unattempted content read may be
    /// retried on a later real activation; a permission prompt/read is never retried automatically.
    func suspendAutomaticCheck() {
        let task = inspectionTask
        if let token = tickets.active { finishInspection(token, retryUnread: true) }
        task?.cancel()
    }

    func resetInspection() {
        suspendAutomaticCheck()
        changes.reset()
        pendingActivation = false
        hint = "下一次前台检查会重新识别剪贴板链接。"
    }

    private func startAutomaticInspection(store: VideoStore, browser: BrowserModel) {
        guard latestEnabled, latestAllowed, !store.busy,
              UIApplication.shared.applicationState == .active else { return }
        let board = UIPasteboard.general
        let count = board.changeCount
        if inspection?.changeCount == count { return }
        suspendAutomaticCheck()
        // Commit before any possible content-read permission prompt, preventing activation loops.
        guard changes.shouldInspect(count) else { return }
        guard board.hasStrings || board.hasURLs else {
            hint = "剪贴板没有文本或网址，可复制抖音分享链接后返回。"
            store.noteClipboardInspection(outcome: "unsupported-type", didRead: false)
            return
        }

        let token = tickets.begin()
        inspection = Inspection(token: token, changeCount: count)
        checking = true
        hint = "正在检查剪贴板是否包含网页链接…"
        metadataTimeoutTask = Task { @MainActor [weak self, weak store] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
            guard let self, self.tickets.isCurrent(token), self.inspection?.readAttempted == false else { return }
            let task = self.inspectionTask
            self.hint = "剪贴板检测暂未完成，可点保存按钮手动继续；必要时按系统提示授权粘贴。"
            store?.noteClipboardInspection(outcome: "pattern-timeout", didRead: false)
            self.finishInspection(token)
            task?.cancel()
        }
        inspectionTask = Task { @MainActor [weak self, weak store, weak browser] in
            guard let self else { return }
            defer { self.finishInspection(token) }
            do {
                // Public iOS 15+ metadata-only API. Deliberately do not use detectedValues.
                let requested: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.probableWebURL]
                let detected = try await board.detectedPatterns(for: requested)
                guard let store, let browser, self.readyToRead(token: token, count: count, store: store) else { return }
                guard detected.contains(\.probableWebURL) else {
                    self.hint = "剪贴板未识别到网页链接，已跳过自动读取。"
                    store.noteClipboardInspection(outcome: "no-url-pattern", didRead: false)
                    return
                }
                self.metadataTimeoutTask?.cancel()
                self.metadataTimeoutTask = nil
                self.hint = "若系统询问是否允许粘贴，请选择“允许粘贴”；随后会自动保存到相册。"
                // Set before the synchronous getter, which may cause a system paste prompt.
                self.inspection?.readAttempted = true
                let result = self.readClipboard(board)
                guard self.readyToRead(token: token, count: count, store: store) else {
                    store.noteClipboardInspection(outcome: "read-discarded-state-change", didRead: true)
                    return
                }
                switch result {
                case .text(let text):
                    guard let url = self.normalizedLink(text) else {
                        if self.rejectMultiple(text, store: store) { return }
                        self.hint = "剪贴板中的内容不是有效抖音链接，已忽略。"
                        store.noteClipboardInspection(outcome: "not-douyin", didRead: true)
                        return
                    }
                    let normalized = url.absoluteString
                    self.lastInsertedLink = normalized
                    store.input = normalized
                    self.pendingActivation = false
                    self.hint = "已识别抖音链接，交由自动保存流程处理。"
                    store.noteClipboardInspection(outcome: "automatic-douyin-link", didRead: true)
                    self.finishInspection(token)
                    store.saveLink(normalized, using: browser, automatic: true)
                case .unavailable:
                    self.hint = "未取得剪贴板文本；可能需要系统粘贴授权，也可能内容已不可用。可点保存按钮手动继续。"
                    store.noteClipboardInspection(outcome: "content-unavailable", didRead: true)
                case .oversized:
                    self.hint = "剪贴板文本超过 16 KiB，已忽略；请只复制分享链接。"
                    store.noteClipboardInspection(outcome: "content-too-large", didRead: true)
                }
            } catch is CancellationError { }
            catch {
                guard self.tickets.isCurrent(token) else { return }
                // Do not copy localized error descriptions that might expose pasteboard details.
                self.hint = "剪贴板自动检测暂未成功，可点保存按钮手动继续；必要时按系统提示授权粘贴。"
                store?.noteClipboardInspection(outcome: "pattern-error", didRead: false)
            }
        }
    }

    private func readyToRead(token: UUID, count: Int, store: VideoStore) -> Bool {
        guard tickets.isCurrent(token), !Task.isCancelled else { return false }
        guard latestEnabled, latestAllowed, !store.busy,
              UIApplication.shared.applicationState == .active else {
            if latestEnabled && (!latestAllowed || store.busy) { pendingActivation = true }
            finishInspection(token, retryUnread: true)
            return false
        }
        guard UIPasteboard.general.changeCount == count else {
            hint = "剪贴板在检测期间已变化，本次结果已丢弃。可点保存按钮手动继续。"
            return false
        }
        return true
    }

    private func finishInspection(_ token: UUID, retryUnread: Bool = false) {
        guard tickets.finish(token) else { return }
        if retryUnread, inspection?.readAttempted == false { changes.reset() }
        inspection = nil
        metadataTimeoutTask?.cancel(); metadataTimeoutTask = nil
        inspectionTask = nil
        checking = false
    }

    func paste(_ text: String, into store: VideoStore) {
        guard !store.busy else { return }
        suspendAutomaticCheck()
        pendingActivation = false
        _ = changes.shouldInspect(UIPasteboard.general.changeCount)
        guard let url = normalizedLink(text) else {
            if rejectMultiple(text, store: store) { return }
            store.inputWarning = "请粘贴有效的抖音作品链接。"
            return
        }
        lastInsertedLink = nil
        store.input = url.absoluteString
        store.inputWarning = nil
    }

    func manualSave(store: VideoStore, browser: BrowserModel) {
        guard !store.busy else { hint = "请先等待当前保存完成，或取消当前操作。"; return }
        guard UIApplication.shared.applicationState == .active else { hint = "请回到 App 后再点保存。"; return }
        suspendAutomaticCheck()
        pendingActivation = false
        manualReadInFlight = true
        defer { manualReadInFlight = false }
        let board = UIPasteboard.general
        let count = board.changeCount
        // Explicit user action owns this pasteboard change, even if an edited input is preferred.
        _ = changes.shouldInspect(count)
        let currentInput = store.input.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentURL = normalizedLink(currentInput)
        if currentURL == nil && rejectMultiple(currentInput, store: store) { return }
        if let currentURL, currentInput != lastInsertedLink {
            submitManual(currentURL, store: store, browser: browser, outcome: "manual-edited-input", didRead: false,
                         message: "已使用你编辑的输入链接。")
            return
        }

        let canRead = board.hasStrings || board.hasURLs
        let result = canRead ? readClipboard(board) : .unavailable
        guard UIApplication.shared.applicationState == .active, !store.busy else {
            hint = "当前状态已变化，未开始保存；请返回主界面后重试。"
            store.noteClipboardInspection(outcome: "manual-state-changed", didRead: canRead)
            return
        }
        if board.changeCount == count, case .text(let text) = result, let url = normalizedLink(text) {
            submitManual(url, store: store, browser: browser, outcome: "manual-clipboard", didRead: canRead,
                         message: "已读取抖音链接，交由保存流程处理。")
            return
        }
        if case .text(let text) = result, rejectMultiple(text, store: store) { return }
        // A missing/denied/unrelated clipboard must not destroy the existing usable input.
        if let currentURL {
            submitManual(currentURL, store: store, browser: browser, outcome: "manual-existing-input-fallback", didRead: canRead,
                         message: "剪贴板未取得新的有效抖音链接，使用当前输入。")
            return
        }
        let message: String
        switch result {
        case .oversized: message = "剪贴板文本超过 16 KiB，请只复制分享链接，或在输入框中填写链接。"
        case .text: message = "未找到有效的抖音链接。请复制抖音分享文案，或在输入框填写链接后保存。"
        case .unavailable: message = "没有取得可用的剪贴板链接；可能需要系统粘贴授权，也可能剪贴板为空。可按系统提示允许粘贴，或手动输入链接。"
        }
        hint = message
        store.noteClipboardInspection(outcome: "manual-no-valid-link", didRead: canRead)
        store.inputWarning = message
    }

    private func submitManual(_ url: URL, store: VideoStore, browser: BrowserModel, outcome: String, didRead: Bool, message: String) {
        let normalized = url.absoluteString
        lastInsertedLink = normalized
        store.input = normalized
        hint = message
        store.noteClipboardInspection(outcome: outcome, didRead: didRead)
        store.saveLink(normalized, using: browser, automatic: false)
    }

    private func readClipboard(_ board: UIPasteboard) -> ClipboardRead {
        // One chosen getter only. A nil/denied string is not retried through alternate APIs.
        let text: String?
        if board.hasStrings { text = board.string }
        else if board.hasURLs { text = board.url?.absoluteString }
        else { text = nil }
        guard let text, !text.isEmpty else { return .unavailable }
        guard hasReasonableLength(text) else { return .oversized }
        return .text(text)
    }

    private func rejectMultiple(_ text: String, store: VideoStore) -> Bool {
        do { _ = try ShareLink.extract(from: text) }
        catch DouCunError.tooManyLinks {
            store.inputWarning = DouCunError.tooManyLinks.localizedDescription
            return true
        } catch {}
        return false
    }

    private func normalizedLink(_ text: String) -> URL? {
        guard hasReasonableLength(text) else { return nil }
        return try? ShareLink.extract(from: text)
    }

    private func hasReasonableLength(_ text: String) -> Bool {
        text.utf8.prefix(Self.maximumTextBytes + 1).count <= Self.maximumTextBytes
    }
}
