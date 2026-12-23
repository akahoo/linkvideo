import SwiftUI

enum Palette: String, CaseIterable {
    // Keep existing AppStorage keys when changing the visible palette.
    static let defaultTheme = Palette.hermes
    case aqua = "水漾蓝"
    case hermes = "爱马仕橙"
    case haze = "雾霾蓝"
    case sea = "深海青"
    case blue = "靛蓝"
    case plum = "莓紫"
    case red = "系统红"
    case orange = "系统橙"
    case yellow = "系统黄"
    case green = "系统绿"
    case mint = "系统薄荷绿"
    case teal = "系统青绿"
    case cyan = "系统天蓝"
    case systemBlue = "系统蓝"
    case indigo = "系统靛蓝"
    case purple = "系统紫"
    case pink = "系统粉"
    case gray = "系统灰"

    private var swatch: (name: String, base: Int, light: Int, dark: Int, blackText: Bool) {
        switch self {
        case .sea: return ("松针", 0x28645C, 0x20584F, 0x85CBBB, false)
        case .blue: return ("午夜蓝", 0x344B70, 0x314969, 0x9BB8E5, false)
        case .plum: return ("桑葚", 0x754966, 0x683A59, 0xDDA4C5, false)
        case .aqua: return ("青瓷", 0x80B5AA, 0x285F58, 0x98D4C7, true)
        case .hermes: return ("陶土", 0xC47553, 0x873F24, 0xEEA583, true)
        case .haze: return ("雨青", 0x8399AD, 0x415A70, 0xB1CBE2, true)
        case .red: return ("石榴", 0x9E424B, 0x8D303C, 0xF39DA6, false)
        case .orange: return ("杏茶", 0xE1AA76, 0x804922, 0xF3BC87, true)
        case .yellow: return ("麦金", 0xD1B363, 0x705315, 0xEACA79, true)
        case .green: return ("橄榄", 0x828C58, 0x505C2C, 0xC0CE8C, true)
        case .mint: return ("鼠尾草", 0xA5BCA1, 0x3F6044, 0xBCDAB9, true)
        case .teal: return ("孔雀青", 0x246679, 0x18576A, 0x7FC8DA, false)
        case .cyan: return ("冰川蓝", 0x89BDDA, 0x275A76, 0x9ED5F2, true)
        case .systemBlue: return ("群青", 0x4665A4, 0x354F89, 0x9FBFFF, false)
        case .indigo: return ("暮蓝", 0x5C568E, 0x51477D, 0xBCB4EF, false)
        case .purple: return ("藤萝", 0xAA94C5, 0x674B83, 0xD4B8F3, true)
        case .pink: return ("豆沙", 0xD4959F, 0x864050, 0xEFB3BE, true)
        case .gray: return ("石墨", 0x525962, 0x454B54, 0xC4CBD5, false)
        }
    }
    private func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255, opacity: 1)
    }
    var displayName: String { swatch.name }
    var button: Color { rgb(swatch.base) }
    var foreground: Color { swatch.blackText ? .black : .white }
    func accent(_ scheme: ColorScheme) -> Color {
        rgb(scheme == .dark ? swatch.dark : swatch.light)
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

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SettingLabel("主题色", "paintpalette")
                    Spacer()
                    Text(palette.displayName).foregroundStyle(currentColor)
                }
                swatches
            }
            .padding(.vertical, 5)
        }
        .tint(currentColor)
        .buttonStyle(.plain)
    }

    private var swatches: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 6) {
            ForEach(Palette.allCases, id: \.self) { color in
                Button { palette = color } label: {
                    Circle().fill(color.button)
                        .frame(width: 28, height: 28)
                        .overlay {
                            if palette == color {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(color.foreground)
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
                .accessibilityLabel(color.displayName)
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

struct GlassActionStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        return configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(tint.opacity(enabled ? 1 : 0.4))
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                Capsule().fill(opaque ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground)) : AnyShapeStyle(.thinMaterial))
                    .overlay {
                        Capsule().fill(LinearGradient(colors: [
                            .white.opacity(dark ? 0.17 : 0.38), .white.opacity(0.02),
                            .black.opacity(0.04), .white.opacity(0.12)
                        ], startPoint: .top, endPoint: .bottom))
                    }
                    .overlay {
                        Capsule().strokeBorder(LinearGradient(colors: [
                            .white.opacity(0.78), .white.opacity(0.12), .white.opacity(0.48)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(dark ? 0.22 : 0.14), radius: 6, y: 3)
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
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
    @AppStorage("palette") private var palette = Palette.defaultTheme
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

/// Shared 50-unit paths. Home and settings use distinct download icons.
struct HomeGlyph: Shape {
    enum Kind { case download, share, trash, settings }
    let kind: Kind
    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch kind {
        case .download:
            p.move(to: CGPoint(x: 23, y: 6))
            p.addQuadCurve(to: CGPoint(x: 25, y: 4), control: CGPoint(x: 23, y: 4))
            p.addQuadCurve(to: CGPoint(x: 27, y: 6), control: CGPoint(x: 27, y: 4))
            p.addLine(to: CGPoint(x: 27, y: 12))
            p.addLine(to: CGPoint(x: 23, y: 12))
            p.closeSubpath()
            p.move(to: CGPoint(x: 23, y: 12))
            p.addLine(to: CGPoint(x: 15, y: 12))
            p.addQuadCurve(to: CGPoint(x: 7, y: 20), control: CGPoint(x: 7, y: 12))
            p.addLine(to: CGPoint(x: 7, y: 38))
            p.addQuadCurve(to: CGPoint(x: 15, y: 46), control: CGPoint(x: 7, y: 46))
            p.addLine(to: CGPoint(x: 35, y: 46))
            p.addQuadCurve(to: CGPoint(x: 43, y: 38), control: CGPoint(x: 43, y: 46))
            p.addLine(to: CGPoint(x: 43, y: 20))
            p.addQuadCurve(to: CGPoint(x: 35, y: 12), control: CGPoint(x: 43, y: 12))
            p.addLine(to: CGPoint(x: 27, y: 12))
            p.addLine(to: CGPoint(x: 27, y: 29))
            p.addLine(to: CGPoint(x: 32, y: 24))
            p.addCurve(to: CGPoint(x: 35, y: 27), control1: CGPoint(x: 34, y: 22), control2: CGPoint(x: 37, y: 25))
            p.addLine(to: CGPoint(x: 26.5, y: 35.5))
            p.addQuadCurve(to: CGPoint(x: 23.5, y: 35.5), control: CGPoint(x: 25, y: 37))
            p.addLine(to: CGPoint(x: 15, y: 27))
            p.addCurve(to: CGPoint(x: 18, y: 24), control1: CGPoint(x: 13, y: 25), control2: CGPoint(x: 16, y: 22))
            p.addLine(to: CGPoint(x: 23, y: 29))
            p.closeSubpath()
        case .share:
            p.move(to: CGPoint(x: 28, y: 8))
            p.addQuadCurve(to: CGPoint(x: 31, y: 7), control: CGPoint(x: 28, y: 4))
            p.addLine(to: CGPoint(x: 47, y: 22))
            p.addQuadCurve(to: CGPoint(x: 47, y: 26), control: CGPoint(x: 49, y: 24))
            p.addLine(to: CGPoint(x: 31, y: 41))
            p.addQuadCurve(to: CGPoint(x: 28, y: 40), control: CGPoint(x: 28, y: 44))
            p.addLine(to: CGPoint(x: 28, y: 33))
            p.addCurve(to: CGPoint(x: 5, y: 41), control1: CGPoint(x: 17, y: 32), control2: CGPoint(x: 10, y: 35))
            p.addQuadCurve(to: CGPoint(x: 2, y: 40), control: CGPoint(x: 2, y: 44))
            p.addCurve(to: CGPoint(x: 28, y: 15), control1: CGPoint(x: 3, y: 24), control2: CGPoint(x: 13, y: 15))
            p.closeSubpath()
        case .trash:
            p.move(to: CGPoint(x: 7, y: 11))
            p.addLine(to: CGPoint(x: 15, y: 11))
            p.addLine(to: CGPoint(x: 16, y: 8))
            p.addQuadCurve(to: CGPoint(x: 20, y: 5), control: CGPoint(x: 17, y: 5))
            p.addLine(to: CGPoint(x: 30, y: 5))
            p.addQuadCurve(to: CGPoint(x: 34, y: 8), control: CGPoint(x: 33, y: 5))
            p.addLine(to: CGPoint(x: 35, y: 11))
            p.addLine(to: CGPoint(x: 43, y: 11))
            p.addQuadCurve(to: CGPoint(x: 43, y: 15), control: CGPoint(x: 47, y: 13))
            p.addLine(to: CGPoint(x: 40, y: 15))
            p.addLine(to: CGPoint(x: 38, y: 40))
            p.addQuadCurve(to: CGPoint(x: 32, y: 46), control: CGPoint(x: 38, y: 46))
            p.addLine(to: CGPoint(x: 18, y: 46))
            p.addQuadCurve(to: CGPoint(x: 12, y: 40), control: CGPoint(x: 12, y: 46))
            p.addLine(to: CGPoint(x: 10, y: 15))
            p.addLine(to: CGPoint(x: 7, y: 15))
            p.addQuadCurve(to: CGPoint(x: 7, y: 11), control: CGPoint(x: 3, y: 13))
            p.closeSubpath()
            p.move(to: CGPoint(x: 18, y: 11))
            p.addLine(to: CGPoint(x: 32, y: 11))
            p.addLine(to: CGPoint(x: 31, y: 8))
            p.addLine(to: CGPoint(x: 19, y: 8))
            p.closeSubpath()
            p.move(to: CGPoint(x: 19, y: 21))
            p.addQuadCurve(to: CGPoint(x: 23, y: 21), control: CGPoint(x: 21, y: 18))
            p.addLine(to: CGPoint(x: 23, y: 37))
            p.addQuadCurve(to: CGPoint(x: 19, y: 37), control: CGPoint(x: 21, y: 40))
            p.closeSubpath()
            p.move(to: CGPoint(x: 27, y: 21))
            p.addQuadCurve(to: CGPoint(x: 31, y: 21), control: CGPoint(x: 29, y: 18))
            p.addLine(to: CGPoint(x: 31, y: 37))
            p.addQuadCurve(to: CGPoint(x: 27, y: 37), control: CGPoint(x: 29, y: 40))
            p.closeSubpath()
        case .settings:
            p.move(to: CGPoint(x: 20, y: 4))
            p.addQuadCurve(to: CGPoint(x: 30, y: 4), control: CGPoint(x: 25, y: 3))
            p.addCurve(to: CGPoint(x: 41, y: 10), control1: CGPoint(x: 30, y: 10), control2: CGPoint(x: 36, y: 13))
            p.addQuadCurve(to: CGPoint(x: 46, y: 20), control: CGPoint(x: 45, y: 14))
            p.addCurve(to: CGPoint(x: 46, y: 30), control1: CGPoint(x: 40, y: 22), control2: CGPoint(x: 40, y: 28))
            p.addQuadCurve(to: CGPoint(x: 41, y: 40), control: CGPoint(x: 45, y: 36))
            p.addCurve(to: CGPoint(x: 30, y: 46), control1: CGPoint(x: 36, y: 37), control2: CGPoint(x: 30, y: 40))
            p.addQuadCurve(to: CGPoint(x: 20, y: 46), control: CGPoint(x: 25, y: 47))
            p.addCurve(to: CGPoint(x: 9, y: 40), control1: CGPoint(x: 20, y: 40), control2: CGPoint(x: 14, y: 37))
            p.addQuadCurve(to: CGPoint(x: 4, y: 30), control: CGPoint(x: 5, y: 36))
            p.addCurve(to: CGPoint(x: 4, y: 20), control1: CGPoint(x: 10, y: 28), control2: CGPoint(x: 10, y: 22))
            p.addQuadCurve(to: CGPoint(x: 9, y: 10), control: CGPoint(x: 5, y: 14))
            p.addCurve(to: CGPoint(x: 20, y: 4), control1: CGPoint(x: 14, y: 13), control2: CGPoint(x: 20, y: 10))
            p.closeSubpath()
            p.move(to: CGPoint(x: 34, y: 25))
            p.addCurve(to: CGPoint(x: 16, y: 25), control1: CGPoint(x: 34, y: 37), control2: CGPoint(x: 16, y: 37))
            p.addCurve(to: CGPoint(x: 34, y: 25), control1: CGPoint(x: 16, y: 13), control2: CGPoint(x: 34, y: 13))
            p.closeSubpath()
        }
        // Trim the built-in padding so the visible glyph fits the 20 pt frame.
        let bounds: CGRect
        switch kind {
        case .download, .share: bounds = p.boundingRect
        default: bounds = CGRect(x: 0, y: 0, width: 50, height: 50)
        }
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return p.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                           tx: rect.midX - bounds.midX * scale, ty: rect.midY - bounds.midY * scale))
    }
}

struct HomeActionCard: View {
    let download: Bool
    let palette: Palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var captionSize: CGFloat = 12.5
    private var alignment: Alignment {
        if typeSize >= .xxLarge { return .center }
        return download ? .trailing : .leading
    }
    var body: some View {
        VStack(spacing: 7) {
            HomeGlyph(kind: download ? .download : .share)
                .fill(palette.accent(scheme))
                .frame(width: 20, height: 20)
            Text(download ? "保存" : "分享")
                .font(.system(size: captionSize))
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 14)
        .frame(minWidth: 66)
        .frame(maxWidth: .infinity, alignment: alignment)
        .opacity(enabled ? 1 : 0.55)
        .contentShape(Rectangle())
    }
}

struct RecentChevron: View {
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 12
    var body: some View {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: height * 0.46, y: height / 2))
            path.addLine(to: CGPoint(x: 0, y: height))
        }
        .stroke(Color(white: 0.69), style: StrokeStyle(lineWidth: height * 0.18, lineCap: .round, lineJoin: .round))
        .frame(width: height * 0.46, height: height)
        .offset(y: height / 12) // 对齐中文标题的视觉中心。
        .accessibilityHidden(true)
    }
}

struct RemovalTitle: View {
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 24
    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            HomeGlyph(kind: .trash)
                .fill(style: FillStyle(eoFill: true))
                .frame(width: side, height: side)
                .accessibilityHidden(true)
            Text("删除所有内容")
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(scheme == .dark ? Color(red: 0.85, green: 0.61, blue: 0.62)
                         : Color(red: 0.525, green: 0.247, blue: 0.275))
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
                .foregroundStyle(.primary.opacity(0.70))
                .frame(height: iconSize + 4)
                .padding(.bottom, 10)
                .accessibilityHidden(true)
            HStack(spacing: 5) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary.opacity(0.85))
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            // Reserve the same caption height so neighbouring card titles align.
            Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary)
                .accessibilityHidden(detail.isEmpty)
                .lineSpacing(3).lineLimit(2...)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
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
    @ViewBuilder var items: () -> Items
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                                 count: typeSize >= .xxLarge ? 1 : 2), spacing: 14) {
            items()
        }.buttonStyle(.plain)
    }
}

enum SettingsTopic: String, Identifiable, CaseIterable {
    case saving = "保存设置", appearance = "外观"
    case history = "最近保存", diagnostics = "故障记录", privacy = "使用与隐私"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .saving: return "square.and.arrow.down"
        case .appearance: return "paintpalette"
        case .history: return "photo.on.rectangle"
        case .diagnostics: return "doc.text.magnifyingglass"
        case .privacy: return "hand.raised"
        }
    }
    var summary: String {
        switch self {
        case .saving: return "手机相册与实况照片"
        case .appearance: return "显示模式与主题色"
        case .history: return "保留时间、容量上限与缓存清理"
        case .diagnostics: return "记录失败、导出汇总"
        case .privacy: return "相册权限与网页会话"
        }
    }
}
