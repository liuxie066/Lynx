import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

// Use the established property wrapper even when SDK 27 also exports a State macro.
// This keeps the skeleton buildable with Command Line Tools lacking SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>

struct LynxApp: App {
    @NSApplicationDelegateAdaptor(LynxDelegate.self) private var delegate
    @StateObject private var store = AppStore(autoSelectMarket: true)
    var body: some Scene {
        Window("Lynx", id: "main") {
            RootView().environmentObject(store)
                .task { store.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.stop() }
        }
        .defaultSize(width: 1440, height: 920)
        .windowStyle(.hiddenTitleBar)
        MenuBarExtra {
            LynxMenu().environmentObject(store)
        } label: {
            Image(nsImage: MenuBarBrandIcon.templateImage)
                .accessibilityLabel("Lynx")
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(after: .appInfo) {
                Divider()
                if case .readyToInstall(let staged) = store.updateState {
                    Button("立即重启并安装 v\(staged.release.version)…") {
                        _ = store.installStagedUpdateNow()
                    }
                    .disabled(store.preview)
                } else {
                    Button(updateMenuTitle) {
                        if !store.showingOnboarding {
                            store.page = .settings
                        }
                        store.openMainWindowAndActivate()
                        store.checkForAppUpdates(manual: true)
                    }
                    .disabled(store.preview || store.isUpdatingApp)
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    store.page = .settings
                    store.openMainWindowAndActivate()
                }
                .keyboardShortcut(",")
                .disabled(store.showingOnboarding)
            }

            CommandGroup(replacing: .newItem) {
                Button("添加股票…") {
                    store.requestAddStock()
                }
                .keyboardShortcut("n")
                .disabled(store.showingOnboarding)

                Divider()

                Button("打开本地数据目录") {
                    store.openDataDirectory()
                }
            }

            CommandGroup(after: .sidebar) {
                Button(store.sidebarVisible ? "隐藏边栏" : "显示边栏") {
                    withAnimation(.easeInOut(duration: 0.16)) { store.sidebarVisible.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(store.showingOnboarding)

                Divider()

                ForEach(Array(Page.primaryPages.enumerated()), id: \.element.id) { index, page in
                    Toggle(
                        page.rawValue,
                        isOn: Binding(
                            get: { (store.page ?? .options) == page },
                            set: { active in
                                guard active else { return }
                                store.page = page
                                store.openMainWindowAndActivate()
                            }
                        )
                    )
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .disabled(store.showingOnboarding)
                }

                Divider()

                ForEach(Array(Market.allCases.enumerated()), id: \.element.id) { index, market in
                    Toggle(
                        market.title,
                        isOn: Binding(
                            get: { store.market == market },
                            set: { active in
                                guard active else { return }
                                store.market = market
                            }
                        )
                    )
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                    .disabled(store.showingOnboarding)
                }

                Divider()

                Button(store.refreshing ? "刷新中…" : "立即刷新") {
                    store.refresh()
                }
                .keyboardShortcut("r")
                .disabled(store.refreshing || store.preview || store.showingOnboarding)

                Button("检查 OpenD 连接") {
                    store.checkConnection()
                }
                .disabled(!store.canCheckOpenDConnection || store.showingOnboarding)

                Divider()

                Menu("外观") {
                    Picker("外观", selection: store.preference(\.appearance)) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }

            CommandGroup(before: .windowList) {
                Button("显示主窗口") {
                    store.openMainWindowAndActivate()
                }
                .keyboardShortcut("0")
                Divider()
            }

            CommandGroup(replacing: .help) {
                Button("重新打开新手引导") {
                    store.openMainWindowAndActivate()
                    store.reopenOnboarding()
                }
                .disabled(store.showingOnboarding)

                Divider()

                if let installed = store.openDInstallation {
                    if installed.needsFutuGUIReinstall {
                        Button("重新安装图形版 OpenD") {
                            store.startOpenDInstall()
                        }
                        .disabled(!store.canStartFutuOpenDInstall)
                    } else if installed.isCLI {
                        Button("前往 moomoo OpenD 下载页 ↗") {
                            NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                        }
                        .disabled(store.preview)
                    } else {
                        Button("打开 Futu OpenD") {
                            store.launchOpenDApp()
                        }
                        .disabled(store.preview || !store.futuPluginEnabled)
                    }
                } else {
                    Button("前往 OpenD 下载页 ↗") {
                        NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                    }
                }

                Button("打开日志目录") {
                    store.openLogsDirectory()
                }

                Divider()

                Button("GitHub 主页与问题反馈 ↗") {
                    NSWorkspace.shared.open(AppStore.projectHomeURL)
                }
            }
        }
    }

    private var updateMenuTitle: String {
        switch store.updateState {
        case .checking: return "正在检查更新…"
        case .installing: return "正在安装更新…"
        case .available, .downloading: return "正在下载更新…"
        case .idle, .upToDate, .readyToInstall, .failed: return store.updateCheckLabel + "…"
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case options = "期权雷达", configuration = "监控配置", plugins = "数据源", extensions = "插件", ai = "AI 集成", settings = "设置"
    var id: Self { self }
    static let primaryPages: [Page] = [.options, .configuration, .plugins, .extensions, .ai]
}

struct SidebarPageIcon: View {
    let page: Page
    let color: Color

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 16
            let ox = (size.width - 16 * scale) / 2
            let oy = (size.height - 16 * scale) / 2
            let strokeStyle = StrokeStyle(lineWidth: 1.45 * scale, lineCap: .round, lineJoin: .round)
            let shading = GraphicsContext.Shading.color(color)

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * scale, y: oy + y * scale)
            }
            func circlePath(cx: CGFloat, cy: CGFloat, r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: ox + (cx - r) * scale, y: oy + (cy - r) * scale, width: r * 2 * scale, height: r * 2 * scale))
            }

            switch page {
            case .options:
                context.stroke(circlePath(cx: 8, cy: 8, r: 6.0), with: shading, style: strokeStyle)
                context.stroke(
                    circlePath(cx: 8, cy: 8, r: 3.1),
                    with: .color(color.opacity(0.52)),
                    style: StrokeStyle(lineWidth: 1.2 * scale, lineCap: .round, lineJoin: .round)
                )
                var sweep = Path()
                sweep.move(to: pt(8, 8))
                sweep.addLine(to: pt(12.2, 3.8))
                context.stroke(sweep, with: shading, style: strokeStyle)
                context.fill(circlePath(cx: 8, cy: 8, r: 1.25), with: shading)

            case .configuration:
                var tracks = Path()
                tracks.move(to: pt(2.2, 5.2)); tracks.addLine(to: pt(3.6, 5.2))
                tracks.move(to: pt(7.6, 5.2)); tracks.addLine(to: pt(13.8, 5.2))
                tracks.move(to: pt(2.2, 10.8)); tracks.addLine(to: pt(8.4, 10.8))
                tracks.move(to: pt(12.4, 10.8)); tracks.addLine(to: pt(13.8, 10.8))
                context.stroke(tracks, with: shading, style: strokeStyle)
                context.stroke(circlePath(cx: 5.6, cy: 5.2, r: 2.0), with: shading, style: strokeStyle)
                context.stroke(circlePath(cx: 10.4, cy: 10.8, r: 2.0), with: shading, style: strokeStyle)

            case .plugins:
                var pulse = Path()
                pulse.move(to: pt(2.0, 9.4))
                pulse.addLine(to: pt(4.6, 9.4))
                pulse.addLine(to: pt(6.5, 3.8))
                pulse.addLine(to: pt(9.2, 12.2))
                pulse.addLine(to: pt(11.1, 6.8))
                pulse.addLine(to: pt(12.6, 6.8))
                context.stroke(pulse, with: shading, style: strokeStyle)
                context.fill(circlePath(cx: 13.5, cy: 6.8, r: 1.25), with: shading)

            case .extensions:
                var plug = Path()
                plug.move(to: pt(5.5, 1.5)); plug.addLine(to: pt(5.5, 5))
                plug.move(to: pt(10.5, 1.5)); plug.addLine(to: pt(10.5, 5))
                plug.addRoundedRect(in: CGRect(x: ox + 3.5 * scale, y: oy + 5 * scale, width: 9 * scale, height: 7 * scale), cornerSize: CGSize(width: 2 * scale, height: 2 * scale))
                plug.move(to: pt(8, 12)); plug.addLine(to: pt(8, 14.5))
                context.stroke(plug, with: shading, style: strokeStyle)
            case .ai:
                let rect = CGRect(x: ox + 2.0 * scale, y: oy + 2.6 * scale, width: 12.0 * scale, height: 10.8 * scale)
                context.stroke(Path(roundedRect: rect, cornerRadius: 2.4 * scale), with: shading, style: strokeStyle)
                var prompt = Path()
                prompt.move(to: pt(5.2, 6.2))
                prompt.addLine(to: pt(7.4, 8.0))
                prompt.addLine(to: pt(5.2, 9.8))
                prompt.move(to: pt(8.8, 9.8))
                prompt.addLine(to: pt(11.2, 9.8))
                context.stroke(prompt, with: shading, style: strokeStyle)

            case .settings:
                var hex = Path()
                hex.move(to: pt(8, 1.9))
                hex.addLine(to: pt(13.1, 4.85))
                hex.addQuadCurve(to: pt(13.6, 5.75), control: pt(13.6, 5.15))
                hex.addLine(to: pt(13.6, 10.25))
                hex.addQuadCurve(to: pt(13.1, 11.15), control: pt(13.6, 10.85))
                hex.addLine(to: pt(8, 14.1))
                hex.addLine(to: pt(2.9, 11.15))
                hex.addQuadCurve(to: pt(2.4, 10.25), control: pt(2.4, 10.85))
                hex.addLine(to: pt(2.4, 5.75))
                hex.addQuadCurve(to: pt(2.9, 4.85), control: pt(2.4, 5.15))
                hex.closeSubpath()
                context.stroke(hex, with: shading, style: strokeStyle)
                context.stroke(circlePath(cx: 8, cy: 8, r: 2.1), with: shading, style: strokeStyle)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

enum Theme {
    static let canvas = adaptive(light: 0xF5F5F7, dark: 0x1B1C1E)
    static let glacierSky = adaptive(light: 0xFCFDFF, dark: 0x191C21)
    static let glacierFog = adaptive(light: 0xE8F1F9, dark: 0x192D44)
    static let glacierIce = adaptive(light: 0x659DD1, dark: 0x5084B9)
    static let onboardingSecondary = adaptive(light: 0x616875, dark: 0xB3BAC4)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x242528)
    static let sidebar = adaptive(light: 0xF2F2F4, dark: 0x1F2023)
    static let border = adaptiveAlpha(light: (0x000000, 0.09), dark: (0xFFFFFF, 0.10))
    static let divider = adaptiveAlpha(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.08))
    static let controlBorder = adaptiveAlpha(light: (0x000000, 0.14), dark: (0xFFFFFF, 0.15))
    static let inputBackground = adaptiveAlpha(light: (0xFAFAFB, 1.0), dark: (0x1B1C1F, 1.0))
    static let segmentTrack = adaptiveAlpha(light: (0x000000, 0.055), dark: (0xFFFFFF, 0.07))
    static let segmentActive = adaptive(light: 0xFFFFFF, dark: 0x323438)
    static let accent = adaptive(light: 0x0067D9, dark: 0x5EA3FF)
    static let accentProminent = adaptive(light: 0x0067D9, dark: 0x176ED6)
    static let subtle = adaptive(light: 0xF8F8FA, dark: 0x2B2C30)
    static let success = adaptive(light: 0x1E7A4C, dark: 0x62D496)
    static let successBackground = adaptiveAlpha(light: (0x1E7A4C, 0.09), dark: (0x62D496, 0.13))
    static let warning = adaptive(light: 0x925800, dark: 0xE8BA63)
    static let warningBackground = adaptiveAlpha(light: (0xC47D00, 0.10), dark: (0xE8BA63, 0.13))
    static let error = adaptive(light: 0xB42332, dark: 0xF78C96)
    static let errorBackground = adaptiveAlpha(light: (0xB42332, 0.09), dark: (0xF78C96, 0.13))
    static let selectionInk = adaptive(light: 0x0057BA, dark: 0x8AC0FF)
    static let selection = adaptiveAlpha(light: (0x0067D9, 0.09), dark: (0x5EA3FF, 0.16))
    static let selectionBorder = adaptiveAlpha(light: (0x0067D9, 0.16), dark: (0x5EA3FF, 0.24))
    static let sidebarSelection = adaptiveAlpha(light: (0x000000, 0.065), dark: (0xFFFFFF, 0.10))
    static let hoverFill = adaptiveAlpha(light: (0x000000, 0.04), dark: (0xFFFFFF, 0.055))
    static let sidebarDivider = adaptiveAlpha(light: (0x000000, 0.08), dark: (0xFFFFFF, 0.08))
    static let inactiveSelection = adaptiveAlpha(light: (0x000000, 0.045), dark: (0xFFFFFF, 0.065))
    // Refined sculpted macOS capsule button surfaces (visually distinct from 7pt rectangular inputs).
    static let buttonSecondaryTop = adaptive(light: 0xFFFFFF, dark: 0x36383F)
    static let buttonSecondaryBottom = adaptive(light: 0xF5F6F9, dark: 0x2A2C31)
    static let buttonSecondaryHoverTop = adaptive(light: 0xFFFFFF, dark: 0x40434B)
    static let buttonSecondaryHoverBottom = adaptive(light: 0xEEF0F5, dark: 0x31333A)
    static let buttonSecondaryPressedTop = adaptive(light: 0xEAECEF, dark: 0x24262A)
    static let buttonSecondaryPressedBottom = adaptive(light: 0xF2F3F6, dark: 0x2C2E34)
    static let buttonSecondaryDisabled = adaptive(light: 0xECEEF1, dark: 0x222326)
    static let buttonSecondaryBorder = adaptiveAlpha(light: (0x141923, 0.16), dark: (0xFFFFFF, 0.14))
    static let buttonSecondaryBorderHover = adaptiveAlpha(light: (0x141923, 0.24), dark: (0xFFFFFF, 0.20))
    static let buttonSecondaryBorderPressed = adaptiveAlpha(light: (0x141923, 0.26), dark: (0xFFFFFF, 0.16))
    static let buttonPrimaryTop = adaptive(light: 0x0E75E8, dark: 0x247EE8)
    static let buttonPrimaryBottom = adaptive(light: 0x0061CE, dark: 0x1567CC)
    static let buttonPrimaryHoverTop = adaptive(light: 0x167DF0, dark: 0x2F88F0)
    static let buttonPrimaryHoverBottom = adaptive(light: 0x0058BF, dark: 0x1B71D6)
    static let buttonPrimaryPressedTop = adaptive(light: 0x0053B5, dark: 0x125EB8)
    static let buttonPrimaryPressedBottom = adaptive(light: 0x005DC7, dark: 0x1769C9)
    static let buttonPrimaryBorder = adaptiveAlpha(light: (0x00387A, 0.22), dark: (0xFFFFFF, 0.16))
    // Lightweight ghost dropdown surfaces (airy normal tint, clear hover lift, zero shadow).
    static let ghostDropdownFill = adaptiveAlpha(light: (0x000000, 0.035), dark: (0xFFFFFF, 0.055))
    static let ghostDropdownHoverFill = adaptiveAlpha(light: (0x000000, 0.065), dark: (0xFFFFFF, 0.095))
    static let ghostDropdownBorder = adaptiveAlpha(light: (0x141923, 0.06), dark: (0xFFFFFF, 0.08))
    static let ghostDropdownHoverBorder = adaptiveAlpha(light: (0x141923, 0.13), dark: (0xFFFFFF, 0.16))
    static let inset: CGFloat = 20
    static let pageInset: CGFloat = 30
    static let gap: CGFloat = 24
    static let sectionTitleGap: CGFloat = 10
    static let cardRadius: CGFloat = 10
    static let contentMaxWidth: CGFloat = 1600
    static let elevation: ElevationProfile = .lynxDefault
    static let ink = adaptive(light: 0x18191C, dark: 0xF2F3F5)

    // Whole-point typography scale aligned with macOS HIG (Body = 13pt, Emphasized = Semibold).
    enum Typography {
        static let brandDisplay = Font.system(size: 46, weight: .semibold)
        static let stepTitle = Font.system(size: 26, weight: .semibold)
        static let sheetTitle = Font.system(size: 17, weight: .semibold)
        static let cardHeroTitle = Font.system(size: 16, weight: .semibold)
        static let metricHero = Font.system(size: 15, weight: .semibold)

        static func title(_ weight: Font.Weight = .semibold) -> Font { .system(size: 14, weight: weight) }
        static func body(_ weight: Font.Weight = .regular) -> Font { .system(size: 13, weight: weight) }
        static func secondary(_ weight: Font.Weight = .regular) -> Font { .system(size: 12, weight: weight) }
        static func micro(_ weight: Font.Weight = .regular) -> Font { .system(size: 11, weight: weight) }
        static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
            .system(size: size, weight: weight, design: .monospaced)
        }
        static let disclosureChevron = Font.system(size: 10, weight: .semibold)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        adaptiveAlpha(light: (light, 1), dark: (dark, 1))
    }

    private static func adaptiveAlpha(light: (UInt32, Double), dark: (UInt32, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return NSColor(
                srgbRed: Double((hex >> 16) & 255) / 255,
                green: Double((hex >> 8) & 255) / 255,
                blue: Double(hex & 255) / 255,
                alpha: alpha
            )
        })
    }
}

struct CanvasBackground: View {
    var body: some View {
        Theme.canvas
    }
}

struct Card<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .clipShape(shape)
            .background {
                shape
                    .fill(Theme.panel)
                    .lynxElevation(.card)
            }
            .lynxTopRimHighlight(.card, in: shape)
            .overlay(
                shape
                    .strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Theme.border, lineWidth: 1)
            )
    }
}

struct LynxStatusBadge: View {
    let text: String
    let color: Color
    var busy = false
    var compact = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let highContrast = contrast == .increased
        let dark = scheme == .dark
        let shape = Capsule(style: .circular)
        HStack(spacing: 5) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(text)
                .font(compact ? Theme.Typography.micro(.medium) : Theme.Typography.secondary(.medium))
                .foregroundStyle(highContrast ? Theme.ink : (color == Theme.success ? Color.secondary : color))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 7 : 9)
        .frame(minHeight: compact ? 21 : 24)
        .background(shape.fill(color.opacity(dark ? 0.13 : 0.075)))
        .overlay(shape.strokeBorder(
            highContrast ? Color.primary.opacity(0.55) : color.opacity(dark ? 0.24 : 0.16),
            lineWidth: highContrast ? 1 : 0.5
        ))
    }
}

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.Typography.body(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct RowDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Color.primary.opacity(0.45) : Theme.divider)
            .frame(height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct StrategyHeader<Trailing: View>: View {
    let strategy: Strategy
    let market: Market
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(strategy.rawValue)
                    .font(Theme.Typography.cardHeroTitle)
                    .foregroundStyle(Theme.ink)
                Text("\(strategy.title) · \(market.currency)")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            trailing
        }
        .padding(.horizontal, Theme.inset)
        .frame(minHeight: 56)
    }
}

struct LynxButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case secondary
    }

    let variant: Variant

    func makeBody(configuration: Configuration) -> some View {
        LynxButtonBody(variant: variant, configuration: configuration)
    }
}

private struct LynxButtonBody: View {
    let variant: LynxButtonStyle.Variant
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState<Bool> private var hovered = false

    private var metrics: (minHeight: CGFloat, horizontalPadding: CGFloat, font: Font) {
        switch controlSize {
        case .large:
            return (36, 20, Theme.Typography.body(.semibold))
        case .small:
            return (24, 11, Theme.Typography.secondary(.medium))
        case .mini:
            return (20, 9, Theme.Typography.micro(.medium))
        default:
            return (28, 14, Theme.Typography.body(.medium))
        }
    }

    private var fillGradient: LinearGradient {
        switch variant {
        case .primary:
            if !isEnabled {
                let muted = Theme.accentProminent.opacity(0.45)
                return LinearGradient(colors: [muted, muted], startPoint: .top, endPoint: .bottom)
            }
            if configuration.isPressed {
                return LinearGradient(colors: [Theme.buttonPrimaryPressedTop, Theme.buttonPrimaryPressedBottom], startPoint: .top, endPoint: .bottom)
            }
            if hovered {
                return LinearGradient(colors: [Theme.buttonPrimaryHoverTop, Theme.buttonPrimaryHoverBottom], startPoint: .top, endPoint: .bottom)
            }
            return LinearGradient(colors: [Theme.buttonPrimaryTop, Theme.buttonPrimaryBottom], startPoint: .top, endPoint: .bottom)
        case .secondary:
            if !isEnabled {
                return LinearGradient(colors: [Theme.buttonSecondaryDisabled, Theme.buttonSecondaryDisabled], startPoint: .top, endPoint: .bottom)
            }
            if configuration.isPressed {
                return LinearGradient(colors: [Theme.buttonSecondaryPressedTop, Theme.buttonSecondaryPressedBottom], startPoint: .top, endPoint: .bottom)
            }
            if hovered {
                return LinearGradient(colors: [Theme.buttonSecondaryHoverTop, Theme.buttonSecondaryHoverBottom], startPoint: .top, endPoint: .bottom)
            }
            return LinearGradient(colors: [Theme.buttonSecondaryTop, Theme.buttonSecondaryBottom], startPoint: .top, endPoint: .bottom)
        }
    }

    private var borderWidth: CGFloat {
        contrast == .increased ? 1.0 : 0.5
    }

    private var borderColor: Color {
        if contrast == .increased {
            if !isEnabled { return Theme.divider }
            return variant == .primary ? Color.white.opacity(0.6) : Color.primary.opacity(0.55)
        }
        switch variant {
        case .primary:
            return isEnabled ? Theme.buttonPrimaryBorder : .clear
        case .secondary:
            if !isEnabled { return Theme.divider }
            if configuration.isPressed { return Theme.buttonSecondaryBorderPressed }
            if hovered { return Theme.buttonSecondaryBorderHover }
            return Theme.buttonSecondaryBorder
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary:
            return isEnabled ? .white : Color.white.opacity(0.72)
        case .secondary:
            return isEnabled ? Theme.ink : Theme.ink.opacity(0.38)
        }
    }

    private var shadowIntensity: Double {
        guard isEnabled else { return 0 }
        if configuration.isPressed { return 0.25 }
        if variant == .secondary { return hovered ? 1.0 : 0.78 }
        return 1.0
    }

    var body: some View {
        let m = metrics
        let shape = Capsule(style: .circular)
        configuration.label
            .font(m.font)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, m.horizontalPadding)
            .frame(minHeight: m.minHeight)
            .background {
                shape
                    .fill(fillGradient)
                    .lynxElevation(.control, intensity: shadowIntensity)
            }
            .overlay {
                // Subtle overhead specular bevel along the upper rim of the capsule.
                if isEnabled && !configuration.isPressed && contrast != .increased {
                    let topOpacity: Double = {
                        switch variant {
                        case .primary: return colorScheme == .dark ? 0.20 : 0.24
                        case .secondary: return colorScheme == .dark ? 0.14 : 0.75
                        }
                    }()
                    shape
                        .strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(topOpacity), location: 0.0),
                                    .init(color: Color.white.opacity(topOpacity * 0.2), location: 0.28),
                                    .init(color: .clear, location: 0.55)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.10), value: hovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == LynxButtonStyle {
    static var lynxPrimary: LynxButtonStyle { LynxButtonStyle(variant: .primary) }
    static var lynxSecondary: LynxButtonStyle { LynxButtonStyle(variant: .secondary) }
}

struct HoverTextButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 6
    var verticalPadding: CGFloat = 3
    var highlightsIcon = false
    var cardRadius: CGFloat? = nil
    @Environment(\.isEnabled) private var isEnabled
    @ViewState<Bool> private var hovered = false

    static var icon: Self {
        Self(horizontalPadding: 0, verticalPadding: 0, highlightsIcon: true)
    }

    func makeBody(configuration: Configuration) -> some View {
        let active = isEnabled && (hovered || configuration.isPressed)
        let shape = RoundedRectangle(cornerRadius: cardRadius ?? 6, style: .continuous)
        Group {
            if highlightsIcon {
                configuration.label.foregroundStyle(active ? Theme.ink : Color.secondary)
            } else {
                configuration.label
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(shape.fill(active && cardRadius == nil ? Theme.hoverFill : .clear))
        .overlay {
            if active && cardRadius != nil {
                shape.fill(Theme.hoverFill).allowsHitTesting(false)
            }
        }
        .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.78 : 1))
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
}

struct HoverDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(Theme.Typography.disclosureChevron)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverTextButtonStyle.icon)
            .accessibilityValue(configuration.isExpanded ? "已展开" : "已收起")
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

private struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let clampedWidth: CGFloat?
        if let maxWidth {
            clampedWidth = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        } else {
            clampedWidth = proposal.width
        }
        let size = subview.sizeThatFits(ProposedViewSize(width: clampedWidth, height: proposal.height))
        if let maxWidth {
            return CGSize(width: min(size.width, maxWidth), height: size.height)
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

struct LynxDropdownOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct RaisedControlSurface: View {
    let radius: CGFloat
    let selected: Bool
    var hovered = false
    var strongSelection = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let highContrast = contrast == .increased
        let top = hovered ? Theme.buttonSecondaryHoverTop : Theme.buttonSecondaryTop
        let bottom = hovered ? Theme.buttonSecondaryHoverBottom : Theme.buttonSecondaryBottom
        let edge = hovered ? Theme.buttonSecondaryBorderHover : Theme.buttonSecondaryBorder
        let selectedEdge = strongSelection ? Theme.accent : Theme.selectionBorder
        shape.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                if selected { shape.fill(Theme.selection) }
            }
            .lynxElevation(.control, intensity: isEnabled ? (hovered ? 0.95 : 0.6) : 0)
            .lynxTopRimHighlight(.control, in: shape)
            .overlay(shape.strokeBorder(
                highContrast ? (selected ? Theme.accent : Color.primary.opacity(0.55)) : (selected ? selectedEdge : edge),
                lineWidth: selected && strongSelection ? 1.5 : (highContrast ? 1 : 0.5)
            ))
            .allowsHitTesting(false)
    }
}

struct LynxDropdown<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [LynxDropdownOption<Value>]
    var placeholderValue: Value? = nil
    var fixedWidth: CGFloat? = nil
    var maxWidth: CGFloat? = nil
    var compact: Bool = false
    var accentActive: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState<Bool> private var hovered = false

    private var selectedLabel: String {
        options.first(where: { $0.value == selection })?.label ?? ""
    }

    private var isPlaceholder: Bool {
        placeholderValue.map { $0 == selection } ?? false
    }

    private var resolvedFixedWidth: CGFloat? {
        fixedWidth.map { width in
            maxWidth.map { min(width, $0) } ?? width
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 6 : 7, style: .continuous)
        let fillColor: Color = {
            if accentActive && isEnabled {
                return hovered ? Theme.selection.opacity(1.35) : Theme.selection
            }
            return isEnabled && hovered ? Theme.ghostDropdownHoverFill : Theme.ghostDropdownFill
        }()
        let borderColor: Color = {
            if contrast == .increased {
                return isEnabled ? Color.primary.opacity(0.5) : Theme.divider
            }
            if accentActive && isEnabled {
                return hovered ? Theme.accent.opacity(0.32) : .clear
            }
            return isEnabled && hovered ? Theme.ghostDropdownHoverBorder : Theme.ghostDropdownBorder
        }()
        let labelColor: Color = {
            if accentActive && isEnabled { return Theme.accent }
            if isPlaceholder { return .secondary }
            return compact ? .secondary : Theme.ink
        }()
        let chevronColor: Color = {
            if accentActive && isEnabled { return Theme.accent }
            return isEnabled && hovered ? Theme.ink : .secondary
        }()

        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            MaxWidthLayout(maxWidth: resolvedFixedWidth == nil ? maxWidth : nil) {
                HStack(spacing: compact ? 5 : 8) {
                    Text(selectedLabel)
                        .font(compact
                              ? Theme.Typography.secondary(accentActive ? .medium : .regular)
                              : Theme.Typography.body(isPlaceholder ? .regular : .medium))
                        .monospacedDigit()
                        .foregroundStyle(labelColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if resolvedFixedWidth != nil {
                        Spacer(minLength: 4)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: compact ? 9 : 10, weight: .semibold))
                        .foregroundStyle(chevronColor)
                }
                .padding(.leading, compact ? 9 : 10)
                .padding(.trailing, compact ? 7 : 8)
                .frame(minHeight: compact ? 26 : 28)
                .frame(width: resolvedFixedWidth, alignment: .leading)
            }
            .background {
                if compact && isEnabled {
                    RaisedControlSurface(radius: 6, selected: accentActive, hovered: hovered)
                } else {
                    shape.fill(fillColor)
                        .overlay(shape.strokeBorder(borderColor, lineWidth: contrast == .increased ? 1.0 : 0.75))
                }
            }
            .contentShape(shape)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.10), value: hovered)
        .accessibilityLabel(title)
        .accessibilityValue(selectedLabel)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(Theme.Typography.title(.medium)).foregroundStyle(Theme.ink)
            Text(detail).font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                .lineSpacing(3)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity).padding(24)
    }
}

// Crisp V3 geometric Lynx emblem for the macOS menu bar (template image adapts to light/dark menu bars).
@MainActor enum MenuBarBrandIcon {
    static let templateImage: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let bounds = CGRect(x: rect.midX - 7.8, y: rect.midY - 7.8, width: 15.6, height: 15.6)
            let path = CGMutablePath()
            for facet in LynxBrandGeometry.Facet.allCases {
                path.addPath(LynxBrandGeometry.path(for: facet, in: bounds).cgPath)
            }
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

// Native macOS behind-window sidebar vibrancy matching App Store / Finder.
private struct SidebarVibrancyBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
    }
}

// AppKit-backed titlebar button that opts out of window-background dragging so clicks always fire.
private struct SidebarToggleNSButton: NSViewRepresentable {
    let helpText: String
    let accessibilityTitle: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }
    func makeNSView(context: Context) -> NonDraggableButton {
        let button = NonDraggableButton()
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: accessibilityTitle)?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .regular))
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.target = context.coordinator
        button.action = #selector(Coordinator.clicked)
        button.toolTip = helpText
        button.setAccessibilityLabel(accessibilityTitle)
        button.focusRingType = .none
        return button
    }
    func updateNSView(_ button: NonDraggableButton, context: Context) {
        context.coordinator.action = action
        button.toolTip = helpText
        button.setAccessibilityLabel(accessibilityTitle)
    }

    final class NonDraggableButton: NSButton {
        private var tracking: NSTrackingArea?
        private var hovering = false { didSet { updateHover() } }
        override var mouseDownCanMoveWindow: Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }

        private func updateHover() {
            wantsLayer = true
            layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
            contentTintColor = hovering ? .labelColor : .secondaryLabelColor
        }
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func clicked() { action() }
    }
}

private struct ScrollOffsetPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

enum MainWindowMetrics {
    static let minOuterSize = NSSize(width: 1180, height: 720)
    static let toolbarHeight: CGFloat = 52
    // RootView ignores the top safe area for its background, while SwiftUI sizes the frame
    // inside the 52pt unified titlebar safe area (668 + 52 == 720 outer frame height).
    static let minSafeAreaHeight: CGFloat = 668
    static let sidebarToggleWidth: CGFloat = 26
    static let sidebarToggleExpandedLeading: CGFloat = 180
    // Leave comfortable breathing room (~18–20pt) right of the green traffic light when the sidebar is collapsed.
    static let sidebarToggleCollapsedLeading: CGFloat = 94
    static let collapsedTitleLeading: CGFloat = 130
}

// Configures the native unified macOS titlebar (52pt) so traffic lights align cleanly at y = 26pt alongside page controls.
struct WindowChromeConfigurator: NSViewRepresentable {
    @EnvironmentObject private var store: AppStore
    func makeNSView(context: Context) -> ChromeProbe {
        let view = ChromeProbe()
        view.store = store
        return view
    }
    func updateNSView(_ view: ChromeProbe, context: Context) { view.configureWindow() }

    @MainActor
    static func apply(to window: NSWindow) {
        let toolbar = window.toolbar ?? NSToolbar(identifier: "LynxChromeToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.showsBaselineSeparator = false
        if window.toolbar !== toolbar {
            window.toolbar = toolbar
        }
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.contentMinSize = MainWindowMetrics.minOuterSize
    }

    final class ChromeProbe: NSView {
        private static let configuredWindows = NSHashTable<NSWindow>.weakObjects()
        weak var store: AppStore?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
            configureWindow()
        }
        @objc private func windowWillClose(_ notification: Notification) {
            Task { @MainActor [weak store] in store?.mainWindowDidClose() }
        }
        func configureWindow() {
            guard let window else { return }
            let firstTime = !Self.configuredWindows.contains(window)
            if firstTime {
                Self.configuredWindows.add(window)
            }
            WindowChromeConfigurator.apply(to: window)
            if firstTime {
                DispatchQueue.main.async { [weak window] in
                    window?.makeFirstResponder(nil)
                }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedPage: Page?
    @ViewState<Page?> private var hoveredPage = nil
    @ViewState<CGFloat> private var scrollOffset: CGFloat = 0

    private var sidebarStatusColor: Color {
        switch store.openDStatusDisplay.tone {
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.error
        case .accent: return Theme.accent
        case .neutral: return .secondary
        }
    }

    private var sidebarStatusText: String {
        store.openDStatusDisplay.text
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if store.showingOnboarding {
                OnboardingView()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            } else {
            HStack(spacing: 0) {
                if store.sidebarVisible {
                    VStack(alignment: .leading, spacing: 0) {
                        // Unified 52pt titlebar zone matching macOS unified chrome (traffic lights + pinned toggle).
                        Color.clear.frame(height: MainWindowMetrics.toolbarHeight)

                        VStack(spacing: 4) {
                            ForEach(Page.primaryPages) { item in
                                navigationButton(item)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 20)

                        Spacer()

                        Rectangle()
                            .fill(Theme.divider)
                            .frame(height: 1)

                        VStack(spacing: 2) {
                            navigationButton(.settings)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 10)

                        HStack(alignment: .center, spacing: 8) {
                            Circle()
                                .fill(sidebarStatusColor)
                                .frame(width: 6, height: 6)
                                .frame(width: 16, alignment: .center)
                                .accessibilityHidden(true)
                            Text(sidebarStatusText)
                                .font(Theme.Typography.micro())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .help(sidebarStatusText)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 14)
                    }
                    .frame(width: 216)
                    .frame(maxHeight: .infinity)
                    .background {
                        if reduceTransparency {
                            Theme.sidebar
                        } else {
                            SidebarVibrancyBackground()
                        }
                    }
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(contrast == .increased ? Color.primary.opacity(0.45) : Theme.sidebarDivider)
                            .frame(width: 1)
                    }
                    .onMoveCommand { direction in
                        let pages = Page.allCases
                        let index = pages.firstIndex(of: store.page ?? .options) ?? 0
                        if direction == .down { store.page = pages[min(index + 1, pages.count - 1)] }
                        if direction == .up { store.page = pages[max(index - 1, 0)] }
                        if direction == .up || direction == .down { focusedPage = store.page }
                    }
                }

                let activePage = store.page ?? .options
                let scrollEdgeProgress = Double(min(1, max(0, (-scrollOffset) / 14)))
                VStack(spacing: 0) {
                    // Fixed 52pt title bar (physically separated from ScrollView across all 5 pages).
                    HStack(alignment: .center, spacing: 14) {
                        if !store.sidebarVisible {
                            Rectangle()
                                .fill(Theme.divider)
                                .frame(width: 1, height: 14)
                        }
                        Text(activePage.rawValue)
                            .font(Theme.Typography.cardHeroTitle)
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)

                        Spacer(minLength: 16)
                    }
                    .padding(.leading, store.sidebarVisible ? Theme.pageInset : MainWindowMetrics.collapsedTitleLeading)
                    .padding(.trailing, Theme.pageInset)
                    .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, minHeight: MainWindowMetrics.toolbarHeight, maxHeight: MainWindowMetrics.toolbarHeight)
                    .background(Theme.canvas)

                    // Persistent 1pt hairline divider matched to sidebarDivider (+ subtle 1pt edge anchor).
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(contrast == .increased ? Color.primary.opacity(0.45) : Theme.divider)
                            .frame(height: 1)
                        if contrast != .increased {
                            Rectangle()
                                .fill(colorScheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.60))
                                .frame(height: 1)
                        }
                    }

                    // Independent scroll region clipped strictly below the title bar & divider.
                    ZStack(alignment: .top) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: ScrollOffsetPreferenceKey.self,
                                        value: proxy.frame(in: .named("LynxContentScroll")).minY
                                    )
                                }
                                .frame(height: 0)

                                VStack(alignment: .leading, spacing: Theme.gap) {
                                    if let error = store.storageError ?? store.historyError {
                                        Label(error, systemImage: "exclamationmark.triangle")
                                            .font(Theme.Typography.secondary())
                                            .foregroundStyle(Theme.warning)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }

                                    if activePage == .options || activePage == .configuration {
                                        HStack(alignment: .center, spacing: 14) {
                                            MarketPicker()
                                            Spacer(minLength: 16)
                                            switch activePage {
                                            case .options:
                                                OptionsToolbarControls()
                                            case .configuration:
                                                Button("添加股票") {
                                                    store.requestAddStock()
                                                }
                                                .buttonStyle(.lynxPrimary)
                                                .controlSize(.regular)
                                                .help("添加关注股票（⌘N）")
                                            case .plugins, .extensions, .ai, .settings:
                                                EmptyView()
                                            }
                                        }
                                    }

                                    switch activePage {
                                    case .options: OptionsPage()
                                    case .configuration: ConfigurationPage()
                                    case .plugins: PluginsPage()
                                    case .extensions: ExtensionsPage()
                                    case .ai: AIPage()
                                    case .settings: SettingsPage()
                                    }
                                }
                                .padding(.horizontal, Theme.pageInset)
                                .padding(.top, 22)
                                .padding(.bottom, 32)
                                .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .coordinateSpace(name: "LynxContentScroll")
                        .onPreferenceChange(ScrollOffsetPreferenceKey.self) { value in
                            scrollOffset = value
                        }
                        .onChange(of: store.page) { _, _ in
                            scrollOffset = 0
                        }

                        if scrollEdgeProgress > 0.01 {
                            // Downward-only multi-layer sticky chrome shadow strictly below the divider.
                            Color.clear
                                .frame(height: 36)
                                .overlay(alignment: .top) {
                                    Rectangle()
                                        .fill(Theme.panel)
                                        .frame(height: 8)
                                        .offset(y: -8)
                                        .lynxElevation(.stickyChrome, intensity: scrollEdgeProgress)
                                }
                                .clipped()
                                .allowsHitTesting(false)
                        }

                        if activePage == .options, let inspected = store.inspectedOption {
                            ZStack(alignment: .trailing) {
                                Color.black.opacity(colorScheme == .dark ? 0.24 : 0.08)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                            store.inspectedOption = nil
                                        }
                                    }
                                    .transition(.opacity)

                                OptionInspectorDrawer(
                                    row: inspected,
                                    checkAccountCoverage: store.checkAccountCoverage,
                                    onClose: {
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                            store.inspectedOption = nil
                                        }
                                    },
                                    onCopyContract: { code in
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(code, forType: .string)
                                        store.showToast("已复制合约代码 \(code)")
                                    },
                                    onGoToConfig: {
                                        store.inspectedOption = nil
                                        store.page = .configuration
                                    }
                                )
                                .background {
                                    Rectangle()
                                        .fill(Theme.panel)
                                        .lynxElevation(.floating)
                                }
                                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.inspectedOption?.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CanvasBackground())
                .overlay(alignment: .top) {
                    if let toast = store.toastMessage {
                        let toastShape = Capsule(style: .continuous)
                        HStack(spacing: 8) {
                            Image(systemName: toastSymbol(for: store.toastTone))
                                .font(Theme.Typography.body(.medium))
                                .foregroundStyle(toastColor(for: store.toastTone))
                            Text(toast)
                                .font(Theme.Typography.body(.medium))
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background {
                            toastShape
                                .fill(Theme.panel)
                                .lynxElevation(.floating)
                                .lynxTopRimHighlight(.floating, in: toastShape)
                                .overlay(toastShape.strokeBorder(Theme.border, lineWidth: 1))
                        }
                        .padding(.top, MainWindowMetrics.toolbarHeight + 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: store.toastMessage)
            }

            // Sidebar toggle right-aligned in the 216pt sidebar (x = 180pt, flush with the 206pt nav-pill right edge) when expanded,
            // sliding smoothly back beside the green traffic light (x = 94pt) with comfortable clearance when collapsed.
            if !store.showingOnboarding {
            SidebarToggleNSButton(
                helpText: store.sidebarVisible ? "隐藏边栏（⌥⌘S）" : "显示边栏（⌥⌘S）",
                accessibilityTitle: store.sidebarVisible ? "隐藏边栏" : "显示边栏"
            ) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { store.sidebarVisible.toggle() }
            }
            .frame(width: MainWindowMetrics.sidebarToggleWidth, height: MainWindowMetrics.sidebarToggleWidth)
            .frame(height: MainWindowMetrics.toolbarHeight, alignment: .center)
            .padding(.leading, store.sidebarVisible ? MainWindowMetrics.sidebarToggleExpandedLeading : MainWindowMetrics.sidebarToggleCollapsedLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: store.sidebarVisible)
            }

            }
        }
        .animation(.easeOut(duration: 0.24), value: store.showingOnboarding)
        .background(WindowChromeConfigurator())
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(store.preferences.appearance.colorScheme)
        .environment(\.lynxElevationProfile, Theme.elevation)
        .onAppear {
            let reopen = { openWindow(id: "main") }
            store.openMainWindow = reopen
            LynxDelegate.openMainWindow = reopen
            LynxDelegate.onTerminate = { store.stop() }
            store.applyAppearance()
        }
        .onChange(of: store.preferences.appearance) { _, newValue in
            store.applyAppearance(newValue)
        }
        .font(Theme.Typography.body()).foregroundStyle(Theme.ink)
        .frame(
            minWidth: MainWindowMetrics.minOuterSize.width,
            minHeight: MainWindowMetrics.minSafeAreaHeight
        )
    }

    private func toastSymbol(for tone: FeedbackTone) -> String {
        switch tone {
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.circle"
        }
    }

    private func toastColor(for tone: FeedbackTone) -> Color {
        switch tone {
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.error
        }
    }

    private func navigationButton(_ page: Page) -> some View {
        let isSelected = store.page == page
        let isHovered = hoveredPage == page
        return Button {
            store.page = page
            focusedPage = page
        } label: {
            HStack(spacing: 8) {
                SidebarPageIcon(
                    page: page,
                    color: isSelected && controlActiveState != .inactive ? Theme.accent : Color.secondary
                )
                Text(page.rawValue)
                    .font(Theme.Typography.body(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected || isHovered ? Theme.ink : .secondary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(
                isSelected
                    ? (controlActiveState == .inactive ? Theme.inactiveSelection : Theme.sidebarSelection)
                    : (isHovered ? Theme.hoverFill : .clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredPage = page
            } else if hoveredPage == page {
                hoveredPage = nil
            }
        }
        .focused($focusedPage, equals: page)
        .focusEffectDisabled()
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct MarketPicker: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        MarketSegmentedControl(
            selection: $store.market,
            size: .regular,
            showShortcutTooltips: true,
            accessibilityLabelText: "市场"
        )
    }
}

private struct MarketSegmentedControl: View {
    enum Size {
        case regular
        case compact

        var trackHeight: CGFloat {
            switch self {
            case .regular: return 28
            case .compact: return 26
            }
        }

        var thumbMinHeight: CGFloat {
            switch self {
            case .regular: return 24
            case .compact: return 22
            }
        }

        var segmentMinWidth: CGFloat {
            switch self {
            case .regular: return 62
            case .compact: return 48
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: return 14
            case .compact: return 10
            }
        }

        func font(selected: Bool) -> Font {
            switch self {
            case .regular: return Theme.Typography.body(selected ? .semibold : .medium)
            case .compact: return Theme.Typography.secondary(selected ? .semibold : .medium)
            }
        }
    }

    @Binding var selection: Market
    let size: Size
    let showShortcutTooltips: Bool
    let accessibilityLabelText: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumbNamespace
    @ViewState<Market?> private var hoveredMarket = nil

    private var isInactive: Bool {
        size == .regular && controlActiveState == .inactive
    }

    private var switchAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)
    }

    var body: some View {
        let trackShape = Capsule(style: .circular)
        let thumbShape = Capsule(style: .circular)

        HStack(spacing: 2) {
            ForEach(Array(Market.allCases.enumerated()), id: \.element.id) { index, market in
                segmentButton(market: market, index: index, thumbShape: thumbShape)
            }
        }
        .padding(2)
        .frame(height: size.trackHeight)
        .background(Theme.segmentTrack, in: trackShape)
        .overlay(
            trackShape.strokeBorder(
                contrast == .increased ? Color.primary.opacity(0.45) : Theme.divider.opacity(0.65),
                lineWidth: contrast == .increased ? 1.0 : 0.5
            )
        )
        .animation(switchAnimation, value: selection)
        .animation(.easeOut(duration: 0.10), value: hoveredMarket)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabelText)
    }

    @ViewBuilder
    private func segmentButton(market: Market, index: Int, thumbShape: Capsule) -> some View {
        let selected = selection == market
        let hovered = hoveredMarket == market
        let button = Button {
            withAnimation(switchAnimation) {
                selection = market
            }
        } label: {
            Text(market.title)
                .font(size.font(selected: selected))
                .foregroundStyle(selected || hovered ? Theme.ink : .secondary)
                .padding(.horizontal, size.horizontalPadding)
                .frame(minWidth: size.segmentMinWidth, minHeight: size.thumbMinHeight)
                .background {
                    if selected {
                        thumbShape
                            .fill(LinearGradient(
                                colors: isInactive ? [Theme.inactiveSelection] : [Theme.segmentActive, Theme.buttonSecondaryBottom],
                                startPoint: .top, endPoint: .bottom
                            ))
                            .lynxElevation(.control, intensity: isInactive ? 0.35 : 0.85)
                            .overlay {
                                if !isInactive && contrast != .increased {
                                    let topOpacity: Double = colorScheme == .dark ? 0.14 : 0.85
                                    thumbShape
                                        .strokeBorder(
                                            LinearGradient(
                                                stops: [
                                                    .init(color: Color.white.opacity(topOpacity), location: 0.0),
                                                    .init(color: Color.white.opacity(topOpacity * 0.2), location: 0.30),
                                                    .init(color: .clear, location: 0.60)
                                                ],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 0.75
                                        )
                                        .allowsHitTesting(false)
                                }
                            }
                            .overlay(
                                thumbShape.strokeBorder(
                                    contrast == .increased ? Color.primary.opacity(0.55) : Theme.buttonSecondaryBorder,
                                    lineWidth: contrast == .increased ? 1.0 : 0.5
                                )
                            )
                            .matchedGeometryEffect(id: "marketSegmentThumb", in: thumbNamespace)
                    } else if hovered {
                        thumbShape.fill(Theme.hoverFill)
                    }
                }
                .contentShape(thumbShape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            if isHovering {
                hoveredMarket = market
            } else if hoveredMarket == market {
                hoveredMarket = nil
            }
        }
        .accessibilityLabel(market.title)
        .accessibilityAddTraits(selected ? .isSelected : [])

        if showShortcutTooltips {
            button.help("\(market.title)（⌥⌘\(index + 1)）")
        } else {
            button
        }
    }
}

@MainActor private final class FocusAwareTextField: NSTextField {
    var inactivePlaceholder: String = "" {
        didSet { updatePlaceholderVisibility() }
    }
    var onFocusChange: ((Bool) -> Void)?
    private var isFocused = false

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocused = true
            updatePlaceholderVisibility()
            onFocusChange?(true)
        }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        isFocused = false
        updatePlaceholderVisibility()
        onFocusChange?(false)
    }

    func updatePlaceholderVisibility() {
        let active = isFocused || currentEditor() != nil
        let desired: String? = active ? nil : inactivePlaceholder
        if placeholderString != desired {
            placeholderString = desired
        }
    }
}

struct FocusHidingTextField: View {
    let placeholder: String
    @Binding var text: String
    var alignment: TextAlignment = .trailing
    var weight: Font.Weight = .regular
    var monospacedDigits = true
    var disabled = false
    var accessibilityLabel: String? = nil
    @FocusState private var isFocused: Bool

    var body: some View {
        let field = TextField(isFocused ? "" : placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(Theme.Typography.body(weight))
            .multilineTextAlignment(alignment)
            .focused($isFocused)
            .disabled(disabled)
            .accessibilityLabel(accessibilityLabel ?? placeholder)
        if monospacedDigits {
            field.monospacedDigit()
        } else {
            field
        }
    }
}

struct FocusHidingNumberField: View {
    let placeholder: String
    @Binding var value: Double
    var accessibilityLabel: String
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(isFocused ? "" : placeholder, value: $value, format: .number)
            .textFieldStyle(.plain)
            .font(Theme.Typography.body())
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .accessibilityLabel(accessibilityLabel)
    }
}

struct RoundedInput: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let label: String
    var enabled = true
    var alignment: NSTextAlignment = .right
    var borderless = false
    var focusTrigger = 0
    var onSubmit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = FocusAwareTextField()
        field.onFocusChange = onFocusChange
        field.isBezeled = !borderless
        field.isBordered = false
        field.drawsBackground = !borderless
        if !borderless {
            field.bezelStyle = .roundedBezel
            field.controlSize = .large
        } else {
            field.backgroundColor = .clear
            field.focusRingType = .none
        }
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.alignment = alignment
        field.delegate = context.coordinator
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.inactivePlaceholder = placeholder
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if let focusAware = field as? FocusAwareTextField {
            focusAware.inactivePlaceholder = placeholder
            focusAware.onFocusChange = onFocusChange
        } else {
            field.placeholderString = placeholder
        }
        field.isEnabled = enabled
        field.alignment = alignment
        field.setAccessibilityLabel(label)
        if field.stringValue != text { field.stringValue = text }
        if !enabled, field.currentEditor() != nil {
            field.window?.makeFirstResponder(nil)
            (field as? FocusAwareTextField)?.updatePlaceholderVisibility()
        }
        if enabled, focusTrigger != context.coordinator.lastFocusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                guard field.isEnabled, let window = field.window else { return }
                window.makeFirstResponder(field)
                field.selectText(nil)
                (field as? FocusAwareTextField)?.updatePlaceholderVisibility()
            }
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RoundedInput
        var lastFocusTrigger = 0
        init(_ parent: RoundedInput) {
            self.parent = parent
            self.lastFocusTrigger = parent.focusTrigger
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)), let onSubmit = parent.onSubmit {
                onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), let onCancel = parent.onCancel {
                onCancel()
                return true
            }
            return false
        }
    }
}

struct TahoeInputContainer<Content: View>: View {
    var highlighted = false
    var disabled = false
    var borderColor: Color? = nil
    var height: CGFloat = 32
    @ViewBuilder var content: Content

    var body: some View {
        let strokeColor: Color = borderColor ?? (disabled ? Theme.divider : (highlighted ? Theme.accent : Theme.controlBorder))
        HStack(spacing: 6) {
            content
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(disabled ? Theme.subtle : Theme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: (highlighted || borderColor != nil) && !disabled ? 1.25 : 1)
        )
    }
}


@MainActor final class LynxDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindow: (() -> Void)?
    static var onTerminate: (() -> Void)?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        Self.onTerminate?()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = sender.windows.first(where: { $0.title == "Lynx" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            Self.openMainWindow?()
        }
        return true
    }
}

enum MenuBarPresentation {
    enum Tone: Equatable {
        case success, warning, error, accent, neutral

        var color: Color {
            switch self {
            case .success: return Theme.success
            case .warning: return Theme.warning
            case .error: return Theme.error
            case .accent: return Theme.accent
            case .neutral: return .secondary
            }
        }
    }
    struct StatusBadge: Equatable {
        let text: String
        let tone: Tone
    }

    static let topLimit = 3
    static let emptyStateText = "暂无推荐标的"

    static func autoMarket(
        at date: Date = Date(),
        stocks: [WatchStock],
        timeZone: TimeZone = DefaultMarketSelector.defaultTimeZone
    ) -> Market {
        DefaultMarketSelector.preferredMarket(at: date, stocks: stocks, timeZone: timeZone)
    }

    static func topCandidates(record: MarketRecord, strategy: Strategy, limit: Int = topLimit) -> [OptionDisplayRow] {
        guard let result = record.result else { return [] }
        return Array(
            OptionPresentation.rows(result: result, strategy: strategy, expanded: [], changes: record.changes)
                .prefix(limit)
        )
    }

    static func totalCandidateCount(record: MarketRecord, strategy: Strategy) -> Int {
        guard let result = record.result else { return 0 }
        return result.representatives(strategy).count
    }

    static func sectionMeta(market: Market, totalCount: Int, limit: Int = topLimit) -> String {
        let currency = market == .hk ? "HKD" : "USD"
        if totalCount >= limit {
            return "Top \(limit) · \(currency)"
        }
        return "\(totalCount) 个推荐 · \(currency)"
    }

    static func marketSelectionHint(selected: Market, auto: Market) -> String {
        if selected == auto {
            return "当前时段自动显示\(selected.title)"
        }
        return "已手动切换至\(selected.title)"
    }

    static func statusBadge(
        record: MarketRecord,
        refreshing: Bool,
        preview: Bool,
        futuPluginEnabled: Bool,
        connectionFault: String?,
        hasHandshake: Bool
    ) -> StatusBadge {
        let timeText = record.result.map { $0.completedAt.formatted(date: .omitted, time: .shortened) }
        if preview {
            return StatusBadge(text: timeText.map { "离线预览 · \($0)" } ?? "离线预览", tone: .neutral)
        }
        if refreshing {
            return StatusBadge(text: "刷新中", tone: .accent)
        }
        if !futuPluginEnabled {
            return StatusBadge(text: "插件已停用", tone: .neutral)
        }
        let thisMarketFault = record.message.contains("失败") || record.message.contains("异常") || record.message.contains("无法")
        let healthyLiveMarket = record.result != nil && !record.stale
        if thisMarketFault || (connectionFault != nil && !healthyLiveMarket) {
            return StatusBadge(text: "连接异常", tone: .error)
        }
        if record.message.contains("休市") {
            return StatusBadge(text: timeText.map { "休市 · \($0)" } ?? "休市", tone: .warning)
        }
        if record.message.contains("数据不完整") {
            return StatusBadge(text: timeText.map { "数据不完整 · \($0)" } ?? "数据不完整", tone: .warning)
        }
        if record.result != nil && !record.stale {
            return StatusBadge(text: timeText.map { "开市 · \($0)" } ?? "开市", tone: .success)
        }
        if record.result != nil {
            return StatusBadge(text: timeText.map { "历史参考 · \($0)" } ?? "历史参考", tone: .warning)
        }
        return StatusBadge(text: "等待行情", tone: .neutral)
    }
}

struct LynxMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @ViewState<Market> private var selectedMarket: Market = DefaultMarketSelector.preferredMarket(at: Date())
    @ViewState<Market> private var autoMarket: Market = DefaultMarketSelector.preferredMarket(at: Date())

    private var activeRecord: MarketRecord {
        store.record(selectedMarket)
    }

    private var statusBadge: MenuBarPresentation.StatusBadge {
        MenuBarPresentation.statusBadge(
            record: activeRecord,
            refreshing: store.refreshing,
            preview: store.preview,
            futuPluginEnabled: store.futuPluginEnabled,
            connectionFault: store.connectionFault,
            hasHandshake: store.lastHandshake != nil
        )
    }

    enum MenuBarOpenDAlertAction: Equatable {
        case reinstallFutuGUI
        case openDataSources
        case recheck
    }

    static func shouldShowOpenDFaultBanner(for store: AppStore) -> Bool {
        guard !store.preview, store.futuPluginEnabled else { return false }
        if store.checking || store.refreshing || store.installingOpenD { return false }
        if store.openDInstallation?.isCLI == true { return true }
        if store.connectionFault != nil { return true }
        if store.openDInstallation == nil { return true }
        return !store.isOpenDConnected && !AppStore.isUncheckedConnectionMessage(store.connectionMessage)
    }

    static func alertAction(for store: AppStore) -> MenuBarOpenDAlertAction {
        if let installed = store.openDInstallation, installed.isCLI {
            return installed.needsFutuGUIReinstall ? .reinstallFutuGUI : .openDataSources
        }
        return .recheck
    }

    private func openMainOptions(market: Market) {
        if !store.showingOnboarding {
            store.page = .options
            store.market = market
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openMainDataSources() {
        if !store.showingOnboarding {
            store.page = .plugins
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private var shouldShowOpenDFaultBanner: Bool {
        Self.shouldShowOpenDFaultBanner(for: store)
    }

    var body: some View {
        let badge = statusBadge

        VStack(alignment: .leading, spacing: 0) {
            // ① Single-row focused header: market switcher + live status + compact refresh icon
            HStack(spacing: 10) {
                MenuBarMarketPicker(selection: $selectedMarket)
                    .help(MenuBarPresentation.marketSelectionHint(selected: selectedMarket, auto: autoMarket))

                Spacer(minLength: 8)

                LynxStatusBadge(text: badge.text, color: badge.tone.color, busy: store.refreshing, compact: true)
                    .help(store.refreshing ? store.progress : activeRecord.message)

                let refreshDisabled = store.refreshing || store.preview || store.showingOnboarding
                Button {
                    store.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(Theme.Typography.secondary(.medium))
                        .foregroundStyle(refreshDisabled ? Color.secondary.opacity(0.4) : Color.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                .disabled(refreshDisabled)
                .help(store.refreshing ? "正在刷新行情…" : "立即刷新行情（⌘R）")
                .accessibilityLabel("立即刷新")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            // Conditional OpenD alert strip: only surfaced when disconnected or faulted
            if shouldShowOpenDFaultBanner {
                let openDStatus = store.openDStatusDisplay
                let isError = openDStatus.tone == .error
                Theme.divider.frame(height: 1)
                HStack(spacing: 8) {
                    Circle()
                        .fill(isError ? Theme.error : Theme.warning)
                        .frame(width: 6, height: 6)
                    Text(openDStatus.text)
                        .font(Theme.Typography.micro())
                        .foregroundStyle(isError ? Theme.error : Theme.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    switch Self.alertAction(for: store) {
                    case .reinstallFutuGUI:
                        Button("重装图形版") {
                            store.startOpenDInstall()
                        }
                        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 6, verticalPadding: 2))
                        .font(Theme.Typography.micro(.medium))
                        .foregroundStyle(Theme.accent)
                        .disabled(!store.canStartFutuOpenDInstall)
                    case .openDataSources:
                        Button("前往数据源") {
                            openMainDataSources()
                        }
                        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 6, verticalPadding: 2))
                        .font(Theme.Typography.micro(.medium))
                        .foregroundStyle(Theme.accent)
                        .disabled(store.preview || !store.futuPluginEnabled || store.installingOpenD)
                    case .recheck:
                        let canCheck = store.futuPluginEnabled && !store.isEditingPort && !store.refreshing && store.validPort && !store.preview && !store.installingOpenD
                        Button("重检") {
                            store.checkConnection()
                        }
                        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 6, verticalPadding: 2))
                        .font(Theme.Typography.micro(.medium))
                        .foregroundStyle(Theme.accent)
                        .disabled(!canCheck)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(isError ? Theme.errorBackground : Theme.warningBackground)
            }

            VStack(spacing: 12) {
                ForEach(Strategy.allCases) { strategy in
                    let rows = MenuBarPresentation.topCandidates(record: activeRecord, strategy: strategy)
                    let total = MenuBarPresentation.totalCandidateCount(record: activeRecord, strategy: strategy)
                    Card {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(strategy.rawValue)
                                .font(Theme.Typography.title())
                                .foregroundStyle(Theme.ink)
                            Text(strategy.title)
                            Spacer(minLength: 8)
                            Text(MenuBarPresentation.sectionMeta(market: selectedMarket, totalCount: total))
                                .monospacedDigit()
                        }
                        .font(Theme.Typography.micro())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)

                        RowDivider().padding(.horizontal, 14)

                        if rows.isEmpty {
                            Text(MenuBarPresentation.emptyStateText)
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                        } else {
                            MenuBarColumns(row: nil)
                                .padding(.horizontal, 14)
                                .frame(height: 26)
                            VStack(spacing: 0) {
                                ForEach(rows) { row in
                                    Button {
                                        openMainOptions(market: selectedMarket)
                                    } label: {
                                        MenuBarColumns(row: row)
                                            .frame(height: 34)
                                    }
                                    .buttonStyle(HoverTextButtonStyle(horizontalPadding: 7, verticalPadding: 0))
                                    .padding(.horizontal, 7)
                                    .help("\(row.symbol) \(row.name ?? "")\n到期 \(row.expiryDetailLabel) · 行权 \(row.currencySymbol)\(row.strike) · 净权 \(row.currencySymbol)\(row.premium)")
                                    .accessibilityLabel("\(row.symbol) \(row.name ?? "")，到期 \(row.expiry)，行权价 \(row.strike)，净权利金 \(row.premium)，收益率 \(row.yield)，年化 \(row.annual)")
                                }
                            }
                            .padding(.bottom, 6)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, shouldShowOpenDFaultBanner ? 10 : 0)

            HStack {
                MenuBarActionRow(symbol: "macwindow", title: "打开 Lynx", shortcut: "⌘0") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut("0", modifiers: .command)

                Spacer()

                MenuBarActionRow(symbol: "power", title: "退出", shortcut: "⌘Q") {
                    store.stop()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 392)
        .background(Theme.canvas)
        .preferredColorScheme(store.preferences.appearance.colorScheme)
        .environment(\.lynxElevationProfile, Theme.elevation)
        .onAppear {
            let auto = MenuBarPresentation.autoMarket(at: Date(), stocks: store.configuration.stocks)
            autoMarket = auto
            selectedMarket = auto
        }
    }
}

private struct MenuBarActionRow: View {
    let symbol: String
    let title: String
    let shortcut: String
    let action: () -> Void
    @ViewState<Bool> private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(Theme.Typography.body())
                    .foregroundStyle(hovered ? Theme.ink : .secondary)
                    .frame(width: 16, alignment: .center)
                    .accessibilityHidden(true)
                Text(title)
                    .font(Theme.Typography.body())
                    .foregroundStyle(Theme.ink)
                Text(shortcut)
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Color.secondary.opacity(hovered ? 0.85 : 0.6))
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Theme.hoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct MenuBarMarketPicker: View {
    @Binding var selection: Market

    var body: some View {
        MarketSegmentedControl(
            selection: $selection,
            size: .compact,
            showShortcutTooltips: false,
            accessibilityLabelText: "状态栏市场切换"
        )
    }
}

private struct MenuBarColumns: View {
    let row: OptionDisplayRow?

    private var expiry: String {
        guard let row else { return "到期" }
        let parts = row.expiry.split(separator: "-")
        return parts.count == 3 ? parts.suffix(2).joined(separator: "/") : row.expiry
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(row?.symbol ?? "标的")
                .font(row == nil ? Theme.Typography.micro() : Theme.Typography.body(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(expiry)
                .frame(width: 45, alignment: .trailing)
            Text(row?.strike ?? "行权价")
                .frame(width: 64, alignment: .trailing)
            Text(row?.yield ?? "收益率")
                .font(row == nil ? Theme.Typography.micro() : Theme.Typography.metricHero)
                .frame(width: 71, alignment: .trailing)
            Text(row?.annual ?? "年化")
                .frame(width: 67, alignment: .trailing)
        }
        .font(row == nil ? Theme.Typography.micro() : Theme.Typography.secondary())
        .foregroundStyle(row == nil ? Color.secondary : Theme.ink)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .contentShape(Rectangle())
    }
}

@main enum LynxEntry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--agent" {
            do {
                guard CommandLine.arguments.count == 3 else { throw AnalysisError.message("用法：Lynx --agent '<JSON request>'") }
                let input = Data(CommandLine.arguments[2].utf8)
                _ = try JSONDecoder().decode(AgentRequest.self, from: input)
                let output = try AgentTransport.call(input)
                FileHandle.standardOutput.write(output); FileHandle.standardOutput.write(Data("\n".utf8))
                let envelope = try JSONSerialization.jsonObject(with: output) as? [String: Any]
                if envelope?["ok"] as? Bool != true { exit(1) }
            } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        } else { LynxApp.main() }
    }
}
