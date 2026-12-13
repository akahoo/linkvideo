import UIKit
import UniformTypeIdentifiers

@MainActor
private final class ShareItemTicket {
    private var continuation: CheckedContinuation<String?, Never>?
    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
    func finish(_ text: String?) {
        let pending = continuation; continuation = nil; pending?.resume(returning: text)
    }
}

@MainActor
final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let action = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private var pages: [URL] = []
    private var loadTask: Task<Void, Never>?
    private var finished = false
    private var container: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "DouCunAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let title = UILabel(); title.text = "保存到 DouCun"; title.font = .preferredFont(forTextStyle: .title2)
        title.adjustsFontForContentSizeCategory = true
        message.text = "正在读取分享的作品链接…"; message.numberOfLines = 0
        message.font = .preferredFont(forTextStyle: .body); message.textColor = .secondaryLabel
        message.adjustsFontForContentSizeCategory = true
        action.configuration = .filled(); action.configuration?.baseBackgroundColor = .systemTeal
        action.setTitle("读取中…", for: .normal); action.isEnabled = false
        action.addTarget(self, action: #selector(submit), for: .touchUpInside)
        action.accessibilityIdentifier = "share-save-links"
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, message, action, cancelButton])
        stack.axis = .vertical; stack.spacing = 22; stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll); scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 32),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            action.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24)
        ])
        loadTask = Task { [weak self] in await self?.readLinks() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated); loadTask?.cancel()
    }

    private func readLinks() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var texts = items.compactMap { $0.attributedContentText?.string }.filter { $0.utf8.count <= 65_536 }
        let providers = items.flatMap({ $0.attachments ?? [] }).filter {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) || $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }
        guard providers.count <= 50 else { message.text = DouCunError.tooManyLinks.localizedDescription; return }
        let loaded = await withTaskGroup(of: (Int, String?).self, returning: [(Int, String?)].self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask { @MainActor [weak self] in (index, await self?.read(provider)) }
            }
            var result = [(Int, String?)]()
            for await value in group { result.append(value) }
            return result.sorted { $0.0 < $1.0 }
        }
        guard !Task.isCancelled else { return }
        guard loaded.allSatisfy({ $0.1 != nil && ($0.1?.utf8.count ?? 0) <= 65_536 }) else {
            message.text = "部分分享内容未能完整读取，请重试或复制作品链接。"
            action.setTitle("未读取完整内容", for: .normal)
            return
        }
        texts += loaded.compactMap(\.1)
        let combined = texts.joined(separator: "\n")
        do {
            pages = try ShareLink.extractAll(from: combined)
            if container != nil {
                message.text = "识别到 \(pages.count) 个作品。加入队列后，返回 DouCun 开始保存。"
                action.setTitle("加入任务队列", for: .normal)
            } else {
                message.text = "识别到 \(pages.count) 个作品。当前签名未开启共享队列，可复制链接后返回 DouCun 保存。"
                action.setTitle("复制链接", for: .normal)
            }
            action.isEnabled = true
        } catch { message.text = error.localizedDescription; action.setTitle("没有可保存的链接", for: .normal) }
    }

    private func read(_ provider: NSItemProvider) async -> String? {
        let type: String
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { type = UTType.url.identifier }
        else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { type = UTType.plainText.identifier }
        else { return nil }
        return await withCheckedContinuation { continuation in
            let ticket = ShareItemTicket(continuation)
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                let text = (item as? URL)?.absoluteString ?? (item as? String)
                Task { @MainActor in ticket.finish(text) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                ticket.finish(nil)
            }
        }
    }

    @objc private func submit() {
        guard !pages.isEmpty, !finished else { return }
        do {
            if let container {
                _ = try ShareInbox.write(SharedLinkBatch(pages: pages), in: container)
                message.text = "已加入队列。返回 DouCun 后开始保存。"
            } else {
                // An explicit user action; never read the clipboard in the extension.
                UIPasteboard.general.string = pages.map(\.absoluteString).joined(separator: "\n")
                message.text = pages.count == 1 ? "已复制。返回 DouCun 后点“保存到相册”即可。" :
                    "已复制。返回 DouCun，点右上角“添加任务”并粘贴，可批量保存。"
            }
            finished = true; action.setTitle("完成", for: .normal)
            cancelButton.isHidden = true
            action.removeTarget(self, action: #selector(submit), for: .touchUpInside)
            action.addTarget(self, action: #selector(close), for: .touchUpInside)
        } catch { message.text = "未能加入队列：" + error.localizedDescription }
    }

    @objc private func close() {
        loadTask?.cancel()
        extensionContext?.completeRequest(returningItems: nil)
    }
}
