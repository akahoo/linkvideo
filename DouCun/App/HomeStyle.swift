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

            ViewThatFits(in: .horizontal) {
                HStack {
                    SettingLabel("主题色", "paintpalette.fill", .purple).fixedSize()
                    Spacer()
                    swatches
                }
                VStack(alignment: .leading) {
                    SettingLabel("主题色", "paintpalette.fill", .purple)
                    swatches
                }
            }
        }
        .tint(currentColor)
        .buttonStyle(.plain)
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(Palette.allCases, id: \.self) { color in
                Button { palette = color } label: {
                    Circle().fill(color.button)
                        .frame(width: 28, height: 28)
                        .overlay {
                            if palette == color {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            }
                        }
                        .overlay {
                            if palette == color {
                                Circle().stroke(color.accent(effectiveScheme), lineWidth: 2).padding(-4)
                            }
                        }
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.rawValue)
                .accessibilityAddTraits(color == palette ? .isSelected : [])
            }
        }
    }

    private func row(_ title: String, value: String) -> some View {
        HStack(spacing: 8) {
            SettingLabel(title, "circle.lefthalf.filled", .indigo)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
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
        HStack(spacing: 10) {
            if let value = downloader.progress {
                ZStack {
                    Circle().stroke(.white.opacity(0.3), lineWidth: 2.5)
                    Circle().trim(from: 0, to: min(1, max(0, value)))
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration: 0.18), value: value)
                }.frame(width: 19, height: 19).accessibilityHidden(true)
                Text("正在下载")
                Text(value.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            } else {
                ProgressView().tint(.white)
                Text("正在下载")
            }
        }
    }
}

struct SettingLabel: View {
    let title: String
    let symbol: String
    let color: Color

    init(_ title: String, _ symbol: String, _ color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white).frame(width: 29, height: 29)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(Color.primary)
        }
    }
}

struct FloatingSurface<S: Shape>: ViewModifier {
    var shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background {
            shape.fill(opaque ? AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)) : AnyShapeStyle(.regularMaterial))
                .overlay(shape.stroke(.white.opacity(scheme == .dark ? 0.15 : 0.7), lineWidth: 0.7))
                .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.09), radius: 9, y: 3)
        }
    }
}

struct PrimaryCapsule: ButtonStyle {
    let color: Color
    var working = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle((enabled || working) ? Color.white : Color.secondary)
            .background {
                Capsule().fill((enabled || working) ? color : Color(uiColor: .tertiarySystemFill))
                    .overlay(Capsule().fill(LinearGradient(colors: [.white.opacity(0.07), .clear, .black.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SaveConfirmation: View {
    let count: Int
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.5)
                .animation(.spring(response: 0.34, dampingFraction: 0.6), value: appeared)
                .accessibilityHidden(true)
            Text("已保存到相册 · \(count) 项").font(.subheadline.weight(.medium))
        }
        .onAppear { appeared = true }
    }
}
