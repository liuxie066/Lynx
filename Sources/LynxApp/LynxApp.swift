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
    @StateObject private var store = AppStore()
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
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("立即刷新") { store.refresh() }
                    .keyboardShortcut("r").disabled(store.refreshing || store.preview)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    store.page = .settings; store.openMainWindow?()
                    NSApp.activate(ignoringOtherApps: true)
                }.keyboardShortcut(",")
            }
            CommandGroup(after: .sidebar) {
                Button(store.sidebarVisible ? "隐藏边栏" : "显示边栏") {
                    withAnimation(.easeInOut(duration: 0.16)) { store.sidebarVisible.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
            }
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case options = "期权", configuration = "配置", plugins = "插件", ai = "AI 集成", settings = "设置"
    var id: Self { self }
    static let primaryPages: [Page] = [.options, .configuration, .plugins, .ai]
    var symbol: String {
        switch self {
        case .options: return "chart.xyaxis.line"
        case .configuration: return "slider.horizontal.3"
        case .plugins: return "puzzlepiece.extension"
        case .ai: return "sparkles"
        case .settings: return "gearshape"
        }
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
    static let canvas = adaptive(light: 0xF2F5FA, dark: 0x15171C)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x21242B)
    static let sidebar = adaptive(light: 0xF6F8FC, dark: 0x1E2128)
    static let border = adaptiveAlpha(light: (0x0F172A, 0.085), dark: (0xFFFFFF, 0.095))
    static let divider = adaptiveAlpha(light: (0x0F172A, 0.065), dark: (0xFFFFFF, 0.075))
    static let controlBorder = adaptiveAlpha(light: (0x0F172A, 0.14), dark: (0xFFFFFF, 0.14))
    static let inputBackground = adaptiveAlpha(light: (0xF8FAFD, 0.96), dark: (0x17191F, 0.92))
    static let glassHighlight = adaptiveAlpha(light: (0xFFFFFF, 0.92), dark: (0xFFFFFF, 0.10))
    static let segmentTrack = adaptiveAlpha(light: (0x0F172A, 0.055), dark: (0xFFFFFF, 0.07))
    static let segmentActive = adaptive(light: 0xFFFFFF, dark: 0x2F333D)
    static let accent = adaptive(light: 0x0067D9, dark: 0x6AA9FF)
    static let accentProminent = adaptive(light: 0x0067D9, dark: 0x1E7BE8)
    static let subtle = adaptive(light: 0xF6F8FC, dark: 0x282C35)
    static let success = adaptive(light: 0x1E7A4C, dark: 0x6EE0A2)
    static let successBackground = adaptiveAlpha(light: (0x1E7A4C, 0.10), dark: (0x6EE0A2, 0.14))
    static let warning = adaptive(light: 0x925800, dark: 0xF0C36D)
    static let warningBackground = adaptiveAlpha(light: (0xC47D00, 0.11), dark: (0xF0C36D, 0.14))
    static let error = adaptive(light: 0xB42332, dark: 0xFF9AA5)
    static let errorBackground = adaptiveAlpha(light: (0xB42332, 0.10), dark: (0xFF9AA5, 0.14))
    static let selectionInk = adaptive(light: 0x0057BA, dark: 0x93C4FF)
    static let selection = adaptiveAlpha(light: (0x0067D9, 0.11), dark: (0x6AA9FF, 0.18))
    static let selectionBorder = adaptiveAlpha(light: (0x0067D9, 0.16), dark: (0x6AA9FF, 0.24))
    static let sidebarSelection = adaptiveAlpha(light: (0x0F172A, 0.075), dark: (0xFFFFFF, 0.115))
    static let sidebarDivider = adaptiveAlpha(light: (0x0F172A, 0.09), dark: (0x000000, 0.42))
    static let inactiveSelection = adaptiveAlpha(light: (0x0F172A, 0.05), dark: (0xFFFFFF, 0.075))
    static let inset: CGFloat = 22
    static let gap: CGFloat = 22
    static let cardRadius: CGFloat = 16
    static let ink = adaptive(light: 0x1B2028, dark: 0xF2F4F8)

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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Theme.canvas
            if !reduceTransparency {
                RadialGradient(
                    colors: [
                        colorScheme == .dark
                            ? Color(red: 56 / 255, green: 122 / 255, blue: 224 / 255, opacity: 0.16)
                            : Color(red: 196 / 255, green: 222 / 255, blue: 255 / 255, opacity: 0.42),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.14, y: -0.05),
                    startRadius: 20,
                    endRadius: 680
                )
                RadialGradient(
                    colors: [
                        colorScheme == .dark
                            ? Color(red: 72 / 255, green: 132 / 255, blue: 220 / 255, opacity: 0.10)
                            : Color(red: 214 / 255, green: 232 / 255, blue: 255 / 255, opacity: 0.28),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.92, y: 0.04),
                    startRadius: 20,
                    endRadius: 560
                )
            }
        }
    }
}

struct Card<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Theme.border, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.045), radius: 12, x: 0, y: 4)
    }
}

struct StrategyHeader: View {
    let strategy: Strategy
    let detail: String
    var body: some View {
        HStack(spacing: 10) {
            Text(strategy.rawValue)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(Theme.selectionInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(Theme.selection, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.selectionBorder, lineWidth: 1))
            Text(strategy.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            Spacer(minLength: 16)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.subtle, in: Capsule())
        }.padding(.horizontal, Theme.inset).frame(minHeight: 58)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light))
                .foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 28)
    }
}

// Crisp V3 geometric Lynx emblem for the macOS menu bar (template image adapts to light/dark menu bars).
enum MenuBarBrandIcon {
    static let templateImage: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // Exact 4-facet V3 Stealth Lynx silhouette from icons/lynx-app-icon.svg (bounds x: 244..780, y: 218..804).
            let scale: CGFloat = 15.6 / 586.0
            let dx = rect.midX - 512.0 * scale
            let dy = rect.midY - 511.0 * scale

            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: dx + x * scale, y: dy + y * scale)
            }

            let path = CGMutablePath()

            // Upper-left ear/brow facet
            path.move(to: p(244.00, 234.00))
            path.addQuadCurve(to: p(257.15, 227.12), control: p(244.00, 218.00))
            path.addLine(to: p(481.85, 382.88))
            path.addQuadCurve(to: p(495.00, 408.00), control: p(495.00, 392.00))
            path.addLine(to: p(495.00, 524.00))
            path.addQuadCurve(to: p(479.33, 536.75), control: p(495.00, 540.00))
            path.addLine(to: p(259.67, 491.25))
            path.addQuadCurve(to: p(244.00, 472.00), control: p(244.00, 488.00))
            path.closeSubpath()

            // Upper-right ear/brow facet
            path.move(to: p(766.85, 227.12))
            path.addQuadCurve(to: p(780.00, 234.00), control: p(780.00, 218.00))
            path.addLine(to: p(780.00, 472.00))
            path.addQuadCurve(to: p(764.33, 491.25), control: p(780.00, 488.00))
            path.addLine(to: p(544.67, 536.75))
            path.addQuadCurve(to: p(529.00, 524.00), control: p(529.00, 540.00))
            path.addLine(to: p(529.00, 408.00))
            path.addQuadCurve(to: p(542.15, 382.88), control: p(529.00, 392.00))
            path.closeSubpath()

            // Lower-left cheek/chin facet
            path.move(to: p(270.33, 538.22))
            path.addQuadCurve(to: p(275.68, 529.20), control: p(260.00, 526.00))
            path.addLine(to: p(479.32, 570.80))
            path.addQuadCurve(to: p(495.00, 590.00), control: p(495.00, 574.00))
            path.addLine(to: p(495.00, 788.00))
            path.addQuadCurve(to: p(484.67, 791.78), control: p(495.00, 804.00))
            path.closeSubpath()

            // Lower-right cheek/chin facet
            path.move(to: p(748.32, 529.20))
            path.addQuadCurve(to: p(753.67, 538.22), control: p(764.00, 526.00))
            path.addLine(to: p(539.33, 791.78))
            path.addQuadCurve(to: p(529.00, 788.00), control: p(529.00, 804.00))
            path.addLine(to: p(529.00, 590.00))
            path.addQuadCurve(to: p(544.68, 570.80), control: p(529.00, 574.00))
            path.closeSubpath()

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

// Configures the native unified macOS titlebar so traffic lights align cleanly at y ≈ 26pt with zero toolbar clutter.
private struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeProbe { ChromeProbe() }
    func updateNSView(_ view: ChromeProbe, context: Context) { view.configureWindow() }

    final class ChromeProbe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }
        func configureWindow() {
            guard let window else { return }
            if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier: "LynxChromeToolbar")
            }
            window.toolbarStyle = .unifiedCompact
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            DispatchQueue.main.async { [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedPage: Page?

    private var sidebarStatusColor: Color {
        if store.preview { return .secondary }
        if !store.futuPluginEnabled { return .secondary }
        if store.installingOpenD { return Theme.accent }
        if store.openDInstallation == nil { return .secondary }
        if store.connectionFault != nil { return Theme.error }
        if store.lastHandshake != nil || Market.allCases.contains(where: { store.record($0).lastSuccess != nil }) {
            return Theme.success
        }
        return Theme.warning
    }

    private var sidebarStatusText: String {
        if store.preview { return "界面预览 · 离线数据" }
        if store.installingOpenD { return "正在安装 OpenD…" }
        if !store.futuPluginEnabled { return "OpenD 插件已停用" }
        if store.openDInstallation == nil { return "OpenD 未安装" }
        if store.refreshing { return store.progress.isEmpty ? "正在刷新…" : store.progress }
        return store.connectionMessage
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                if store.sidebarVisible {
                    VStack(alignment: .leading, spacing: 0) {
                        // Compact 40pt titlebar zone matching Cindy (occupied by traffic lights + pinned Lynx brand & toggle).
                        Color.clear.frame(height: 40)

                        VStack(spacing: 2) {
                            ForEach(Page.primaryPages) { item in
                                navigationButton(item)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 6)

                        Spacer()

                        VStack(spacing: 2) {
                            navigationButton(.settings)
                        }
                        .padding(.horizontal, 10)

                        Rectangle()
                            .fill(Theme.divider)
                            .frame(height: 1)
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                            .padding(.bottom, 10)

                        HStack(alignment: .center, spacing: 8) {
                            Circle()
                                .fill(sidebarStatusColor)
                                .frame(width: 6.5, height: 6.5)
                                .shadow(color: sidebarStatusColor.opacity(0.35), radius: 2, x: 0, y: 0)
                                .accessibilityHidden(true)
                            Text(sidebarStatusText)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .help(sidebarStatusText)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                    .frame(width: 224)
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

                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 12) {
                        if !store.sidebarVisible {
                            Rectangle()
                                .fill(Theme.divider)
                                .frame(width: 1, height: 14)
                        }
                        Text((store.page ?? .options).rawValue)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                    }
                    .frame(height: 40)
                    .padding(.leading, store.sidebarVisible ? 20 : 182)
                    .padding(.trailing, 24)

                    Rectangle()
                        .fill(Theme.divider)
                        .frame(height: 1)

                    if let error = store.storageError ?? store.historyError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.horizontal, 30)
                            .padding(.top, 12)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.gap) {
                            switch store.page ?? .options {
                            case .options: OptionsPage()
                            case .configuration: ConfigurationPage()
                            case .plugins: PluginsPage()
                            case .ai: AIPage()
                            case .settings: SettingsPage()
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.top, 20)
                        .padding(.bottom, 32)
                        .frame(maxWidth: 1600, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CanvasBackground())
            }

            // Pinned top-left chrome (40pt compact height): Lynx logo & brand first, followed by sidebar toggle.
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Image(colorScheme == .dark ? "BrandMarkDark" : "BrandMarkLight")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text("Lynx")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }

                SidebarToggleNSButton(
                    helpText: store.sidebarVisible ? "隐藏边栏（⌥⌘S）" : "显示边栏（⌥⌘S）",
                    accessibilityTitle: store.sidebarVisible ? "隐藏边栏" : "显示边栏"
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) { store.sidebarVisible.toggle() }
                }
                .frame(width: 26, height: 26)
            }
            .frame(height: 40, alignment: .center)
            .padding(.leading, 84)
        }
        .background(WindowChromeConfigurator())
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(store.preferences.appearance.colorScheme)
        .onAppear {
            store.openMainWindow = { openWindow(id: "main") }
            store.applyAppearance()
        }
        .onChange(of: store.preferences.appearance) { _, newValue in
            store.applyAppearance(newValue)
        }
        .font(.system(size: 13)).foregroundStyle(Theme.ink)
        .buttonBorderShape(.capsule)
        .frame(minWidth: 1180, minHeight: 720)
    }

    private func navigationButton(_ page: Page) -> some View {
        let isSelected = store.page == page
        return Button { store.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(controlActiveState == .inactive ? .secondary : Theme.accent)
                    .frame(width: 20)
                Text(page.rawValue)
                    .font(.system(size: 13.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(Theme.ink)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                isSelected
                    ? (controlActiveState == .inactive ? Theme.inactiveSelection : Theme.sidebarSelection)
                    : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPage, equals: page)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct MarketPicker: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Market.allCases) { market in
                let selected = store.market == market
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) { store.market = market }
                } label: {
                    Text(market.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.ink : .secondary)
                        .frame(minWidth: 84, minHeight: 28)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Theme.segmentActive)
                                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 3, x: 0, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(market.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.segmentTrack, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.divider, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("市场")
    }
}

struct RoundedInput: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let label: String
    var enabled = true
    var alignment: NSTextAlignment = .right
    var borderless = false
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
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
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        field.isEnabled = enabled
        field.alignment = alignment
        field.setAccessibilityLabel(label)
        if field.stringValue != text { field.stringValue = text }
    }
    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RoundedInput
        init(_ parent: RoundedInput) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }
    }
}

struct TahoeInputContainer<Content: View>: View {
    var highlighted = false
    var height: CGFloat = 32
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) {
            content
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(highlighted ? Theme.accent : Theme.controlBorder, lineWidth: highlighted ? 1.25 : 1)
        )
    }
}


@MainActor final class LynxDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.windows.first(where: { $0.title == "Lynx" })?.makeKeyAndOrderFront(nil)
        return true
    }
}

struct LynxMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("打开 Lynx") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Divider()
        Button(store.refreshing ? store.progress : "立即刷新") { store.refresh() }.disabled(store.refreshing)
        Picker("自动刷新", selection: store.preference(\.refreshMinutes)) {
            Text("关闭").tag(0); Text("10 分钟").tag(10); Text("30 分钟").tag(30); Text("1 小时").tag(60)
        }
        ForEach(Market.allCases) { market in
            Text("\(market.title)：\(store.record(market).message)")
            if let date = store.record(market).lastSuccess { Text("上次成功 \(date.formatted(date: .abbreviated, time: .shortened))") }
        }
        Text(store.connectionMessage)
        Divider()
        Button("退出 Lynx") { store.stop(); NSApp.terminate(nil) }.keyboardShortcut("q")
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
