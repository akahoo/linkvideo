import SwiftUI

enum Palette: String, CaseIterable {
    case sea = "深海青", blue = "靛蓝", plum = "莓紫"
    var button: Color {
        switch self {
        case .sea: return Color(red: 0, green: 0.47, blue: 0.48)
        case .blue: return Color(red: 0.21, green: 0.32, blue: 0.75)
        case .plum: return Color(red: 0.51, green: 0.24, blue: 0.59)
        }
    }
    func accent(_ scheme: ColorScheme) -> Color {
        guard scheme == .dark else { return button }
        switch self {
        case .sea: return Color(red: 0.28, green: 0.84, blue: 0.8)
        case .blue: return Color(red: 0.64, green: 0.73, blue: 1)
        case .plum: return Color(red: 0.91, green: 0.68, blue: 1)
        }
    }
}

struct RecentGrid: View {
    let entries: [RecentSaves.Entry]
    var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : 3
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 14) {
            ForEach(entries.prefix(expanded ? 20 : columns)) { item in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 14).fill(.tint.opacity(0.1)).aspectRatio(0.84, contentMode: .fit)
                        .overlay {
                            if let data = item.cover, let photo = UIImage(data: data) {
                                Image(uiImage: photo).resizable().scaledToFill()
                            } else {
                                Image(systemName: item.video ? "film" : "photo").font(.title2).foregroundStyle(.tint)
                            }
                        }.clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(alignment: .bottomTrailing) {
                            HStack(spacing: 3) {
                                if item.live { Image(systemName: "livephoto").accessibilityLabel("实况") }
                                Text(badge(item)).monospacedDigit()
                            }.font(.caption2.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 4)
                                .background(.black.opacity(0.72), in: Capsule()).padding(6)
                        }
                    if expanded { Text(item.date, style: .date).font(.caption2).foregroundStyle(.secondary) }
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func badge(_ entry: RecentSaves.Entry) -> String {
        if entry.keys.count > 1 { return "\(entry.keys.count) 项" }
        if entry.live { return "LIVE" }
        if let duration = entry.duration { return String(format: "%d:%02d", duration / 60, duration % 60) }
        return entry.video ? "视频" : "图片"
    }
}

struct DownloadAction: View {
    @ObservedObject var downloader: DownloadManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("正在下载")
                Spacer()
                if let value = downloader.progress {
                    Text(value.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                } else { ProgressView().tint(.white) }
            }.font(.subheadline.bold())
            if let value = downloader.progress {
                ProgressView(value: value).tint(.white)
                    .animation(reduceMotion ? nil : .linear(duration: 0.18), value: value)
            }
        }
    }
}

import UniformTypeIdentifiers

struct AlbumChoiceView: View {
    @ObservedObject var store: VideoStore
    @State private var importing = false
    @State private var importFailed = false
    @AppStorage("palette") private var palette = Palette.sea

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "photo.stack").font(.largeTitle).foregroundStyle(.tint)
                    Text("已识别 \(store.imageCandidates.count) 张图片").font(.title2.bold())
                    Text(store.hasMusic ? "检测到作品配乐。图片会按原顺序等时播放，短音频会循环。" : "分享页未提供可用配乐。你可以从“文件”选择有权使用的音频。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { store.chooseImages() } label: {
                        Label("逐张保存图片", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.bordered)
                    Button {
                        if store.hasMusic { store.chooseMovie() } else { importing = true }
                    } label: {
                        Label(store.hasMusic ? "合成配乐视频" : "选择音频并合成视频", systemImage: "film")
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.borderedProminent).tint(palette.button)
                    if store.hasMusic { Button("改用本地音频") { importing = true } }
                    if store.previousMovie { Text("本作品已合成过，再次合成会另存一份。").font(.footnote) }
                    if importFailed { Text("无法打开音频，请重新选择。").font(.footnote) }
                    Text("合成时使用静态画面，只存一份视频。请保持 App 打开。").font(.caption).foregroundStyle(.secondary)
                }.padding(22)
            }
            .navigationTitle("选择保存方式").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { store.choosingAlbum = false } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
                switch result {
                case .success(let url): store.chooseMovie(local: url)
                case .failure: importFailed = true
                }
            }
        }.presentationDetents([.fraction(0.65), .large]).presentationDragIndicator(.visible)
    }
}
