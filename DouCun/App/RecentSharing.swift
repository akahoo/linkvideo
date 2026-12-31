import SwiftUI
import Photos
import UniformTypeIdentifiers

import ImageIO
import AVKit
import AVFoundation

// One recognizer per sharing screen keeps tracking when a lazy row disappears.
@MainActor
final class ShareSwipe: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    final class Tile: UIView {
        weak var swipe: ShareSwipe?
        var id: String?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { swipe?.attach(self) }
        }
    }

    private let tiles = NSHashTable<Tile>.weakObjects()
    private let pan = UIPanGestureRecognizer()
    private var anchor: Int?
    private var last: Int?
    private var original = [String]()
    private var ids = [String?]()
    private var timer: CADisplayLink?
    var entries: [RecentSaves.Entry] = []
    var selection: Binding<[String]>?

    override init() {
        super.init()
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(track))
    }

    func attach(_ tile: Tile) {
        tiles.add(tile)
        var parent = tile.superview
        while let view = parent {
            if let scroll = view as? UIScrollView {
                guard pan.view !== scroll else { return }
                scroll.addGestureRecognizer(pan)
                scroll.panGestureRecognizer.require(toFail: pan)
                return
            }
            parent = view.superview
        }
    }

    private func index(at point: CGPoint, in scroll: UIScrollView) -> Int? {
        for tile in tiles.allObjects where tile.window != nil && tile.isUserInteractionEnabled {
            if tile.bounds.contains(tile.convert(point, from: scroll)), let id = tile.id {
                return entries.firstIndex { $0.id == id }
            }
        }
        return nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard selection != nil, let scroll = pan.view as? UIScrollView, !scroll.isDecelerating,
              let start = index(at: touch.location(in: scroll), in: scroll),
              entries[start].hasOriginalID else { return false }
        anchor = start
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let v = pan.velocity(in: pan.view)
        return abs(v.x) > abs(v.y)
    }

    @objc private func track() {
        switch pan.state {
        case .began:
            guard let anchor, let selection else { return }
            original = selection.wrappedValue
            ids = entries.map { $0.hasOriginalID ? $0.id : nil }
            apply(anchor)
            timer = CADisplayLink(target: self, selector: #selector(tick))
            timer?.add(to: .main, forMode: .common)
            updateEndpoint()
        case .changed: updateEndpoint()
        case .ended: updateEndpoint(); stop()
        default: stop()
        }
    }

    private func apply(_ end: Int) {
        guard let anchor, last != end else { return }
        last = end
        selection?.wrappedValue = ShareSelection.swipe(original, ids: ids, from: anchor, to: end)
    }

    private func updateEndpoint() {
        guard let scroll = pan.view as? UIScrollView else { return }
        var point = pan.location(in: scroll)
        point.y = min(max(point.y, scroll.bounds.minY + scroll.adjustedContentInset.top + 8),
                      scroll.bounds.maxY - scroll.adjustedContentInset.bottom - 8)
        if let end = index(at: point, in: scroll) { apply(end) }
    }

    @objc private func tick() {
        guard let scroll = pan.view as? UIScrollView, scroll.window != nil else { stop(); return }
        let y = pan.location(in: scroll).y - scroll.bounds.minY
        let inset = scroll.adjustedContentInset
        let bottom = scroll.bounds.height - inset.bottom
        let distance = min(0, y - inset.top - 44) + max(0, y - bottom + 44)
        guard distance != 0 else { return }
        let step = min(44, max(-44, distance)) * 12 * CGFloat(timer?.duration ?? 0)
        scroll.contentOffset.y = max(-inset.top, min(scroll.contentSize.height - bottom, scroll.contentOffset.y + step))
        updateEndpoint()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        anchor = nil
        last = nil
        ids = []
        original = []
    }
}

// Both screens use the same hit target, including the badge and selection circle.
private struct ThumbnailTouch: UIViewRepresentable {
    var swipe: ShareSwipe?
    var id: String?
    let tap: () -> Void

    final class Coordinator: NSObject {
        var actions: ThumbnailTouch
        init(_ actions: ThumbnailTouch) { self.actions = actions }

        @objc func tapped() { actions.tap() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = ShareSwipe.Tile()
        view.swipe = swipe
        view.backgroundColor = .clear
        let click = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        view.addGestureRecognizer(click)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.actions = self
        (view as? ShareSwipe.Tile)?.id = id
        view.isUserInteractionEnabled = context.environment.isEnabled
    }
}

private struct PreviewSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }
}

private struct PreviewTransport: View {
    let player: AVPlayer
    let toggle: () -> Void
    @State private var position = 0.0
    @State private var duration = 0.0
    @Binding var scrubbing: Bool
    @Environment(\.scenePhase) private var phase
    @State private var scrub = PreviewScrub()
    @State private var seekTask: Task<Void, Never>?
    @State private var playing = true

    private func dragChanged(_ active: Bool) {
        if active {
            scrub.begin(playing: player.timeControlStatus != .paused)
            scrubbing = true
            player.pause()
            playing = false
        } else {
            scrub.end()
        }
        seekFrame()
    }

    private func seekFrame() {
        scrub.update(position, duration: duration)
        guard seekTask == nil else { return }
        seekTask = Task { @MainActor in
            while let seconds = scrub.takeTarget() {
                let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
                await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
            }
            seekTask = nil
            if scrub.finish(), phase == .active, player.currentItem != nil {
                player.play()
                playing = true
            }
            scrubbing = scrub.active
        }
    }

    private func time(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    var body: some View {
        HStack {
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
            }.accessibilityLabel(playing ? "暂停" : "继续播放")
            Text(time(position))
            Slider(value: Binding(get: { position }, set: { value in
                position = value
                if scrub.dragging { seekFrame() }
            }), in: 0...max(duration, 0.01), onEditingChanged: dragChanged)
                .disabled(duration <= 0).accessibilityLabel("播放进度")
            Text(time(duration))
        }
        .font(.callout.monospacedDigit()).foregroundStyle(.white).tint(.white).padding()
        .onDisappear {
            seekTask?.cancel()
            seekTask = nil
            scrub = PreviewScrub()
            scrubbing = false
        }
        .task {
            while !Task.isCancelled {
                if let end = player.currentItem?.duration.seconds, end.isFinite, end > 0, !scrub.active {
                    duration = end
                    let now = player.currentTime().seconds
                    if now.isFinite { position = min(end, max(0, now)) }
                    playing = player.timeControlStatus != .paused
                }
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            }
        }
    }
}

// Keep at most the current page and its two neighbors decoded. No AVPlayer
// is created for a neighbor, even when the user drags halfway and turns back.
@MainActor private final class PreviewPoster: ObservableObject {
    @Published private(set) var image: UIImage?
    private var job: Task<Void, Never>?

    init(_ entry: RecentSaves.Entry) {
        job = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                if let copy = entry.cache {
                    if !entry.isVideo, let url = RecentMediaCache.local.resolve(copy),
                       let frame = ImageSupport.thumbnail(url, maximumPixels: 1440) { return UIImage(cgImage: frame) }
                    if let data = RecentMediaCache.local.poster(copy), let image = UIImage(data: data) {
                        return image.preparingForDisplay() ?? image
                    }
                }
                return entry.cover.flatMap { UIImage(data: $0) }
            }.value
            if !Task.isCancelled { self?.image = loaded }
        }
    }

    deinit { job?.cancel() }
}

private struct PreviewPage: View {
    @ObservedObject var poster: PreviewPoster
    var overlay: AnyView?

    var body: some View {
        ZStack {
            Color.black
            if let still = poster.image { Image(uiImage: still).resizable().scaledToFit() }
            else { ProgressView().tint(.white) }
            if let overlay { overlay }
        }.ignoresSafeArea()
    }
}

private struct PreviewPager: UIViewControllerRepresentable {
    let items: [RecentSaves.Entry]
    let index: Int
    let overlay: AnyView
    let begin: () -> Void
    let finish: (Int) -> Void
    let exit: () -> Void
    let toggle: () -> Void

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var owner: PreviewPager
        var pages: [Int: UIHostingController<PreviewPage>] = [:]
        var moving = false
        init(_ owner: PreviewPager) { self.owner = owner }

        func installGestures(on root: UIView) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(endSwipe(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            root.addGestureRecognizer(pan)
            // This view includes the black bars, but not the overlaid transport or exit button.
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            root.addGestureRecognizer(tap)
            tap.require(toFail: pan)
            // Resolve the direction before the pager can enter willTransitionTo.
            // Keep UIKit's own scroll-view delegate and horizontal paging physics.
            for scroll in root.subviews.compactMap({ $0 as? UIScrollView }) {
                scroll.panGestureRecognizer.require(toFail: pan)
                tap.require(toFail: scroll.panGestureRecognizer)
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard !moving, let pan = gesture as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: pan.view)
            let direction = delta == .zero ? pan.velocity(in: pan.view) : delta
            return PreviewSwipe.prefersExit(dx: direction.x, dy: direction.y)
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard tap.state == .ended, !moving else { return }
            owner.toggle()
        }

        @objc private func endSwipe(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended else { return }
            let delta = pan.translation(in: pan.view)
            if PreviewSwipe.shouldDismiss(dx: delta.x, dy: delta.y,
                                          velocityY: pan.velocity(in: pan.view).y, turning: moving) {
                owner.exit()
            }
        }

        func page(_ index: Int) -> UIHostingController<PreviewPage>? {
            guard owner.items.indices.contains(index) else { return nil }
            if let page = pages[index] { return page }
            let page = UIHostingController(rootView: PreviewPage(poster: PreviewPoster(owner.items[index]),
                overlay: index == owner.index ? owner.overlay : nil))
            page.view.tag = index
            page.view.backgroundColor = .black
            pages[index] = page
            return page
        }

        func update() {
            guard !moving else { return }
            let index = owner.index
            pages = pages.filter { abs($0.key - index) <= 1 }
            page(index)?.rootView.overlay = owner.overlay
            _ = page(index - 1)
            _ = page(index + 1)
        }

        func pageViewController(_ controller: UIPageViewController, viewControllerBefore view: UIViewController) -> UIViewController? {
            page(view.view.tag - 1)
        }
        func pageViewController(_ controller: UIPageViewController, viewControllerAfter view: UIViewController) -> UIViewController? {
            page(view.view.tag + 1)
        }
        func pageViewController(_ controller: UIPageViewController, willTransitionTo pending: [UIViewController]) {
            moving = true
            owner.begin()
        }
        func pageViewController(_ controller: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            moving = false
            guard completed, let next = controller.viewControllers?.first?.view.tag else {
                owner.finish(owner.index)
                update()
                return
            }
            for case let old as UIHostingController<PreviewPage> in previousViewControllers {
                old.rootView.overlay = nil
            }
            owner.finish(next)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        let bridge = context.coordinator
        controller.dataSource = bridge
        controller.delegate = bridge
        if let first = bridge.page(index) { controller.setViewControllers([first], direction: .forward, animated: false) }
        bridge.installGestures(on: controller.view)
        return controller
    }
    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.owner = self
        context.coordinator.update()
    }
    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        controller.dataSource = nil
        controller.delegate = nil
        coordinator.pages.removeAll()
    }
}

// Decode one frame at a time off the UI thread, respecting the source timing.
private actor PreviewFrames {
    private let source: CGImageSource
    private let count: Int
    private var index = 0
    init?(_ url: URL) {
        guard let input = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(input) > 1 else { return nil }
        source = input
        count = CGImageSourceGetCount(input)
    }

    func next() -> (CGImage, Double)? {
        guard !Task.isCancelled else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let formats = [(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
                       (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
                       (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)]
        var delay = 0.1
        for (key, raw, normal) in formats {
            if let meta = props?[key] as? [CFString: Any], let n = (meta[raw] ?? meta[normal]) as? NSNumber {
                if n.doubleValue.isFinite && n.doubleValue >= 0.01 { delay = min(60, n.doubleValue) }
                break
            }
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
        index = (index + 1) % count
        return (image, delay)
    }
}

private struct AnimatedPreview: View {
    let frames: PreviewFrames
    let poster: UIImage
    let active: Bool
    @State private var frame: UIImage?
    var body: some View {
        Image(uiImage: frame ?? poster).resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black)
            .task(id: active) {
                guard active else { return }
                while !Task.isCancelled {
                    let start = ProcessInfo.processInfo.systemUptime
                    guard let (image, delay) = await frames.next(), !Task.isCancelled else { return }
                    frame = UIImage(cgImage: image)
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    do { try await Task.sleep(nanoseconds: UInt64(max(0.005, delay - elapsed) * 1e9)) }
                    catch { return }
                }
            }
    }
}

private struct GalleryBackArrow: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 10, y: 2))
            path.addLine(to: CGPoint(x: 2, y: 10))
            path.addLine(to: CGPoint(x: 10, y: 18))
        }
        .stroke(style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        .foregroundStyle(.tint)
        .frame(width: 12, height: 20)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

struct RecentVideoPreview: View {
    let journal: FailureJournal
    private let onBack: () -> Void
    @State private var items: [RecentSaves.Entry]
    @State private var index: Int
    @State private var photo: UIImage?
    @State private var frames: PreviewFrames?
    private var entry: RecentSaves.Entry { items[index] }

    init(entry: RecentSaves.Entry, entries: [RecentSaves.Entry], journal: FailureJournal, onBack: @escaping () -> Void = {}) {
        self.journal = journal
        self.onBack = onBack
        let available = entries.filter { !$0.expired }
        let start = available.firstIndex { $0.id == entry.id }
        _items = State(initialValue: start == nil ? [entry] : available)
        _index = State(initialValue: start ?? 0)
    }

    private func move(_ delta: Int) {
        let next = index + delta
        guard items.indices.contains(next) else { return }
        let destination = items[next]
        releasePlayer(keepAudio: destination.live || destination.isVideo)
        photo = nil
        frames = nil
        useOriginal = false
        error = nil
        index = next
        generation = UUID()
    }

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var previousAudio: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    @Environment(\.scenePhase) private var phase
    @State private var resourceURL: URL?
    @State private var useOriginal = false
    @State private var started = false
    @State private var pausedByUser = false
    @State private var scrubbing = false
    @State private var request: PHImageRequestID?
    @State private var generation = UUID()
    @State private var error: String?
    @State private var needsAccess = false

    @State private var exiting = false
    @State private var shareOptions = false
    @State private var shareTask: Task<Void, Never>?
    @State private var previewBatch: OriginalBatch?
    @State private var gifInput: GIFInput?
    @State private var shareFolder: URL?
    @State private var shareFailure: String?

    private func shareCurrent(_ route: ShareSelection.Route) {
        guard !turning, !exiting, shareTask == nil, shareFolder == nil else { return }
        guard let current = ShareSelection.previewMedia(at: index, in: items) else {
            shareFailure = "缺少原件，请重新下载。"
            return
        }
        pausedByUser = true
        player?.pause()
        shareTask = Task { @MainActor in
            defer { shareTask = nil }
            do {
                let files = try await OriginalBatch.export(current, route: route, offset: 0, preview: true) { _ in }
                guard !Task.isCancelled else { ShareStorage.retire(files.id); return }
                shareFolder = files.id
                previewBatch = files
            } catch {
                if !Task.isCancelled { shareFailure = error.localizedDescription }
            }
        }
    }

    private func togglePlayback() {
        guard !scrubbing, !turning, !exiting, phase == .active, let player, let item = player.currentItem else { return }
        let action = PreviewPlayback.tap(playing: player.timeControlStatus != .paused,
                                         position: player.currentTime().seconds, duration: item.duration.seconds)
        pausedByUser = action == .pause
        if pausedByUser {
            player.pause()
        } else {
            if action == .replay { player.seek(to: .zero) }
            activatePreviewAudio()
            player.play()
        }
    }

    private func exitPreview() {
        guard !exiting else { return }
        exiting = true
        dismiss()
    }

    @State private var turning = false
    @State private var resumeAfterTurn = false

    private func beginTurn() {
        guard !turning else { return }
        turning = true
        resumeAfterTurn = player.map { $0.timeControlStatus != .paused } ?? false
        if resumeAfterTurn { player?.pause() }
    }

    private func finishTurn(_ next: Int) {
        turning = false
        if next != index { move(next - index) }
        else if resumeAfterTurn && phase == .active && !exiting { player?.play() }
        resumeAfterTurn = false
    }

    @ViewBuilder private var activeMedia: some View {
        if let player {
            PreviewSurface(player: player).background(started ? Color.black : Color.clear).allowsHitTesting(false)
                .id(generation)
        } else if let frames, let photo {
            AnimatedPreview(frames: frames, poster: photo, active: phase == .active && !turning && !exiting).id(generation)
        } else if let photo {
            Image(uiImage: photo).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black)
        } else if let error {
            VStack(spacing: 18) {
                Text(error).multilineTextAlignment(.center).foregroundStyle(.white)
                if needsAccess {
                    Button("设置软件权限") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                Button("重新加载") { generation = UUID() }
            }.buttonStyle(.borderedProminent).padding()
        }
    }

    private var header: some View {
        ZStack {
            Text("\(index + 1) / \(items.count)").monospacedDigit()
            HStack {
                Button {
                    guard !exiting else { return }
                    onBack()
                    exitPreview()
                } label: { GalleryBackArrow() }
                .buttonStyle(.plain)
                .accessibilityLabel("返回最近保存")
                Spacer()
                Button("分享") { shareOptions = true }
                    .padding(.horizontal, 14).frame(minHeight: 44).background(.black.opacity(0.65), in: Capsule())
                    .disabled(scrubbing || turning || exiting || shareFolder != nil)
                    .confirmationDialog("", isPresented: $shareOptions, titleVisibility: .hidden) {
                        Button("分享源文件") { shareCurrent(.files) }
                        Button("分享到微信") { shareCurrent(.media) }
                        if let player, let asset = player.currentItem?.asset {
                            Button("制作 GIF 动图") {
                                player.pause()
                                pausedByUser = true
                                gifInput = GIFInput(asset: asset, gif: nil, position: entry.isMotionPhoto ? nil : player.currentTime().seconds)
                            }
                        } else if entry.cache?.primary.ext.lowercased() == "gif", frames != nil {
                            Button("压缩 GIF") {
                                guard let file = RecentMediaCache.local.resolve(entry.cache) else { shareFailure = "缓存已过期"; return }
                                gifInput = GIFInput(asset: nil, gif: file, position: nil)
                            }
                        }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
        .font(.body.weight(.medium)).foregroundStyle(.white).tint(.white)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewPager(items: items, index: index, overlay: AnyView(activeMedia),
                         begin: beginTurn, finish: finishTurn, exit: exitPreview, toggle: togglePlayback)
            .ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Spacer()
                if entry.showsPreviewControls, let player, !turning {
                    PreviewTransport(player: player, toggle: togglePlayback, scrubbing: $scrubbing).id(generation).background(Color.black.opacity(0.65))
                }
            }
        }
        .allowsHitTesting(!exiting && shareTask == nil)
        .overlay {
            if shareTask != nil {
                VStack(spacing: 16) {
                    ProgressView("正在准备分享文件…")
                    Button("取消") { shareTask?.cancel() }
                }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(item: $gifInput) { GIFEditor(input: $0, journal: journal) }
        .sheet(item: $previewBatch, onDismiss: {
            if let shareFolder { ShareStorage.retire(shareFolder) }
            shareFolder = nil
        }) { files in
            OriginalActivity(batch: files) { _, error in
                guard shareFolder == files.id else { return }
                previewBatch = nil
                if let error { shareFailure = error.localizedDescription }
            }
        }
        .alert("分享未完成", isPresented: Binding(get: { shareFailure != nil }, set: { if !$0 { shareFailure = nil } })) {
            Button("确定", role: .cancel) {}
        } message: { Text(shareFailure ?? "") }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .task(id: generation) { await load(generation) }
        // Use the presenting scene, not the detached hosting controller of a neighboring page.
        .task(id: phase == .active && !exiting ? player.map(ObjectIdentifier.init) : nil) {
            if let player, phase == .active, !started, !exiting { await start(player, token: generation) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let player, let item = event.object as? AVPlayerItem, player.currentItem === item,
                  entry.isMotionPhoto, !pausedByUser, !turning, !exiting, phase == .active else { return }
            player.seek(to: .zero)
            player.play()
        }
        .onDisappear {
            shareTask?.cancel()
            generation = UUID()
            releasePlayer()
        }
    }

    private func activatePreviewAudio() {
        let audio = AVAudioSession.sharedInstance()
        do {
            if previousAudio == nil {
                let previous = (audio.category, audio.mode, audio.categoryOptions)
                try audio.setCategory(.playback, mode: .moviePlayback)
                previousAudio = previous
            }
            try audio.setActive(true)
        } catch {
            // An interruption can deny activation. Keep video playback available.
            return
        }
    }

    private func releasePlayer(keepAudio: Bool = false) {
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if !keepAudio, let previousAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(previousAudio.category, mode: previousAudio.mode, options: previousAudio.options)
            self.previousAudio = nil
        }
        started = false
        pausedByUser = false
        if let resourceURL { Task.detached(priority: .utility) { TransferFiles.remove(resourceURL) } }
        resourceURL = nil
    }

    // Start only once the player view is mounted and the item can render.
    @MainActor private func start(_ video: AVPlayer, token: UUID) async {
        guard let item = video.currentItem else { return }
        var readyTicks = 0
        let initialTime = video.currentTime().seconds
        var attempts = 0
        while attempts < 100 {
            guard !Task.isCancelled, token == generation, player === video else { return }
            if turning || pausedByUser || scrubbing {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                continue
            }
            attempts += 1
            if item.status == .failed || video.status == .failed { break }
            if readyTicks > 0 && video.currentTime().seconds > (initialTime.isFinite ? initialTime : 0) {
                started = true
                return
            }
            if item.status == .readyToPlay {
                if readyTicks == 0 || (readyTicks == 10 && video.timeControlStatus == .paused) {
                    activatePreviewAudio()
                    video.playImmediately(atRate: 1)
                }
                readyTicks += 1
                if readyTicks >= 40 { break }
            }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
        }
        guard !Task.isCancelled, token == generation, player === video else { return }
        retryOriginal()
    }

    private func retryOriginal() {
        releasePlayer()
        if useOriginal {
            error = "视频未能开始播放，请重新加载或重新下载。"
        } else {
            useOriginal = true
            generation = UUID()
        }
    }

    @MainActor private func load(_ token: UUID) async {
        guard token == generation, !Task.isCancelled else { return }
        let entry = self.entry
        error = nil
        needsAccess = false
        let paired = entry.isMotionPhoto
        if !paired && !entry.isVideo {
            let result = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                if let url = RecentMediaCache.local.resolve(entry.cache),
                   let picture = ImageSupport.thumbnail(url, maximumPixels: 2560) {
                    return UIImage(cgImage: picture)
                }
                return entry.cover.flatMap { UIImage(data: $0) }
            }.value
            guard token == generation, !Task.isCancelled else { return }
            photo = result
            if let copy = entry.cache {
                let decoded = await Task.detached(priority: .userInitiated) { () -> PreviewFrames? in
                    guard let url = RecentMediaCache.local.resolve(copy),
                          ["gif", "png", "apng", "webp"].contains(copy.primary.ext.lowercased()) else { return nil }
                    return PreviewFrames(url)
                }.value
                guard token == generation, !Task.isCancelled else { return }
                frames = decoded
            }
            if entry.cache == nil, let id = entry.assetID,
               let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .highQualityFormat
                request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2560, height: 2560),
                    contentMode: .aspectFit, options: options) { image, _ in
                    DispatchQueue.main.async {
                        guard token == generation else { return }
                        if let image { photo = image }
                        else if photo == nil { error = "照片不可用，请重新下载。" }
                    }
                }
            } else if result == nil { error = "照片不可用，请重新下载。" }
            return
        }
        if let copy = entry.cache {
            let staged = await Task.detached(priority: .userInitiated) { () -> URL? in
                let file = paired ? copy.motion : copy.primary
                guard let file, let target = try? TransferFiles.newURL(extension: file.ext) else { return nil }
                do {
                    try RecentMediaCache.local.stage(copy, motion: paired, to: target)
                    return target
                } catch { TransferFiles.remove(target); return nil }
            }.value
            guard !Task.isCancelled, token == generation else {
                if let staged { TransferFiles.remove(staged) }
                return
            }
            guard let staged else { error = "视频缓存不可用，请重新下载。"; return }
            resourceURL = staged
            useOriginal = true
            let asset = AVURLAsset(url: staged)
            _ = try? await asset.load(.isPlayable)
            guard !Task.isCancelled, token == generation else { return }
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            return
        }
        guard let id = entry.assetID, !id.isEmpty else {
            error = "这条旧记录只有封面，请到系统相册播放视频。"
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard !Task.isCancelled, token == generation else { return }
        guard status == .authorized || status == .limited else {
            needsAccess = true
            error = "请允许 DouCun 读取要预览的视频。"
            return
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive) else {
            needsAccess = status == .limited
            error = "找不到视频，请确认原件仍在相册中，且已授权读取。"
            return
        }
        if useOriginal || asset.mediaType == .image {
            useOriginal = true
            let type: PHAssetResourceType = asset.mediaType == .image ? .pairedVideo : .video
            guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == type }) else {
                error = "未找到对应的视频原件。"
                return
            }
            do {
                let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "mov"
                let url = try TransferFiles.newURL(extension: ext)
                defer { if resourceURL != url { TransferFiles.remove(url) } }
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
                guard token == generation, !Task.isCancelled else { return }
                resourceURL = url
                player = AVPlayer(url: url)
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                self.error = "读取视频原件失败。\(error.localizedDescription)"
            }
            return
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
            DispatchQueue.main.async {
                guard token == generation else { return }
                request = nil
                guard let item else { retryOriginal(); return }
                player = AVPlayer(playerItem: item)
            }
        }
    }
}

private struct CachedPoster: View {
    let copy: RecentMediaCache.Copy
    let video: Bool
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: video ? "film" : "photo").foregroundStyle(.secondary) }
        }
        .task(id: copy.primary.token) {
            image = nil
            let file = copy
            let bytes = await Task.detached(priority: .utility) { RecentMediaCache.local.poster(file) }.value
            if !Task.isCancelled, let bytes { image = UIImage(data: bytes) }
        }
        .onDisappear { image = nil }
    }
}

struct RecentRow: View {
    let entries: [RecentSaves.Entry]
    let selected: [String]?
    var swipe: ShareSwipe? = nil
    let tap: (RecentSaves.Entry) -> Void
    @AppStorage("palette") private var palette = Palette.defaultTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var spacing: CGFloat { swipe == nil ? 5 : 3 }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3), spacing: spacing) {
            ForEach(entries) { entry in
                tile(entry, number: selected?.firstIndex(of: entry.id).map { $0 + 1 })
            }
        }

    }

    private func tile(_ entry: RecentSaves.Entry, number: Int?) -> some View {
        let selectable = selected == nil ? !entry.expired : entry.hasOriginalID
        let shape = RoundedRectangle(cornerRadius: swipe == nil ? 13 : 8, style: .continuous)
        return shape.fill(.tint.opacity(0.1)).aspectRatio(5.0 / 6.0, contentMode: .fit)
            .overlay {
                if entry.expired {
                    Text("缓存已过期").font(.caption).foregroundStyle(.secondary)
                } else if let copy = entry.cache {
                    CachedPoster(copy: copy, video: entry.isVideo)
                } else if let data = entry.cover, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: entry.isVideo ? "film" : "photo").foregroundStyle(.secondary)
                }
            }
            .clipShape(shape)
            .overlay(shape.fill(.black.opacity(number == nil ? 0 : 0.16)))
            .overlay(alignment: .bottomTrailing) {
                if entry.keys.count > 1 || entry.live || entry.isVideo || !entry.hasOriginalID {
                    Text(badge(entry)).font(.caption2.bold()).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.62), in: Capsule()).padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected != nil && selectable {
                    ZStack {
                        Circle().fill(number == nil ? Color.black.opacity(0.2) : palette.button)
                        Circle().strokeBorder(.white, lineWidth: 1.6)
                        if let number {
                            Text(String(number)).font(.caption.bold()).foregroundStyle(palette.foreground)
                                .lineLimit(1).minimumScaleFactor(0.6).padding(3)
                        }
                    }.frame(width: 25, height: 25).shadow(color: .black.opacity(0.18), radius: 1).padding(6)
                }
            }
            .scaleEffect(number == nil || reduceMotion ? 1 : 0.965)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: number != nil)
            .contentShape(Rectangle())
            .overlay {
                ThumbnailTouch(swipe: swipe, id: entry.id) {
                    if selectable { activate(entry) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(number == nil ? [] : .isSelected)
            .accessibilityLabel("\(badge(entry))，\(entry.date.formatted())")
            .accessibilityValue(number.map { "已选，第 \($0) 项" } ?? "")
            .accessibilityHint(!selectable ? "请重新下载" : selected == nil ? "预览" : "切换选择")
            .accessibilityAction { if selectable { activate(entry) } }
    }

    private func activate(_ entry: RecentSaves.Entry) {
        if selected != nil { UISelectionFeedbackGenerator().selectionChanged() }
        tap(entry)
    }

    private func badge(_ item: RecentSaves.Entry) -> String {
        if item.keys.count > 1 { return (item.isVideo ? "▶ " : "") + "\(item.keys.count) 项" }
        if !item.hasOriginalID { return item.expired ? "需重新下载" : "仅预览" }
        if item.live { return "实况" }
        if let seconds = item.duration { return String(format: "▶ %d:%02d", seconds / 60, seconds % 60) }
        return item.isVideo ? "视频" : "图片"
    }
}

/// Serialize checks and writes even if the picker is dismissed and immediately reopened.
actor AlbumWriter {
    static let shared = AlbumWriter()
    private let receiptsKey = "albumExportIDs.v1"

    private let createdKey = "albumCreatedIDs.v1"
    private let inferredKey = "albumInferredIDs.v1"
    private var createdIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: createdKey) ?? [])
    }

    private func inspection(scope: Set<String>? = nil) throws -> (DownloadRemoval.Plan, [PHAsset]) {
        let defaults = UserDefaults.standard
        let created = createdIDs
        let inferred = Set(defaults.stringArray(forKey: inferredKey) ?? [])
        let receipts = defaults.dictionary(forKey: receiptsKey) as? [String:String] ?? [:]
        let legacy = Set(receipts.values).subtracting(inferred)
        let owned = created.union(legacy)
        let ids = scope.map { owned.intersection($0) } ?? owned
        var plan = DownloadRemoval.Plan()
        guard !ids.isEmpty else { return (plan, []) }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            throw MediaOperationError(message: "需要完整照片访问权限才能核对已保存的内容。未删除任何文件，可在系统设置中授权后重试。")
        }
        var targets = [PHAsset]()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        for i in 0..<assets.count {
            let asset = assets.object(at: i)
            let id = asset.localIdentifier
            guard asset.sourceType == .typeUserLibrary, asset.canPerform(.delete),
                  asset.mediaType == .image || asset.mediaType == .video else { continue }
            let original = created.contains(id) ? nil : PHAssetResource.assetResources(for: asset)
                .first(where: { $0.type == .photo || $0.type == .video })?.originalFilename
            guard DownloadRemoval.eligible(id: id, created: created, legacy: legacy, original: original) else { continue }
            if asset.mediaType == .image { plan.photos.insert(id) } else { plan.videos.insert(id) }
            targets.append(asset)
        }
        plan.skipped = assets.count - targets.count
        return (plan, targets)
    }

    // Album membership never grants permission to remove an asset.
    func organize(requestAccess: Bool = false) async {
        if requestAccess && PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard !exporting, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        organizeOwned()
    }

    private func organizeOwned() {
        let defaults = UserDefaults.standard
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let albumKey = "groupAlbumID.v1", doneKey = "groupedAssets.v1"
        let previous = defaults.string(forKey: albumKey)
        var album = previous.flatMap { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject }
        if album == nil {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "title == %@", "DouCun")
            album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
        }
        var done = previous == album?.localIdentifier && album != nil ? Set(defaults.stringArray(forKey: doneKey) ?? []) : []
        let receipts = defaults.dictionary(forKey: receiptsKey) as? [String:String] ?? [:]
        let pending = createdIDs.union(receipts.values).subtracting(done)
        guard !pending.isEmpty, let (_, assets) = try? inspection(scope: pending), !assets.isEmpty else { return }
        var existing = Set<String>()
        if let album {
            guard album.canPerform(.addContent) else { return }
            let contents = PHAsset.fetchAssets(in: album, options: nil)
            for i in 0..<contents.count { existing.insert(contents.object(at: i).localIdentifier) }
        }
        let additions = assets.filter { !existing.contains($0.localIdentifier) }
        var identifier = album?.localIdentifier
        do {
            if !additions.isEmpty {
                try PHPhotoLibrary.shared().performChangesAndWait {
                    if let album {
                        guard let request = PHAssetCollectionChangeRequest(for: album) else { identifier = nil; return }
                        request.addAssets(additions as NSArray)
                    } else {
                        let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "DouCun")
                        request.addAssets(additions as NSArray)
                        identifier = request.placeholderForCreatedAssetCollection.localIdentifier
                    }
                }
            }
            guard let identifier else { return }
            done.formUnion(assets.map { $0.localIdentifier })
            defaults.set(identifier, forKey: albumKey)
            defaults.set(Array(done), forKey: doneKey)
        } catch {
            // Never retry the media write. The next foreground pass retries membership only.
            return
        }
    }

    func reviewRemoval(items: [RecentSaves.Entry]? = nil) async throws -> DownloadRemoval.Plan {
        guard !exporting else { throw MediaOperationError(message: "请等相册导出完成后重试。") }
        exporting = true
        defer { exporting = false }
        if !createdIDs.isEmpty || !(UserDefaults.standard.dictionary(forKey: receiptsKey) ?? [:]).isEmpty {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard let items else { return try inspection().0 }
        let receipts = UserDefaults.standard.dictionary(forKey: receiptsKey) as? [String:String] ?? [:]
        var scope = Set(items.compactMap { $0.assetID })
        let cached = items.filter { $0.cache != nil }
        if !cached.isEmpty && !receipts.isEmpty {
            let folder = ShareStorage.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let keys = try RecentMediaCache.local.albumItems(cached, in: folder).map(AlbumExport.fingerprint)
            scope.formUnion(DownloadRemoval.receiptIDs(keys: keys, receipts: receipts))
        }
        var plan = try inspection(scope: scope).0
        plan.scope = scope
        return plan
    }

    func removeReviewed(_ plan: DownloadRemoval.Plan) async throws {
        guard !exporting else { throw MediaOperationError(message: "请等相册导出完成后重试。") }
        exporting = true
        defer { exporting = false }
        let (fresh, targets) = try inspection(scope: plan.scope)
        guard fresh.photos == plan.photos, fresh.videos == plan.videos else {
            throw MediaOperationError(message: "相册内容已变化，未执行删除，请重新核对。")
        }
        guard !targets.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(targets as NSArray)
        }
        let defaults = UserDefaults.standard
        let removed = plan.ids
        let grouped = Set(defaults.stringArray(forKey: "groupedAssets.v1") ?? [])
        defaults.set(Array(grouped.subtracting(removed)), forKey: "groupedAssets.v1")
        defaults.set(Array(createdIDs.subtracting(removed)), forKey: createdKey)
        let receipts = defaults.dictionary(forKey: receiptsKey) as? [String:String] ?? [:]
        defaults.set(receipts.filter { !removed.contains($0.value) }, forKey: receiptsKey)
    }

    private var exporting = false

    // Each transaction either commits all its resources or leaves no receipt.
    private func commit(_ resources: [(String, RecentMediaCache.AlbumItem)]) throws -> [String:String] {
        try Task.checkCancellation()
        var created = [String:String]()
        try PHPhotoLibrary.shared().performChangesAndWait {
            for (key, item) in resources {
                let asset = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = item.primary.lastPathComponent
                asset.addResource(with: item.video ? .video : .photo, fileURL: item.primary, options: options)
                if let motion = item.motion {
                    asset.addResource(with: .pairedVideo, fileURL: motion, options: nil)
                }
                created[key] = asset.placeholderForCreatedAsset?.localIdentifier
            }
        }
        return created
    }

    func save(_ entries: [RecentSaves.Entry], fullAccess: Bool, addOnly: Bool = false) async throws -> AlbumExport.Plan {
        guard !exporting else { throw MediaOperationError(message: "上一次相册导出仍在进行。") }
        exporting = true
        defer { exporting = false }
        defer { organizeOwned() }
        let folder = ShareStorage.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try RecentMediaCache.local.albumItems(entries, in: folder)
        let keys = try files.map(AlbumExport.fingerprint)
        var receipts = UserDefaults.standard.dictionary(forKey: receiptsKey) as? [String:String] ?? [:]
        var present = Set<String>()
        let known = keys.flatMap { [$0, $0 + ":clip"] }.compactMap { receipts[$0] }
        if addOnly && !fullAccess {
            // Without full access a missing asset may simply be hidden. Keep its receipt.
            present.formUnion(known)
        } else if !known.isEmpty {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: known, options: nil)
            for i in 0..<assets.count { present.insert(assets.object(at: i).localIdentifier) }
        }
        // Build 43 exported the UUID cache filename. Recover its identifier without
        // downloading any Photos resources or reading image pixels from the library.
        var names = [String:String]()
        for (i,item) in files.enumerated() where receipts[keys[i]] == nil {
            names[item.primary.lastPathComponent.lowercased()] = keys[i]
        }
        if !addOnly, !names.isEmpty, let earliest = entries.compactMap({ $0.cache?.saved }).min() {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "modificationDate >= %@ OR creationDate >= %@", earliest as NSDate, earliest as NSDate)
            let assets = PHAsset.fetchAssets(with: options)
            for i in 0..<assets.count {
                try Task.checkCancellation()
                if names.isEmpty { break }
                let asset = assets.object(at: i)
                autoreleasepool {
                    for resource in PHAssetResource.assetResources(for: asset) where resource.type == .photo || resource.type == .video {
                        if let key = names.removeValue(forKey: resource.originalFilename.lowercased()) {
                            // A filename match can prevent re-export, but cannot authorize deletion.
                            var inferred = Set(UserDefaults.standard.stringArray(forKey: inferredKey) ?? [])
                            inferred.insert(asset.localIdentifier)
                            UserDefaults.standard.set(Array(inferred), forKey: inferredKey)
                            receipts[key] = asset.localIdentifier
                            present.insert(asset.localIdentifier)
                        }
                    }
                }
            }
        }
        var plan = AlbumExport.plan(keys: keys, receipts: receipts, present: present, fullAccess: fullAccess)
        if plan.unverified > 0 {
            throw MediaOperationError(message: "有 \(plan.unverified) 项曾保存过，但当前权限无法确认是否已删除。请在设置中允许访问这些照片，再试一次。")
        }
        try Task.checkCancellation()
        func checkpoint(_ created: [String:String]) {
            if !created.isEmpty {
                UserDefaults.standard.set(Array(createdIDs.union(created.values)), forKey: createdKey)
            }
            receipts.merge(created) { _, latest in latest }
            UserDefaults.standard.set(receipts, forKey: receiptsKey)
        }
        checkpoint([:])
        // Keep ordinary media in one batch. Isolate Live Photos so one rejected
        // pair cannot roll back other assets or cause duplicates on retry.
        let ordinary = plan.missing.filter { files[$0].motion == nil }
        if !ordinary.isEmpty {
            checkpoint(try commit(ordinary.map { (keys[$0], files[$0]) }))
        }
        var visited = Set<String>()
        for i in files.indices {
            guard visited.insert(keys[i]).inserted else { continue }
            let item = files[i], key = keys[i], clipKey = key + ":clip"
            guard let motion = item.motion else { continue }
            let needPhoto = plan.missing.contains(i)
            let separate = receipts[clipKey] != nil
            if separate, let previousClip = receipts[clipKey] {
                let needClip = !present.contains(previousClip)
                if needClip && !fullAccess { throw MediaOperationError(message: "无法确认动态视频是否已保存，请检查相册权限。") }
                var missing = [(String, RecentMediaCache.AlbumItem)]()
                if needPhoto { missing.append((key, .init(primary: item.primary, video: false, motion: nil))) }
                if needClip { missing.append((clipKey, .init(primary: motion, video: true, motion: nil))) }
                if !missing.isEmpty { checkpoint(try commit(missing)); plan.separated += 1 }
                continue
            }
            var saved = !needPhoto
            for attempt in 1...3 where needPhoto {
                try Task.checkCancellation()
                var repaired: LivePhotoResources?
                defer {
                    if let repaired {
                        TransferFiles.remove(repaired.photoURL)
                        TransferFiles.remove(repaired.videoURL)
                    }
                }
                do {
                    if attempt > 1 {
                        repaired = try await LivePhotoBuilder.prepare(photoURL: item.primary, videoURL: motion, attempt: attempt)
                    }
                    let pair = repaired.map { RecentMediaCache.AlbumItem(primary: $0.photoURL, video: false, motion: $0.videoURL) } ?? item
                    checkpoint(try commit([(key, pair)]))
                    if attempt == 3 { plan.silent += 1 }
                    saved = true
                    break
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    guard access == .authorized || access == .limited else { throw error }
                }
            }
            if !saved {
                checkpoint(try commit([(key, .init(primary: item.primary, video: false, motion: nil)),
                                       (clipKey, .init(primary: motion, video: true, motion: nil))]))
                plan.separated += 1
                continue
            }
            // An add-only export may create a Live Photo but cannot inspect it.
            if addOnly && !fullAccess { plan.unchecked += 1; continue }
            // Never retry a committed write. Photos can take time to index it.
            var recognized: Bool?
            for check in 0..<3 {
                if check > 0 { try await Task.sleep(nanoseconds: 400_000_000) }
                guard let id = receipts[key],
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { continue }
                recognized = asset.mediaSubtypes.contains(.photoLive) &&
                    PHAssetResource.assetResources(for: asset).contains { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }
                if recognized == true { break }
            }
            if recognized == nil { plan.unchecked += 1 }
            else if recognized == false {
                plan.unrecognized += 1
                checkpoint(try commit([(clipKey, .init(primary: motion, video: true, motion: nil))]))
            }
        }
        return plan
    }
}

struct RecentSharing: View {
    let store: VideoStore
    @State private var entries: [RecentSaves.Entry]
    @StateObject private var swipe = ShareSwipe()
    @Environment(\.colorScheme) private var shareScheme
    @State private var refreshPending = false
    @AppStorage("palette") private var palette = Palette.defaultTheme
    @Environment(\.dismiss) private var dismiss
    @State private var videoPreview: RecentSaves.Entry?
    @State private var selected: [String]
    @State private var selecting: Bool
    @State private var batch: OriginalBatch?
    @State private var chooseFileMode = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var continuation: ShareContinuation?
    @State private var promptNext: Int?
    @State private var fileIndex: Int?
    @State private var showShareOptions = false
    @State private var notice: String?
    @State private var activeFolder: URL?
    @State private var progress: String?
    @State private var failure: String?
    @State private var removal: DownloadRemoval.Plan?
    @State private var confirmRemoval = false
    @State private var deleting = false
    @State private var albumResult: AlbumExport.Plan?
    @State private var task: Task<Void, Never>?

    private let focusIndex: Int?

    init(session: RecentSaves.SharingSession, store: VideoStore) {
        self.store = store
        _entries = State(initialValue: session.entries)
        focusIndex = session.focusIndex
        _selected = State(initialValue: session.selection)
        _selecting = State(initialValue: session.selecting)
    }

    private var usingSelection: Bool {
        task != nil || activeFolder != nil || fileIndex != nil || videoPreview != nil || showShareOptions || chooseFileMode
    }

    private func refresh(_ recent: RecentSaves) {
        guard !usingSelection else { refreshPending = true; return }
        refreshPending = false
        swipe.stop()
        entries = recent.entries
        swipe.entries = entries
        let retained = recent.retainedSelection(selected)
        if selected != retained { selected = retained }
    }

    private var pickerGrid: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if entries.contains(where: { !$0.hasOriginalID }) {
                        Text("已过期的作品需重新下载。旧版相册记录可以分享，重新下载后可导出。")
                            .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
                    }
                    ForEach(Array(stride(from: 0, to: entries.count, by: 3)), id: \.self) { offset in
                        RecentRow(entries: Array(entries.dropFirst(offset).prefix(3)), selected: selecting ? selected : nil, swipe: swipe) { item in
                            if selecting { ShareSelection.toggle(item, in: &selected) }
                            else { videoPreview = item }
                        }.id(offset)
                    }
                }.padding(.horizontal, 5).padding(.vertical, 6)
            }.disabled(task != nil)
            .onDisappear { swipe.stop() }
            .onAppear {
                swipe.entries = entries
                swipe.selection = selecting ? $selected : nil
                if let focusIndex, focusIndex >= 3 {
                    reader.scrollTo(focusIndex - focusIndex % 3, anchor: .top)
                }
            }
        }
        .navigationTitle(!selecting ? "最近保存" : selected.isEmpty ? "分享" : "已选 \(selected.count) 项")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    swipe.stop()
                    dismiss()
                } label: {
                    GalleryBackArrow()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出")
                .disabled(task != nil || activeFolder != nil || deleting)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(selecting ? "取消" : "选择") {
                    swipe.stop()
                    endSequence()
                    selected.removeAll()
                    selecting.toggle()
                    swipe.selection = selecting ? $selected : nil
                }.disabled(task != nil || activeFolder != nil || deleting)
            }
        }
    }

    private var pickerFooter: some View {
        VStack(spacing: 10) {
            if let progress {
                HStack { ProgressView(); Text(progress); Spacer(); if !deleting { Button("停止") { task?.cancel() } } }
            } else if let index = fileIndex, selected.indices.contains(index) {
                Text(notice ?? "原文件逐个分享 · 第 \(index + 1) / \(selected.count) 项")
                    .font(.footnote).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    sequenceActions(index, vertical: false)
                    sequenceActions(index, vertical: true)
                }
            } else {
                if continuation?.offerWeChatFallback == true {
                    Text(notice ?? "微信没弹出联系人？可在聊天中点「＋」→「相册」选择原件。")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("打开微信，从相册选取", action: openWeChat)
                } else if let message = notice ?? (!selected.isEmpty && !canSaveToAlbum ? "已选旧版相册记录，重新下载后可导出" : nil) {
                    Text(message)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 8)
                }
                HStack(spacing: 10) {
                    iconButton("保存到本地", "square.and.arrow.down", .primary, action: saveToAlbum)
                        .disabled(!canSaveToAlbum)
                    iconButton("删除", "trash", shareScheme == .dark
                               ? Color(red: 1, green: 0.7, blue: 0.72) : Color(red: 0.52, green: 0.14, blue: 0.18),
                               action: reviewSelected)
                        .disabled(selected.isEmpty)
                    iconButton("分享", "square.and.arrow.up", .primary) { showShareOptions = true }
                        .disabled(selected.isEmpty)
                }
                .confirmationDialog("", isPresented: $showShareOptions, titleVisibility: .hidden) {
                    Button("分享原文件") {
                        if selected.count > 1 { chooseFileMode = true }
                        else { prepare(.files) }
                    }
                    Button("分享到微信") { prepare(.media) }
                    if continuation?.offerWeChatFallback == true,
                       entries.contains(where: { $0.isVideo && selected.contains($0.id) }) {
                        Button("改用兼容 MP4 分享") { prepare(.compatible) }
                    }
                    Button("取消", role: .cancel) {}
                }
                .alert("分享原文件", isPresented: $chooseFileMode) {
                    Button("逐个分享（微信兼容）") { prepare(.singleFile) }
                    Button("一次分享全部") { prepare(.files) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("部分应用一次只接收一个文件。逐个分享可按顺序确认每一项。")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 560)
        .background {
            if progress != nil || fileIndex != nil || notice != nil ||
                continuation?.offerWeChatFallback == true || (!selected.isEmpty && !canSaveToAlbum) {
                RoundedRectangle(cornerRadius: 24).fill(.thinMaterial)
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 4)
    }

    private var pickerContent: some View {
        pickerGrid
        .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { pickerFooter } }
        .interactiveDismissDisabled(deleting)
        .alert("删除选中的内容？", isPresented: $confirmRemoval, presenting: removal) { plan in
            Button("取消", role: .cancel) { removal = nil }
            Button("确认删除", role: .destructive) { deleteSelected(plan) }
        } message: { Text($0.message) }
        .alert(albumResult?.missing.isEmpty == true ? "保存失败" : "已补存到相册",
               isPresented: Binding(get: { albumResult != nil }, set: { if !$0 { albumResult = nil } }),
               presenting: albumResult) { _ in
            Button("好", role: .cancel) {}
        } message: { plan in
            Text(plan.missing.isEmpty ? "系统相册里已有全部所选内容，无需重复保存。" :
                    "系统相册里已有 \(plan.existing) 项，已补存缺少的 \(plan.missing.count) 项。")
        }
        .alert("操作未完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
            Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
        } message: { Text(failure ?? "") }
        .alert("继续分享下一项？", isPresented: Binding(
            get: { promptNext != nil }, set: { if !$0 { promptNext = nil } }
        ), presenting: promptNext) { next in
            Button("分享下一项") { prepare(.singleFile, index: next) }
            Button("稍后", role: .cancel) {}
        } message: { next in
            Text("下一项是第 \(next + 1) 项，共 \(selected.count) 项。还剩 \(selected.count - next) 项。")
        }
    }

    var body: some View {
        NavigationStack {
            pickerContent
            .onChange(of: selected) { _ in endSequence() }
            .onReceive(store.$recent) { refresh($0) }
            .onChange(of: usingSelection) { inUse in
                if !inUse && refreshPending { refresh(store.recent) }
            }
            .onChange(of: scenePhase) { _ in offerNext() }
            .fullScreenCover(item: $videoPreview) { RecentVideoPreview(entry: $0, entries: entries, journal: store.journal) }
            .sheet(item: $batch, onDismiss: {
                if let activeFolder { ShareStorage.retire(activeFolder) }
                activeFolder = nil
                continuation?.sheetClosed()
                offerNext()
            }) { files in
                OriginalActivity(batch: files) { completed, error in
                    guard continuation?.id == files.id else { return }
                    continuation?.finish(completed: completed, failed: error != nil, index: fileIndex, count: selected.count)
                    if let error {
                        if let items = ShareSelection.ordered(selected, in: entries) {
                            store.journal.recordFailure(.share, items: items, error: error)
                        }
                        notice = "分享未完成：" + error.localizedDescription
                    }
                    batch = nil
                    offerNext()
                }
            }
        }.onDisappear { task?.cancel() }
    }

    private func sequenceActions(_ index: Int, vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button("结束") { endSequence() }
            if !vertical { Spacer(minLength: 0) }
            Button("重试本项") { prepare(.singleFile, index: index) }
            if index + 1 < selected.count {
                Button("分享下一项") { prepare(.singleFile, index: index + 1) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .tint(palette.accent(.light))
            }
        }
        .frame(maxWidth: .infinity)
    }

    // Only an explicit tap launches WeChat. Opening the app doesn't send an attachment.
    private func openWeChat() {
        guard let url = URL(string: "weixin://"), let id = continuation?.id else { return }
        Task { @MainActor in
            let opened = await UIApplication.shared.open(url)
            if !opened, continuation?.id == id {
                notice = "无法打开微信，请确认已安装，或手动打开微信从相册选取。"
            }
        }
    }

    private func offerNext() {
        if let next = continuation?.takeNext(active: scenePhase == .active) {
            promptNext = next
        }
    }

    private func endSequence() {
        continuation = nil
        promptNext = nil
        fileIndex = nil
        notice = nil
    }

    private var canSaveToAlbum: Bool {
        guard let items = ShareSelection.ordered(selected, in: entries) else { return false }
        return items.allSatisfy { $0.cache != nil }
    }

    private func iconButton(_ title: String, _ symbol: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
        .buttonStyle(GlassActionStyle(tint: tint))
        .accessibilityLabel(Text(title))
    }

    private func reviewSelected() {
        guard task == nil, !selected.isEmpty else { return }
        let ids = selected
        progress = "正在核对所选内容…"
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            do {
                let plan = try await store.reviewDownloads(selection: ids)
                guard !Task.isCancelled else { return }
                removal = plan
                confirmRemoval = true
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func deleteSelected(_ plan: DownloadRemoval.Plan) {
        guard task == nil, plan.selection == selected else { return }
        deleting = true
        progress = "正在删除所选内容…"
        task = Task { @MainActor in
            notice = await store.removeDownloads(plan)
            deleting = false
            progress = nil
            removal = nil
            task = nil
            refresh(store.recent)
        }
    }

    private func saveToAlbum() {
        guard task == nil, let items = ShareSelection.ordered(selected, in: entries) else { return }
        progress = "正在检查系统相册…"
        notice = nil
        continuation = nil
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard !Task.isCancelled else { return }
            guard access == .authorized || access == .limited else {
                store.journal.recordFailure(.album, items: items, permission: true)
                failure = "请在设置中允许 DouCun 读取和添加照片，以便确认相册中是否已有所选内容，避免重复保存。"
                return
            }
            do {
                let result = try await AlbumWriter.shared.save(items, fullAccess: access == .authorized)
                if !result.missing.isEmpty { notice = "已保存到本地相册 \(result.missing.count) 项" }
                var warnings = [String]()
                if result.silent > 0 { warnings.append("\(result.silent) 项使用无声兼容模式") }
                if result.separated > 0 {
                    store.journal.recordFailure(.album, items: items.filter(\.live), motion: .separated)
                    warnings.append("\(result.separated) 项实况已分开保存图片和视频")
                }
                if result.unrecognized > 0 {
                    store.journal.recordFailure(.album, items: items.filter(\.live), motion: .recognition)
                    warnings.append("\(result.unrecognized) 项未识别为实况，已补存视频")
                }
                if result.unchecked > 0 {
                    store.journal.recordFailure(.album, items: items.filter(\.live), motion: .unchecked)
                    warnings.append("\(result.unchecked) 项已写入，暂时无法确认实况状态")
                }
                if !warnings.isEmpty { notice = warnings.joined(separator: "；") }
                else if result.existing > 0 { albumResult = result }
            } catch {
                if !Task.isCancelled {
                    store.journal.recordFailure(.album, items: items, motion: items.allSatisfy(\.live) ? .write : nil, error: error)
                    failure = "保存失败。\n" + error.localizedDescription
                }
            }
        }
    }

    private func prepare(_ route: ShareSelection.Route, index: Int = 0) {
        guard task == nil, !selected.isEmpty else { return }
        guard let ids = ShareSelection.ordered(selected, in: entries) else {
            failure = "部分项目已变化或缺少原件，请重新选择。"; return
        }
        guard ids.indices.contains(index) else { return }
        let items = route == .singleFile ? [ids[index]] : ids
        continuation = nil
        progress = route.isWeChat ? "正在准备微信分享…" : "准备原件…"
        notice = nil
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            do {
                let files = try await OriginalBatch.export(items, route: route, offset: index) {
                    progress = $0 == 0 ? "正在转换微信视频…" : "正在读取 \($0 + index) / \(ids.count)"
                }
                if route == .singleFile && ids.count > 1 { fileIndex = index }
                continuation = ShareContinuation(id: files.id, weChat: route.isWeChat)
                activeFolder = files.id
                batch = files
            } catch {
                if !Task.isCancelled {
                    store.journal.recordFailure(.share, items: items, error: error)
                    failure = error.localizedDescription
                }
            }
        }
    }
}

enum ShareStorage {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("DouCunShareOriginals", isDirectory: true) }
    // The receiving extension can still be reading after the share sheet closes.
    static func retire(_ folder: URL) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 600) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func cleanAfterRelaunch() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            if let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -600 { try? manager.removeItem(at: folder) }
            else { retire(folder) }
        }
    }
}

// Keep the non-Sendable AVFoundation session on one actor, including cancellation.
@MainActor
private final class CompatibleMovieJob {
    private let session: AVAssetExportSession
    init(_ session: AVAssetExportSession) { self.session = session }
    func run() async {
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
    }
    func cancel() { session.cancelExport() }
}

private struct OriginalBatch: Identifiable {
    let id: URL
    let items: ShareSelection.ActivityItems

    @MainActor private static func makeCompatibleMovie(from source: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: source)
        do {
            try await exportMovie(asset, to: output, preset: AVAssetExportPreset1280x720)
        } catch {
            try Task.checkCancellation()
            // If the encoder is unavailable, rewrap only tracks that are already compatible.
            guard (try? await canRemux(asset)) == true else { throw error }
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: output.path) {
                try FileManager.default.removeItem(at: output)
            }
            try await exportMovie(asset, to: output, preset: AVAssetExportPresetPassthrough)
        }
    }

    @MainActor private static func canRemux(_ asset: AVAsset) async throws -> Bool {
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard videos.count == 1, audio.count <= 1 else { return false }
        for track in videos + audio {
            let formats = try await track.load(.formatDescriptions)
            let codec = track.mediaType == .video ? kCMVideoCodecType_H264 : kAudioFormatMPEG4AAC
            guard !formats.isEmpty, formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == codec }) else {
                return false
            }
        }
        return true
    }

    @MainActor private static func exportMovie(_ asset: AVAsset, to output: URL, preset: String) async throws {
        try Task.checkCancellation()
        guard let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(.mp4) else {
            throw MediaOperationError(message: "此视频无法生成兼容 MP4，请尝试分享原文件。")
        }
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        try Task.checkCancellation()
        let job = CompatibleMovieJob(session)
        await withTaskCancellationHandler(operation: {
            await job.run()
        }, onCancel: {
            Task { @MainActor in job.cancel() }
        })
        try Task.checkCancellation()
        guard session.status == .completed,
              (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw MediaOperationError(message: "兼容视频生成失败，原视频已保留。" + (session.error?.localizedDescription ?? ""))
        }
        let movie = AVURLAsset(url: output)
        let playable = try await movie.load(.isPlayable)
        let tracks = try await movie.loadTracks(withMediaType: .video)
        guard playable, !tracks.isEmpty else {
            throw MediaOperationError(message: "转换后的视频无法播放，原视频已保留。")
        }
    }

    @MainActor private static func source(_ entry: RecentSaves.Entry, base: URL, number: Int, motion: Bool = false) async throws -> (URL,String) {
        if let copy = entry.cache, let file = motion ? copy.motion : copy.primary {
            let url = base.appendingPathExtension(file.ext)
            do {
                try await Task.detached(priority: .userInitiated) { try RecentMediaCache.local.stage(copy, motion: motion, to: url) }.value
            } catch {
                throw MediaOperationError(message: "第 \(number) 项缓存不可用，请重新下载或取消选择此项。")
            }
            let type = UTType(filenameExtension: file.ext) ?? (motion || entry.isVideo ? .movie : .image)
            return (url, type.identifier)
        }
        // Older releases retained only the Photos identifier.
        guard let id = entry.assetID else { throw MediaOperationError(message: "第 \(number) 项已过期，请重新下载。") }
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        try Task.checkCancellation()
        guard access == .authorized || access == .limited,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              let resource = PHAssetResource.assetResources(for: asset).first(where: {
                  motion ? ($0.type == .pairedVideo || $0.type == .fullSizePairedVideo)
                         : $0.type == (asset.mediaType == .video ? .video : .photo)
              })
        else { throw MediaOperationError(message: "第 \(number) 项为旧版记录，请允许读取相册原件或重新下载。") }
        let suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? (resource.originalFilename as NSString).pathExtension
        let url = base.appendingPathExtension(suffix)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return (url, resource.uniformTypeIdentifier)
    }

    @MainActor static func export(_ ordered: [RecentSaves.Entry], route: ShareSelection.Route, offset: Int, preview: Bool = false, progress: (Int) -> Void) async throws -> OriginalBatch {
        let root = ShareStorage.root
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [ShareSelection.ExportedFile] = []
        do {
            for (index, entry) in ordered.enumerated() {
                try Task.checkCancellation()
                progress(index + 1)
                let base = folder.appendingPathComponent(String(format: "DouCun-%03d", offset + index + 1))
                let (url, type) = try await source(entry, base: base, number: offset + index + 1)
                try Task.checkCancellation()
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw MediaOperationError(message: "原件读取失败，请重新选择。") }
                let representation = route.representation(video: entry.isVideo)
                if representation == .compatibleMovie {
                    progress(0)
                    let copy = folder.appendingPathComponent(String(format: "DouCun-video-%03d.mp4", offset + index + 1))
                    try await makeCompatibleMovie(from: url, to: copy)
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: url)
                    files.append(.init(url: copy, type: UTType.mpeg4Movie.identifier, representation: representation))
                } else {
                    files.append(.init(url: url, type: type, representation: representation))
                    if preview && route.includesPreviewMotion(entry) {
                        let (clip, clipType) = try await source(entry, base: base, number: offset + index + 1, motion: true)
                        try Task.checkCancellation()
                        guard (try clip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
                            throw MediaOperationError(message: "实况动态片段读取失败，请重新下载。")
                        }
                        files.append(.init(url: clip, type: clipType, representation: .original))
                    }
                }
            }
            return OriginalBatch(id: folder, items: ShareSelection.activityItems(for: files))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

private struct OriginalActivity: UIViewControllerRepresentable {
    let batch: OriginalBatch

    let finished: (Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller: UIActivityViewController
        switch batch.items {
        case .fileURLs(let urls):
            controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        case .providers(let providers):
            let config = UIActivityItemsConfiguration(itemProviders: providers)
            controller = UIActivityViewController(activityItemsConfiguration: config)
        }
        controller.completionWithItemsHandler = { _, completed, _, error in
            DispatchQueue.main.async { finished(completed, error) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct GIFInput: Identifiable {
    let id = UUID()
    let asset: AVAsset?
    let gif: URL?
    let position: Double?
}

private struct GIFOptions: Equatable {
    var start = 0.0
    var end = 0.0
    var rate = 1.0
    var aspect = 0.0
    var fps = 0
    var limit = 1
}

private struct GIFResult {
    let url: URL
    let frames: PreviewFrames
    let poster: UIImage
    let summary: String
}

private enum GIFIssue: Error {
    case frame(Error), size, encoding
}

private actor GIFRenderer {
    private var generator: AVAssetImageGenerator?
    private var source: CGImageSource?
    private var ends = [Double]()
    private let failure = MediaOperationError(message: "无法生成动图，请缩短片段或调整体积上限。")

    func prepare(_ input: GIFInput) async throws -> Double {
        if let asset = input.asset {
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds >= 0.1 else { throw failure }
            let reader = AVAssetImageGenerator(asset: asset)
            reader.appliesPreferredTrackTransform = true
            reader.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
            reader.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
            generator = reader
            return seconds
        }
        guard let url = input.gif, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              (2...3000).contains(CGImageSourceGetCount(src)) else { throw failure }
        source = src
        ends = []
        for i in 0..<CGImageSourceGetCount(src) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let meta = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (meta?[kCGImagePropertyGIFUnclampedDelayTime] ?? meta?[kCGImagePropertyGIFDelayTime]) as? Double
            ends.append((ends.last ?? 0) + max(0.02, delay ?? 0.1))
        }
        guard let last = ends.last, last.isFinite, last >= 0.1 else { throw failure }
        return last
    }

    func thumbnail(at time: Double) -> CGImage? {
        guard let source, let index = ends.firstIndex(where: { $0 > time }) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary)
    }

    private func sample(_ generator: AVAssetImageGenerator, at time: Double, options: GIFOptions) throws -> CGImage {
        var last: Error = failure
        for offset in [0.0, -0.04, 0.04, -0.1, 0.1] {
            try Task.checkCancellation()
            let position = min(options.end - 0.002, max(options.start, time + offset))
            let tolerance = offset == 0 ? 0.035 : 0.12
            generator.requestedTimeToleranceBefore = CMTime(seconds: min(tolerance,position-options.start), preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: min(tolerance,options.end-position), preferredTimescale: 600)
            do { return try generator.copyCGImage(at: CMTime(seconds: position, preferredTimescale: 600), actualTime: nil) }
            catch { last = error }
        }
        throw GIFIssue.frame(last)
    }

    func render(_ options: GIFOptions, folder: URL,
                progress: @Sendable (Int, Int) -> Void = { _,_ in }) throws -> GIFResult {
        let cap = options.limit * 1_000_000
        var edge = options.limit == 1 ? 480 : 960
        var hz = options.fps == 0 ? (options.limit == 1 ? 15 : 24) : options.fps
        let duration = options.end - options.start
        guard duration > 0, duration <= 15.001 else { throw failure }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for pass in 0..<10 {
            try Task.checkCancellation()
            let count = min(300, max(2, Int((duration * Double(hz) / options.rate).rounded())))
            let delay = max(0.02, (duration * 100 / Double(count) / options.rate).rounded() / 100)
            // ImageIO can leave a sidecar when a partial destination is cancelled.
            let scratch = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let url = scratch.appendingPathComponent("clip.gif")
            guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw failure }
            CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            generator?.maximumSize = CGSize(width: edge, height: edge)
            var poster: CGImage?
            for i in 0..<count {
                try Task.checkCancellation()
                try autoreleasepool {
                    let t = options.start + duration * Double(i) / Double(count)
                    var frame: CGImage
                    if let generator {
                        frame = try sample(generator, at: t, options: options)
                    } else if let source, let index = ends.firstIndex(where: { $0 > t }),
                              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: edge] as CFDictionary) {
                        frame = image
                    } else { throw failure }
                    if options.aspect > 0 {
                        let w = Double(frame.width), h = Double(frame.height)
                        let cw = min(w,h * options.aspect), ch = min(h,w / options.aspect)
                        guard let crop = frame.cropping(to: CGRect(x: (w-cw)/2, y: (h-ch)/2, width: cw, height: ch)) else { throw failure }
                        frame = crop
                    }
                    if i == 0 { poster = frame }
                    CGImageDestinationAddImage(writer, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
                }
                progress(pass + 1, min(99, (i+1)*100/count))
            }
            try Task.checkCancellation()
            guard CGImageDestinationFinalize(writer), let poster,
                  let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw failure }
            try Task.checkCancellation()
            if bytes <= cap {
                let finalURL = folder.appendingPathComponent(UUID().uuidString + ".gif")
                try FileManager.default.moveItem(at: url, to: finalURL)
                guard let frames = PreviewFrames(finalURL) else {
                    try? FileManager.default.removeItem(at: finalURL)
                    throw GIFIssue.encoding
                }
                let label = String(format: "%d × %d · %.1f fps · %d KB", poster.width, poster.height, 1/delay, (bytes+999)/1000)
                return GIFResult(url: finalURL, frames: frames, poster: UIImage(cgImage: poster), summary: label)
            }
            let factor = min(0.88, max(0.35, sqrt(Double(cap) / Double(max(1,bytes))) * 0.94))
            edge = max(48, Int(Double(edge) * factor))
            if pass % 2 == 1 { hz = max(6,hz*3/4) }
        }
        throw GIFIssue.size
    }
}

private struct GIFShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct GIFSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PreviewSurface.Surface {
        let view = PreviewSurface.Surface()
        let layer = view.layer as? AVPlayerLayer
        layer?.videoGravity = .resizeAspectFill
        layer?.player = player
        view.clipsToBounds = true
        return view
    }
    func updateUIView(_ view: PreviewSurface.Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}

private struct GIFEditor: View {
    let input: GIFInput
    let journal: FailureJournal
    @Environment(\.dismiss) private var dismiss
    @State private var renderer = GIFRenderer()
    @State private var clip: AVPlayer?
    @State private var originalAspect = 1.0
    @State private var gifFrame: UIImage?
    @State private var dragging = 0
    @State private var job: Task<Void, Never>?
    @State private var ticket = UUID()
    @State private var pass = 1
    @State private var percent = 0
    @Environment(\.scenePhase) private var phase
    @State private var options = GIFOptions()
    @State private var length = 0.0
    @State private var result: GIFResult?
    @State private var notice = ""
    @State private var sharing = false
    @State private var saving = false
    private var folder: URL { ShareStorage.root.appendingPathComponent(input.id.uuidString) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let result {
                        AnimatedPreview(frames: result.frames, poster: result.poster, active: !sharing)
                            .frame(height: 218).id(result.url)
                        Text(result.summary).font(.footnote.monospacedDigit())
                    } else {
                        preview.frame(height: 218).background(Color.black)
                        if job != nil {
                            ProgressView("第 \(pass) 轮编码 · \(percent)%", value: Double(percent), total: 100)
                            Button("取消生成", role: .cancel) { cancel() }
                        } else if length > 0 {
                            Text("原片预览 · 生成后可查看实际画质").font(.footnote)
                            Button("生成 GIF") { generate() }.disabled(dragging != 0)
                        }
                    }
                    if !notice.isEmpty { Text(notice).font(.callout) }
                }
                if length >= 0.1 {
                    controls.disabled(job != nil)
                    Section {
                        Button("保存到相册") { if let result { save(result.url) } }
                        Button("分享到微信") { sharing = true }
                    }.disabled(result == nil)
                }
            }
            .disabled(saving)
            .navigationTitle(input.gif == nil ? "制作 GIF 动图" : "压缩 GIF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() }.disabled(saving) }
            .sheet(isPresented: $sharing) { if let result { GIFShare(url: result.url) } }
            .task {
                do {
                    let duration = try await renderer.prepare(input)
                    if let asset = input.asset {
                        if let track = try await asset.loadTracks(withMediaType: .video).first {
                            let size = try await track.load(.naturalSize)
                            let transform = try await track.load(.preferredTransform)
                            let display = size.applying(transform)
                            if abs(display.height) > 0 { originalAspect = abs(display.width/display.height) }
                        }
                        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                        player.isMuted = true
                        player.actionAtItemEnd = .pause
                        clip = player
                    } else if let image = await renderer.thumbnail(at: 0) {
                        originalAspect = Double(image.width) / Double(image.height)
                        gifFrame = UIImage(cgImage: image)
                    }
                    let span = input.position == nil ? 15.0 : 3.0
                    let position = input.position ?? 0
                    options.start = max(0, min(duration - span, position.isFinite ? position - span/2 : 0))
                    options.end = min(duration, options.start + span)
                    length = duration
                } catch {
                    if !Task.isCancelled { report("无法读取原片，请检查缓存或重新下载。", error) }
                }
            }
            .onChange(of: options) { _ in
                if let old = result { try? FileManager.default.removeItem(at: old.url) }
                result = nil
                notice = ""
            }
            .onDisappear { cancel(); clip?.pause(); ShareStorage.retire(folder) }
        }.interactiveDismissDisabled(saving)
    }

    private struct PreviewKey: Equatable {
        let options: GIFOptions
        let dragging: Int
        let active: Bool
    }

    private var preview: some View {
        let key = PreviewKey(options: options, dragging: dragging, active: phase == .active && job == nil)
        return ZStack {
            if let clip {
                GIFSurface(player: clip)
                    .aspectRatio(options.aspect > 0 ? options.aspect : originalAspect, contentMode: .fit)
            } else if let gifFrame {
                Color.clear.aspectRatio(options.aspect > 0 ? options.aspect : originalAspect, contentMode: .fit)
                    .overlay(Image(uiImage: gifFrame).resizable().scaledToFill()).clipped()
            } else if notice.isEmpty { ProgressView().tint(.white) }
        }
        .task(id: key) { await play(key) }
    }

    @MainActor private func play(_ key: PreviewKey) async {
        clip?.pause()
        let o = key.options
        guard key.active, o.end > o.start else { return }
        let cursor = key.dragging == 2 ? max(o.start,o.end-0.033) : o.start
        if let clip, let item = clip.currentItem {
            item.forwardPlaybackEndTime = CMTime(seconds: o.end, preferredTimescale: 600)
            let target = CMTime(seconds: cursor, preferredTimescale: 600)
            let tolerance = CMTime(value: 1, timescale: 30)
            while !Task.isCancelled {
                let ok = await clip.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
                guard ok, !Task.isCancelled, key.dragging == 0 else { return }
                clip.playImmediately(atRate: Float(o.rate))
                repeat {
                    do { try await Task.sleep(nanoseconds: 30_000_000) } catch { return }
                    if item.status == .failed {
                        report("原片预览失败，仍可尝试生成 GIF。",item.error ?? GIFIssue.encoding)
                        return
                    }
                } while clip.currentTime().seconds < o.end - 0.01 && clip.timeControlStatus != .paused
            }
        } else {
            let began = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let elapsed = (ProcessInfo.processInfo.systemUptime - began)*o.rate
                let t = key.dragging == 0 ? o.start + elapsed.truncatingRemainder(dividingBy: o.end-o.start) : cursor
                guard let image = await renderer.thumbnail(at: t), !Task.isCancelled else { return }
                gifFrame = UIImage(cgImage: image)
                if key.dragging != 0 { return }
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
        }
    }

    private func report(_ message: String, _ error: Error) {
        notice = message
        journal.gifFailure(message, error: error, video: input.asset != nil)
    }

    private func cancel() {
        guard let job else { return }
        ticket = UUID()
        job.cancel()
        self.job = nil
        notice = "已取消，参数已保留。"
    }

    @MainActor private func generate() {
        guard job == nil else { return }
        let id = UUID(), request = options
        ticket = id
        pass = 1
        percent = 0
        notice = ""
        clip?.pause()
        job = Task { @MainActor in
            defer { if ticket == id { job = nil } }
            do {
                let output = try await renderer.render(request, folder: folder) { round, value in
                    Task { @MainActor in
                        if ticket == id && job != nil { pass = round; percent = value }
                    }
                }
                guard !Task.isCancelled, id == ticket else {
                    try? FileManager.default.removeItem(at: output.url)
                    return
                }
                result = output
                notice = "生成完成 · 100%"
            } catch {
                guard !Task.isCancelled, id == ticket else { return }
                switch error {
                case GIFIssue.frame(let cause): report("无法读取所选画面，请移动起止点重试。",cause)
                case GIFIssue.size: report("动图仍超出上限，请缩短片段或提高体积上限。",error)
                case CocoaError.fileWriteOutOfSpace: report("存储空间不足，请清理后重试。",error)
                default: report("动图编码失败，请缩短片段后重试。",error)
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Section("片段 · 最长 15 秒") {
            Text(String(format: "起点 %.2f 秒　终点 %.2f 秒", options.start, options.end)).monospacedDigit()
            Slider(value: Binding(get: { options.start }, set: { t in
                options.start = t
                options.end = min(length, t+15, max(t+0.1,options.end))
            }), in: 0...max(0.001,length-0.1), onEditingChanged: { dragging = $0 ? 1 : 0 }).accessibilityLabel("起点")
            Slider(value: Binding(get: { options.end }, set: { t in
                options.end = min(length, options.start+15, max(options.start+0.1,t))
            }), in: 0...length, onEditingChanged: { dragging = $0 ? 2 : 0 }).accessibilityLabel("终点")
        }
        Section {
            Picker("输出用途", selection: $options.limit) {
                Text("微信表情 · 1 MB").tag(1)
                ForEach([5,10,20], id: \.self) { Text("高清 · \($0) MB").tag($0) }
            }
            Picker("播放速度", selection: $options.rate) {
                ForEach([0.5,1.0,1.5,2.0], id: \.self) { Text(String(format: "%.1f×",$0)).tag($0) }
            }
            Picker("画面比例", selection: $options.aspect) {
                Text("原比例").tag(0.0)
                Text("居中 1:1").tag(1.0)
                Text("居中 4:3").tag(4.0/3)
                Text("居中 16:9").tag(16.0/9)
            }
            Picker("目标帧率", selection: $options.fps) {
                Text("自动").tag(0)
                ForEach([10,15,20,30], id: \.self) { Text("\($0) fps").tag($0) }
            }
        } footer: { Text("按体积上限自动调整尺寸和帧率。微信能否收藏以实际接收为准。") }
    }

    private func save(_ url: URL) {
        saving = true
        Task {
            defer { saving = false }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else { report("请允许抖存添加照片。",CocoaError(.fileWriteNoPermission)); return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                }
                notice = "GIF 已保存到相册"
            } catch { report("GIF 写入相册失败，请检查权限和存储空间。",error) }
        }
    }
}
