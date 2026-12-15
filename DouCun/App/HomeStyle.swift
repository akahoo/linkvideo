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

// Draw the current values ourselves. A Form menu picker can retain the tint
// from the time its UIKit control was created, even after its text changes.
struct AppearanceMenus: View {
    @Binding var appearance: Int
    @Binding var palette: Palette
    @Environment(\.colorScheme) private var scheme

    private let modes = ["跟随系统", "浅色", "深色"]
    private var effectiveScheme: ColorScheme { appearance == 1 ? .light : appearance == 2 ? .dark : scheme }
    private var currentColor: Color { palette.accent(effectiveScheme) }

    var body: some View {
        Group {
            Menu {
                Picker("显示模式", selection: $appearance) {
                    ForEach(modes.indices, id: \.self) { index in
                        Text(modes[index]).tag(index)
                    }
                }.pickerStyle(.inline)
            } label: {
                row("显示模式", value: modes.indices.contains(appearance) ? modes[appearance] : modes[0])
            }
            .id("mode-\(palette.rawValue)-\(appearance)-\(effectiveScheme == .dark)")

            Menu {
                Picker("主题色", selection: $palette) {
                    ForEach(Palette.allCases, id: \.self) { color in
                        Label(color.rawValue, systemImage: "circle.fill")
                            .foregroundStyle(color.accent(effectiveScheme)).tag(color)
                    }
                }.pickerStyle(.inline)
            } label: {
                row("主题色", value: palette.rawValue, swatch: true)
            }
            .id("palette-\(palette.rawValue)-\(appearance)-\(effectiveScheme == .dark)")
        }
        .tint(currentColor)
        .buttonStyle(.plain)
    }

    private func row(_ title: String, value: String, swatch: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(Color.primary)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                if swatch { Circle().fill(currentColor).frame(width: 18, height: 18) }
                Text(value)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }.foregroundStyle(currentColor)
        }
        .frame(maxWidth: .infinity, minHeight: 32)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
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
