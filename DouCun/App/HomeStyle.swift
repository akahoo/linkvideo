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
