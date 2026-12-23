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
                    SettingLabel("主题色", "paintpalette").fixedSize()
                    Spacer()
                    swatches
                }
                VStack(alignment: .leading) {
                    SettingLabel("主题色", "paintpalette")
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
            SettingLabel(title, "circle.lefthalf.filled")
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
            if !downloader.speed.isEmpty {
                Text(downloader.speed).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }
}

struct SettingLabel: View {
    let title: String
    let symbol: String
    init(_ title: String, _ symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color.primary.opacity(0.7)).frame(width: 26, height: 29)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background {
                Capsule().fill(enabled ? color : Color(uiColor: .tertiarySystemFill))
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
            Text("已存入 App · \(count) 项").font(.subheadline.weight(.medium))
        }
        .onAppear { appeared = true }
    }
}

struct ThemeWash: View {
    @AppStorage("palette") private var palette = Palette.sea
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let dark = scheme == .dark
        let ink = palette.button
        ZStack {
            if dark { Color.black } else { Color.white }
            LinearGradient(stops: [
                .init(color: ink.opacity(dark ? 0.18 : 0.105), location: 0),
                .init(color: ink.opacity(dark ? 0.12 : 0.085), location: 0.50),
                .init(color: ink.opacity(dark ? 0.04 : 0.052), location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: palette)
    }
}

struct DouCunMasthead<Accessory: View>: View {
    @ViewBuilder var accessory: () -> Accessory
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    if let mark = UIImage(named: "AppIcon60x60") {
                        Image(uiImage: mark).resizable().scaledToFit()
                    } else {
                        Color.black
                        Text("DC").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 28, height: 28).clipShape(Circle())
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .frame(width: 32, height: 32).accessibilityHidden(true)
                Text("DouCun").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory()
            }.padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 4)
            Divider().opacity(0.55)
        }
    }
}

struct HomeActionCard: View {
    let symbol: String
    let title: String
    let tint: Color
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 50

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: diameter * 0.47, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: diameter, height: diameter)
                .background(tint.opacity(0.11), in: Circle())
                .accessibilityHidden(true)
            HStack(spacing: 5) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Image(systemName: "chevron.right").font(.caption.bold())
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 134, alignment: .center)
        .opacity(enabled ? 1 : 0.58)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct FeatureCard: View {
    let symbol: String
    let title: String
    let detail: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var minHeight: CGFloat = 134

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundStyle(.primary.opacity(0.70)).frame(height: iconSize + 2)
                .accessibilityHidden(true)
            Spacer(minLength: 18)
            HStack(spacing: 5) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary.opacity(0.85))
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            // Reserve the same caption height so neighbouring card titles align.
            Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary)
                .accessibilityHidden(detail.isEmpty)
                .lineSpacing(3).lineLimit(2...)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 7)
        }
        .multilineTextAlignment(.leading)
        .padding(16).frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .opacity(enabled ? 1 : 0.58)
        .background(scheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct FeatureGrid<Items: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var single: Bool = false
    @ViewBuilder var items: () -> Items
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                                 count: single || typeSize >= .xxLarge ? 1 : 2), spacing: 14) {
            items()
        }.buttonStyle(.plain)
    }
}

enum SettingsTopic: String, Identifiable, CaseIterable {
    case saving = "保存设置", live = "实况照片", appearance = "外观与反馈"
    case history = "最近保存", diagnostics = "故障记录", privacy = "使用与隐私"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .saving: return "square.and.arrow.down"
        case .live: return "livephoto"
        case .appearance: return "paintpalette"
        case .history: return "photo.on.rectangle"
        case .diagnostics: return "doc.text.magnifyingglass"
        case .privacy: return "hand.raised"
        }
    }
    var summary: String {
        switch self {
        case .saving: return "自动下载、相册与重复提醒"
        case .live: return "优先保存实况照片"
        case .appearance: return "显示模式、主题色与触感"
        case .history: return "保留时间、容量上限与缓存清理"
        case .diagnostics: return "记录失败、导出汇总"
        case .privacy: return "相册权限与网页会话"
        }
    }
}
