import AppKit
import SwiftUI

// MARK: - Unified 5-Step Typography Scale (tasteskill system.md)

enum ClipFlowType {
    static let sectionTitle: CGFloat = 15
    static let cardTitle: CGFloat = 13
    static let body: CGFloat = 12
    static let meta: CGFloat = 11
    /// Strict minimum font floor across all labels, counts, and keycaps.
    static let mono: CGFloat = 10
}

// MARK: - Unified Folio Button System & Fine-Pointer Hover Layer (tasteskill motion.md)

enum FolioButtonProminence {
    case primary
    case secondary
    case tonalAccent
}

struct FolioButtonStyle: ButtonStyle {
    var prominence: FolioButtonProminence = .secondary
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 11
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        FolioButtonBody(
            configuration: configuration,
            prominence: prominence,
            height: height,
            horizontalPadding: horizontalPadding,
            cornerRadius: cornerRadius
        )
    }
}

private struct FolioButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominence: FolioButtonProminence
    let height: CGFloat
    let horizontalPadding: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var baseFill: Color {
        switch prominence {
        case .primary:
            return FolioTheme.primaryAccent(for: colorScheme)
        case .secondary:
            return FolioTheme.recessedWell(for: colorScheme)
        case .tonalAccent:
            return FolioTheme.sageAccent(for: colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12)
        }
    }

    private var foreground: Color {
        switch prominence {
        case .primary:
            return .white
        case .secondary:
            return Color.primary.opacity(0.88)
        case .tonalAccent:
            return FolioTheme.sageAccent(for: colorScheme)
        }
    }

    private var borderColor: Color {
        switch prominence {
        case .primary:
            return .clear
        case .secondary:
            return isHovered ? FolioTheme.strongHairline(for: colorScheme) : FolioTheme.hairline(for: colorScheme)
        case .tonalAccent:
            return FolioTheme.sageAccent(for: colorScheme).opacity(isHovered ? 0.55 : 0.32)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.system(size: ClipFlowType.meta, weight: prominence == .secondary ? .medium : .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(baseFill.opacity(configuration.isPressed ? 0.82 : 1), in: shape)
            .overlay {
                if isHovered && !configuration.isPressed {
                    shape.fill(
                        prominence == .primary
                            ? Color.black.opacity(0.12)
                            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
                    )
                }
            }
            .overlay(shape.strokeBorder(borderColor, lineWidth: prominence == .primary ? 0 : 0.75))
            .background(shape.fill(baseFill).offset(y: configuration.isPressed || reduceMotion ? 0 : 1.5)
                .opacity(prominence == .primary ? 0.55 : 0))
            .offset(y: reduceMotion ? 0 : (configuration.isPressed ? 1 : (isHovered ? -1 : 0)))
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : ClipFlowMotion.pressScale)
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: isHovered ? 0.15 : 0.12), value: isHovered)
            .animation(reduceMotion ? nil : ClipFlowMotion.press, value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Folio Celadon Switch Toggle Style

struct FolioSwitchToggleStyle: ToggleStyle {
    var showsLabel: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let control = Button {
            configuration.isOn.toggle()
        } label: {
            EmptyView()
        }
        .buttonStyle(FolioSwitchTrackButtonStyle(isOn: configuration.isOn))
        .accessibilityValue(configuration.isOn ? "开启" : "关闭")

        if showsLabel {
            HStack(spacing: 8) {
                configuration.label
                control
            }
        } else {
            control
        }
    }
}

private struct FolioSwitchTrackButtonStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        FolioSwitchTrackView(isOn: isOn, isPressed: configuration.isPressed)
    }
}

private struct FolioSwitchTrackView: View {
    let isOn: Bool
    let isPressed: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private let trackWidth: CGFloat = 34
    private let trackHeight: CGFloat = 18
    private let thumbInset: CGFloat = 2
    private var thumbDiameter: CGFloat { trackHeight - thumbInset * 2 }

    private var trackFill: Color {
        isOn
            ? FolioTheme.switchTrackOn(for: colorScheme)
            : FolioTheme.switchTrackOff(for: colorScheme)
    }

    private var trackBorder: Color {
        if isOn {
            return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
        }
        if isHovered {
            return FolioTheme.strongHairline(for: colorScheme)
        }
        return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    var body: some View {
        let trackShape = Capsule(style: .circular)
        let thumbShape = Capsule(style: .circular)
        let thumbWidth: CGFloat = isPressed && isEnabled ? thumbDiameter + 2.5 : thumbDiameter

        ZStack(alignment: isOn ? .trailing : .leading) {
            trackShape
                .fill(trackFill)
                .overlay {
                    if isHovered && isEnabled && !isPressed {
                        trackShape.fill(
                            isOn
                                ? Color.white.opacity(colorScheme == .dark ? 0.08 : 0.07)
                                : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
                        )
                    }
                }
                .overlay(trackShape.strokeBorder(trackBorder, lineWidth: 1))

            thumbShape
                .fill(Color.white.opacity(isEnabled ? 1 : 0.72))
                .overlay(
                    thumbShape
                        .strokeBorder(
                            Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08),
                            lineWidth: 0.5
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.16),
                    radius: 1.5,
                    x: 0,
                    y: 0.75
                )
                .frame(width: thumbWidth, height: thumbDiameter)
                .padding(thumbInset)
        }
        .frame(width: trackWidth, height: trackHeight)
        .opacity(isEnabled ? 1 : 0.48)
        .contentShape(trackShape)
        .animation(reduceMotion ? nil : ClipFlowMotion.selection, value: isOn)
        .animation(reduceMotion ? nil : ClipFlowMotion.press, value: isPressed)
        .animation(reduceMotion ? nil : .easeOut(duration: isHovered ? 0.15 : 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Calm Folio Color Tokens (Warm Rice-Paper Linen & Quiet Graphite)

enum FolioTheme {
    static func paperEdge(for scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        return LinearGradient(colors: [.white.opacity(dark ? 0.22 : 0.86), .clear,
                                       .black.opacity(dark ? 0.32 : 0.12)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func paperWash(_ tint: Color) -> LinearGradient {
        LinearGradient(colors: [tint.opacity(0.085), .clear], startPoint: .topLeading, endPoint: .center)
    }

    static func paperWell(code: Bool, scheme: ColorScheme) -> Color {
        recessedWell(for: scheme).opacity(code ? 0.54 : 0)
    }

    static var paperInk: Color { Color.primary.opacity(0.88) }

    /// Outer gutter behind protruding spine tabs.
    static func spineGutter(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.098, green: 0.106, blue: 0.129) // #191B21
            : Color(red: 0.918, green: 0.902, blue: 0.867) // #EAE6DD
    }

    /// Main inner folio sheet surface — matches the active spine tab so they merge seamlessly.
    static func folioPage(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.125, green: 0.137, blue: 0.165) // #20232A
            : Color(red: 0.980, green: 0.976, blue: 0.961) // #FAF9F5
    }

    /// Recessed tray for Search, Paste Stack, and Time Dial.
    static func recessedWell(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.094, green: 0.102, blue: 0.125) // #181A20
            : Color(red: 0.937, green: 0.925, blue: 0.898) // #EFECE5
    }

    /// Paper card surfaces stepped by Z-depth layer (0 = front card, 1...3 = peeking background cards).
    static func deckCardFill(depth: Int, for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            switch depth {
            case 0: return Color(red: 0.149, green: 0.165, blue: 0.204) // #262A34
            case 1: return Color(red: 0.133, green: 0.149, blue: 0.184) // #22262F
            case 2: return Color(red: 0.118, green: 0.131, blue: 0.163) // #1E212A
            default: return Color(red: 0.106, green: 0.118, blue: 0.147) // #1B1E25
            }
        } else {
            switch depth {
            case 0: return Color.white
            case 1: return Color(red: 0.957, green: 0.949, blue: 0.925) // #F4F2EC
            case 2: return Color(red: 0.929, green: 0.918, blue: 0.886) // #EDEAE2
            default: return Color(red: 0.902, green: 0.886, blue: 0.851) // #E6E2D9
            }
        }
    }

    /// Continuous RGB interpolation of archival paper depth (`0.0 ... 3.0`) so scrolling
    /// through the filing box glides smoothly with ZERO discrete color flashing or strobing.
    static func deckCardFill(continuousDepth: CGFloat, for scheme: ColorScheme) -> Color {
        let t = Double(min(1, max(0, continuousDepth / 3.0)))
        if scheme == .dark {
            let r = 0.149 + (0.106 - 0.149) * t
            let g = 0.165 + (0.118 - 0.165) * t
            let b = 0.204 + (0.147 - 0.204) * t
            return Color(red: r, green: g, blue: b)
        } else {
            let r = 1.000 + (0.902 - 1.000) * t
            let g = 1.000 + (0.886 - 1.000) * t
            let b = 1.000 + (0.851 - 1.000) * t
            return Color(red: r, green: g, blue: b)
        }
    }

    static func hairline(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.09)
            : Color(red: 0.863, green: 0.843, blue: 0.800) // #DCD7CC
    }

    static func strongHairline(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.20)
            : Color(red: 0.725, green: 0.698, blue: 0.643) // #B9B2A4
    }

    /// Single unified primary accent (Celadon Sage across both Light & Dark — zero violet/lavender).
    static func primaryAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.239, green: 0.412, blue: 0.349) // #3D6959 (>= 6.2:1 with white text)
            : Color(red: 0.220, green: 0.420, blue: 0.340) // #386B56 (>= 5.8:1 with white text)
    }

    /// Sage ink for labels, badges, and tonal strokes (>= 4.5:1 on folio surfaces).
    static func sageAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.467, green: 0.725, blue: 0.624) // #77B99F
            : Color(red: 0.200, green: 0.400, blue: 0.318) // #336651
    }

    /// Switch track fill when enabled: exact Celadon Sage in Light Mode (matching primary buttons),
    /// lifted Celadon Sage in Dark Mode for >= 3:1 contrast against dark card surfaces and white knob.
    static func switchTrackOn(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.278, green: 0.514, blue: 0.427) // #47836D
            : primaryAccent(for: .light)                 // #386B56
    }

    /// Switch track fill when off: warm ceramic stone in Light Mode, translucent graphite in Dark Mode.
    static func switchTrackOff(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.16)
            : Color(red: 0.855, green: 0.839, blue: 0.808) // #DAD6CE
    }

    /// Distinct Morandi mineral tints for inactive protruding spine tabs (high legibility in Dark Mode, zero violet).
    static func spineTabFill(for category: ClipCategory?, isSettings: Bool = false, scheme: ColorScheme) -> Color {
        if scheme == .dark {
            if isSettings { return Color(red: 0.133, green: 0.149, blue: 0.188) }
            switch category {
            case .all, .none: return Color(red: 0.149, green: 0.169, blue: 0.212)   // cool graphite
            case .pinned: return Color(red: 0.122, green: 0.220, blue: 0.190)      // celadon sage
            case .text: return Color(red: 0.137, green: 0.188, blue: 0.251)        // porcelain slate
            case .code: return Color(red: 0.235, green: 0.188, blue: 0.125)        // warm amber-ochre
            case .links: return Color(red: 0.114, green: 0.196, blue: 0.271)       // fjord blue
            case .images: return Color(red: 0.110, green: 0.218, blue: 0.231)      // seafoam teal
            case .protected: return Color(red: 0.243, green: 0.137, blue: 0.137)   // terracotta clay
            }
        } else {
            if isSettings { return Color(red: 0.886, green: 0.875, blue: 0.847) }
            switch category {
            case .all, .none: return Color(red: 0.910, green: 0.898, blue: 0.871)
            case .pinned: return Color(red: 0.788, green: 0.835, blue: 0.808) // Morandi celadon
            case .code: return Color(red: 0.878, green: 0.847, blue: 0.788)   // warm sand-ochre
            case .text: return Color(red: 0.835, green: 0.855, blue: 0.878)   // misty porcelain
            case .links: return Color(red: 0.800, green: 0.839, blue: 0.875)  // mineral fjord-blue (no lavender)
            case .images: return Color(red: 0.788, green: 0.835, blue: 0.839) // seafoam mist
            case .protected: return Color(red: 0.871, green: 0.816, blue: 0.804) // muted terracotta
            }
        }
    }

    /// High-contrast mineral accent color for each spine tab's leading edge bar & count ink.
    static func spineTabAccent(for category: ClipCategory?, isSettings: Bool = false, scheme: ColorScheme) -> Color {
        if scheme == .dark {
            if isSettings { return Color(red: 0.620, green: 0.663, blue: 0.741) }
            switch category {
            case .all, .none: return Color(red: 0.643, green: 0.706, blue: 0.796)   // silver-slate
            case .pinned: return Color(red: 0.439, green: 0.784, blue: 0.647)      // bright celadon sage
            case .text: return Color(red: 0.569, green: 0.733, blue: 0.925)        // bright porcelain blue
            case .code: return Color(red: 0.906, green: 0.714, blue: 0.427)        // bright warm ochre
            case .links: return Color(red: 0.443, green: 0.737, blue: 0.933)       // bright fjord azure
            case .images: return Color(red: 0.396, green: 0.796, blue: 0.796)      // bright seafoam
            case .protected: return Color(red: 0.918, green: 0.518, blue: 0.494)   // bright terracotta coral
            }
        } else {
            if isSettings { return Color(red: 0.44, green: 0.43, blue: 0.40) }
            switch category {
            case .all, .none: return Color(red: 0.35, green: 0.37, blue: 0.39)
            case .pinned: return Color(red: 0.20, green: 0.45, blue: 0.35)
            case .text: return Color(red: 0.25, green: 0.40, blue: 0.54)
            case .code: return Color(red: 0.60, green: 0.42, blue: 0.16)
            case .links: return Color(red: 0.18, green: 0.42, blue: 0.62)
            case .images: return Color(red: 0.16, green: 0.46, blue: 0.48)
            case .protected: return Color(red: 0.64, green: 0.26, blue: 0.24)
            }
        }
    }
}

// MARK: - App Icon Resolver & Badge

@MainActor
final class AppIconResolver {
    static let shared = AppIconResolver()
    private let cache = NSCache<NSString, NSImage>()
    private var missingIDs = Set<String>()

    private let fallbackBundleIDs: [String: String] = [
        "Xcode": "com.apple.dt.Xcode",
        "Safari": "com.apple.Safari",
        "终端": "com.apple.Terminal",
        "Terminal": "com.apple.Terminal",
        "预览": "com.apple.Preview",
        "Preview": "com.apple.Preview",
        "备忘录": "com.apple.Notes",
        "Notes": "com.apple.Notes",
        "文本编辑": "com.apple.TextEdit",
        "TextEdit": "com.apple.TextEdit",
        "信息": "com.apple.MobileSMS",
        "Messages": "com.apple.MobileSMS",
        "访达": "com.apple.finder",
        "Finder": "com.apple.finder"
    ]

    func icon(bundleID: String?, sourceApp: String) -> NSImage? {
        let resolvedID = (bundleID?.isEmpty == false ? bundleID : nil) ?? fallbackBundleIDs[sourceApp]
        guard let resolvedID else { return nil }
        if let cached = cache.object(forKey: resolvedID as NSString) {
            return cached
        }
        if missingIDs.contains(resolvedID) {
            return nil
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: resolvedID) else {
            missingIDs.insert(resolvedID)
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        cache.setObject(image, forKey: resolvedID as NSString)
        return image
    }

    func prewarm(items: [ClipboardItem]) {
        var seen = Set<String>()
        for item in items {
            let key = item.sourceBundleID ?? item.sourceApp
            if seen.insert(key).inserted {
                _ = icon(bundleID: item.sourceBundleID, sourceApp: item.sourceApp)
            }
        }
    }
}

struct AppIconBadgeView: View {
    let item: ClipboardItem
    var size: CGFloat = 24
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let nsImage = AppIconResolver.shared.icon(bundleID: item.sourceBundleID, sourceApp: item.sourceApp) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(item.kind.tint.opacity(colorScheme == .dark ? 0.22 : 0.15))
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(item.kind.labelColor(for: colorScheme))
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - 5-Minute Sensitive Expiry Countdown Ring

struct ExpiryCountdownRing: View {
    let item: ClipboardItem
    var compact = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if item.autoExpire, let expiresAt = item.expiresAt {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let remaining = max(0, expiresAt.timeIntervalSince(context.date))
                let total = max(1, expiresAt.timeIntervalSince(item.protectionStartedAt))
                let progress = min(1, max(0, remaining / total))
                let label = Self.format(seconds: Int(ceil(remaining)))
                let accent = ClipCategory.protected.labelColor(for: colorScheme)

                if compact {
                    HStack(spacing: 3.5) {
                        ZStack {
                            Circle()
                                .stroke(accent.opacity(0.20), lineWidth: 1.8)
                            Circle()
                                .trim(from: 0, to: progress)
                                .stroke(accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 10, height: 10)

                        Text(label)
                            .font(.system(size: ClipFlowType.mono, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .fixedSize()
                    .accessibilityLabel("剩余 \(label) 过期")
                } else {
                    ZStack {
                        Circle()
                            .stroke(accent.opacity(0.18), lineWidth: 2.5)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(label)
                            .font(.system(size: ClipFlowType.mono, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                    }
                    .frame(width: 38, height: 38)
                    .accessibilityLabel("剩余 \(label) 自动销毁")
                }
            }
        }
    }

    static func format(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Left Protruding Stationery Spine Index Tabs (Concept 2)

/// Rounded on the leading (outer) edge, flat on the trailing edge where it meets the Folio sheet.
struct FolioSpineTabShape: Shape {
    var radius: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + r), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Three-sided outer border (top, leading, bottom) so an active spine tab merges seamlessly into the page.
struct FolioSpineTabOpenBorder: Shape {
    var radius: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + r), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

struct FolioSpineTabsView: View {
    @ObservedObject var store: ClipFlowStore
    @ObservedObject var navigation: MainWindowNavigation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let spineWidth: CGFloat = 52

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Spacer().frame(height: 38)

            ForEach(ClipCategory.allCases) { category in
                let active = navigation.page == .history && store.selectedCategory == category
                spineButton(
                    title: category.shortTitle,
                    count: store.count(for: category),
                    icon: category.icon,
                    fill: active
                        ? FolioTheme.folioPage(for: colorScheme)
                        : FolioTheme.spineTabFill(for: category, scheme: colorScheme),
                    accent: FolioTheme.spineTabAccent(for: category, scheme: colorScheme),
                    isSelected: active,
                    accessibilityTitle: "\(category.title)，\(store.count(for: category)) 条"
                ) {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) {
                        store.selectedCategory = category
                        navigation.select(.history)
                    }
                }
            }

            Spacer(minLength: 6)

            let snippetsSelected = navigation.page == .snippets
            spineButton(
                title: "片段",
                count: store.snippets.count,
                icon: "folder",
                fill: snippetsSelected
                    ? FolioTheme.folioPage(for: colorScheme)
                    : FolioTheme.spineTabFill(for: .pinned, scheme: colorScheme),
                accent: FolioTheme.spineTabAccent(for: .pinned, scheme: colorScheme),
                isSelected: snippetsSelected,
                accessibilityTitle: "常用片段，\(store.snippets.count) 个"
            ) {
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) {
                    navigation.select(.snippets)
                }
            }

            let settingsSelected = navigation.page == .settings
            spineButton(
                title: "设置",
                count: nil,
                icon: "gearshape",
                fill: settingsSelected
                    ? FolioTheme.folioPage(for: colorScheme)
                    : FolioTheme.spineTabFill(for: nil, isSettings: true, scheme: colorScheme),
                accent: FolioTheme.spineTabAccent(for: nil, isSettings: true, scheme: colorScheme),
                isSelected: settingsSelected,
                accessibilityTitle: "偏好设置"
            ) {
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) {
                    navigation.select(.settings)
                }
            }

            Spacer().frame(height: 28)
        }
        .frame(width: Self.spineWidth)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("活页书口分类折签")
    }

    private func spineButton(
        title: String,
        count: Int?,
        icon: String? = nil,
        fill: Color,
        accent: Color,
        isSelected: Bool,
        accessibilityTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        FolioSpineTabItem(
            title: title,
            count: count,
            icon: icon,
            fill: fill,
            accent: accent,
            isSelected: isSelected,
            accessibilityTitle: accessibilityTitle,
            action: action
        )
    }
}

/// React to a committed insert only. The animation carries no clipboard text.
private struct FilingFeedback: ViewModifier {
    let count: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var previous: Int?
    @State private var ticket = 0

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if ticket != 0 && !reduced {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.primary)
                    .frame(width: 9, height: 6)
                    .modifier(FileSlip())
                    .id(ticket)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { previous = count }
        .onChangeBackward(of: count) {
            if let count, let previous, count > previous, !reduced { ticket += 1 }
            previous = count
        }
    }

    private struct FileSlip: ViewModifier {
        @State private var landed = false
        func body(content: Content) -> some View {
            content.rotationEffect(.degrees(landed ? 0 : -14))
                .offset(y: landed ? 3 : -10)
                .opacity(landed ? 0 : 0.9)
                .onAppear {
                    withAnimation(.timingCurve(0.32, 0, 0.22, 1, duration: 0.32)) { landed = true }
                }
        }
    }
}

private struct FolioSpineTabItem: View {
    let title: String
    let count: Int?
    let icon: String?
    let fill: Color
    let accent: Color
    let isSelected: Bool
    let accessibilityTitle: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let ink = isSelected ? Color.white : ClipFlowPalette.secondaryText(for: colorScheme)
        let face = isSelected ? FolioTheme.primaryAccent(for: colorScheme) : fill.opacity(isHovered ? 1 : 0.48)
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon ?? "doc")
                    .modifier(FilingFeedback(count: icon == "folder" ? count : nil))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? .white : accent)
                    .frame(height: 15)
                HStack(spacing: 3) {
                    Text(title).font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    if let count, count > 0 {
                        Text(count > 999 ? "999+" : String(count)).font(.system(size: 10, weight: .medium)).monospacedDigit()
                            .foregroundStyle(ink.opacity(isSelected ? 0.93 : 0.88))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.9)
                .foregroundStyle(ink)
            }
            .frame(width: FolioSpineTabsView.spineWidth, height: 44)
            .background(FolioSpineTabShape(radius: 10).fill(face)
                .shadow(color: .black.opacity(isSelected ? 0.14 : 0), radius: 3, x: -1, y: 2))
            .overlay(alignment: .leading) {
                Capsule().fill(accent).frame(width: 2, height: 14)
                    .opacity(isSelected ? 0 : (isHovered ? 1 : 0.48))
                    .padding(.leading, 4).allowsHitTesting(false)
            }
            .overlay(FolioSpineTabOpenBorder(radius: 10)
                .stroke(isSelected ? .clear : FolioTheme.hairline(for: colorScheme).opacity(0.44), lineWidth: 0.6))
            .offset(x: reduceMotion ? 0 : (!isSelected && isHovered ? -2 : 0))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : ClipFlowMotion.paperHover, value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(accessibilityTitle)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

// MARK: - Sequential Paste Queue Tray ("顺序粘贴 · ① → ② → ③")

struct PasteStackTrayView: View {
    @ObservedObject var store: ClipFlowStore
    @ObservedObject var pasteStack: PasteStackState
    let onPasteNext: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let queued = pasteStack.queuedItems(from: store.items)
        if !queued.isEmpty || pasteStack.autoCollectEnabled {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "square.stack.3d.down.right")
                        .font(.system(size: ClipFlowType.meta, weight: .semibold))
                        .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
                    Text(queued.isEmpty ? "顺序粘贴" : "待贴 \(queued.count)")
                        .font(.system(size: ClipFlowType.meta, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.88))
                }
                .fixedSize()

                if queued.isEmpty {
                    Text("新复制的内容会自动排到队尾")
                        .font(.system(size: ClipFlowType.meta))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(-1)
                    Button {
                        withAnimation(reduceMotion ? nil : ClipFlowMotion.fade) {
                            pasteStack.autoCollectEnabled = false
                        }
                    } label: {
                        Text("停止自动入队")
                    }
                    .buttonStyle(FolioButtonStyle(
                        prominence: .tonalAccent,
                        height: 24,
                        horizontalPadding: 9,
                        cornerRadius: 7
                    ))
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Array(queued.enumerated()), id: \.element.id) { index, item in
                                HStack(spacing: 5) {
                                    Text("\(index + 1)")
                                        .font(.system(size: ClipFlowType.mono, weight: .bold, design: .monospaced))
                                        .frame(minWidth: 16, minHeight: 16)
                                        .foregroundStyle(index == 0 ? .white : ClipFlowPalette.secondaryText(for: colorScheme))
                                        .background(index == 0 ? FolioTheme.primaryAccent(for: colorScheme) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .accessibilityLabel(index == 0 ? "下一条" : "第 \(index + 1) 条")
                                    Text(Self.shortLabel(for: item, store: store))
                                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                                        .lineLimit(1)
                                        .frame(maxWidth: 96, alignment: .leading)
                                    Button {
                                        withAnimation(reduceMotion ? nil : ClipFlowMotion.fade) {
                                            pasteStack.remove(item.id)
                                        }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: ClipFlowType.mono - 1, weight: .bold))
                                            .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                                            .frame(width: 20, height: 24).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("移出队列")
                                    .accessibilityLabel("移出第 \(index + 1) 条")
                                }
                                .padding(.leading, 4)
                                .padding(.trailing, 2)
                                .frame(height: 24)
                                .background(FolioTheme.deckCardFill(depth: 0, for: colorScheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(index == 0 ? FolioTheme.sageAccent(for: colorScheme).opacity(0.55)
                                                     : FolioTheme.hairline(for: colorScheme), lineWidth: 0.8))
                            }
                        }
                    }

                    Menu {
                        Toggle("自动入队", isOn: $pasteStack.autoCollectEnabled)
                        if let id = pasteStack.manualHead, store.item(withID: id) != nil {
                            Button("已手动粘贴，移出队首") { pasteStack.advance(id) }
                        } else if let id = pasteStack.lastAdvanced, store.item(withID: id) != nil {
                            Button("放回上一条") { pasteStack.undoAdvance() }
                                .disabled(pasteStack.queuedIDs.count >= pasteStack.maxCapacity)
                        }
                        Divider()
                        Button("清空待贴队列", role: .destructive) { pasteStack.clear() }
                    } label: {
                        HStack(spacing: 4) {
                            if pasteStack.autoCollectEnabled { Image(systemName: "checkmark") }
                            Text(pasteStack.autoCollectEnabled ? "自动入队" : "队列")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                        .foregroundStyle(pasteStack.autoCollectEnabled ? FolioTheme.sageAccent(for: colorScheme)
                                             : ClipFlowPalette.secondaryText(for: colorScheme))
                        .frame(height: 26).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("管理自动入队和待贴队列")
                    .accessibilityLabel("队列选项")
                    .accessibilityValue(pasteStack.autoCollectEnabled ? "自动入队已开启" : "自动入队已关闭")

                    // Tonal-accent secondary prominence so the screen keeps strictly ONE filled primary button ("粘贴 ↩").
                    Button(action: onPasteNext) {
                        Text("粘贴下一条")
                    }
                    .buttonStyle(FolioButtonStyle(
                        prominence: .tonalAccent,
                        height: 26,
                        horizontalPadding: 10,
                        cornerRadius: 7
                    ))
                    .fixedSize()
                    .help("粘贴第 1 条。发送失败时保留队首")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(FolioTheme.recessedWell(for: colorScheme), in: RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
                    .strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1)
            )
            .transition(reduceMotion ? .identity : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity))
        }
    }

    static func shortLabel(for item: ClipboardItem, store: ClipFlowStore) -> String {
        // Background surfaces never repeat text revealed inside the full card.
        if item.isSensitive { return "敏感记录" }
        if item.isImage {
            return item.title
        }
        let first = ClipboardCardSummary.plainFirstLine(of: String(store.displayFullText(for: item).prefix(320)))
        return first.isEmpty ? item.title : first
    }
}

/// Compact subheader trigger shown only when the Paste Queue tray is collapsed (empty & auto-collect off).
struct PasteStackSubheaderToggle: View {
    @ObservedObject var pasteStack: PasteStackState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if pasteStack.queuedIDs.isEmpty && !pasteStack.autoCollectEnabled {
            Button {
                withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) {
                    pasteStack.autoCollectEnabled = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right")
                        .font(.system(size: ClipFlowType.mono, weight: .semibold))
                        .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
                    Text("顺序粘贴")
                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(FolioTheme.recessedWell(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("开启顺序粘贴，新复制的内容将按顺序自动入队")
        }
    }
}

// MARK: - Subtle Tactile Keycap Badge

struct TactileKeycap: View {
    let label: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 18)
            .background {
                let key = RoundedRectangle(cornerRadius: 5, style: .continuous)
                key.fill(FolioTheme.strongHairline(for: colorScheme)).offset(y: 1.5)
                key.fill(FolioTheme.deckCardFill(depth: 0, for: colorScheme))
                    .overlay(key.strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 0.75))
            }
            .fixedSize()
    }
}
