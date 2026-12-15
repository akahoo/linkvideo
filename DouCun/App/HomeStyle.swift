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
