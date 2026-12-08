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
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("立即刷新") { store.refresh() }
                    .keyboardShortcut("r").disabled(store.refreshing || store.preview || store.showingOnboarding)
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
                .disabled(store.showingOnboarding)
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
    static let canvas = adaptive(light: 0xF5F5F7, dark: 0x1B1C1E)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x242528)
    static let sidebar = adaptive(light: 0xF2F2F4, dark: 0x1F2023)
    static let border = adaptiveAlpha(light: (0x000000, 0.09), dark: (0xFFFFFF, 0.10))
    static let divider = adaptiveAlpha(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.08))
    static let controlBorder = adaptiveAlpha(light: (0x000000, 0.14), dark: (0xFFFFFF, 0.15))
    static let inputBackground = adaptiveAlpha(light: (0xFAFAFB, 1.0), dark: (0x1B1C1F, 1.0))
    static let segmentTrack = adaptiveAlpha(light: (0x000000, 0.055), dark: (0xFFFFFF, 0.07))
    static let segmentActive = adaptive(light: 0xFFFFFF, dark: 0x323438)
    static let accent = adaptive(light: 0x0067D9, dark: 0x5EA3FF)
    static let accentProminent = adaptive(light: 0x0067D9, dark: 0x1E7BE8)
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
    static let sidebarDivider = adaptiveAlpha(light: (0x000000, 0.09), dark: (0x000000, 0.45))
    static let inactiveSelection = adaptiveAlpha(light: (0x000000, 0.045), dark: (0xFFFFFF, 0.065))
    static let inset: CGFloat = 20
    static let gap: CGFloat = 20
    static let cardRadius: CGFloat = 10
    static let ink = adaptive(light: 0x18191C, dark: 0xF2F3F5)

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
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Theme.border, lineWidth: 1)
            )
    }
}

struct StrategyHeader: View {
    let strategy: Strategy
    let detail: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(strategy.rawValue)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(strategy.title)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }.padding(.horizontal, Theme.inset).frame(minHeight: 52)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
            Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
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

// Configures the native unified macOS titlebar so traffic lights align cleanly at y ≈ 26pt with zero toolbar clutter.
private struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeProbe { ChromeProbe() }
    func updateNSView(_ view: ChromeProbe, context: Context) { view.configureWindow() }

    final class ChromeProbe: NSView {
        private static let configuredWindows = NSHashTable<NSWindow>.weakObjects()
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }
        func configureWindow() {
            guard let window, !Self.configuredWindows.contains(window) else { return }
            Self.configuredWindows.add(window)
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
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedPage: Page?

    private var sidebarStatusColor: Color {
        if store.preview { return .secondary }
        if !store.futuPluginEnabled { return .secondary }
        if store.installingOpenD || store.checking { return Theme.accent }
        if store.openDInstallation == nil { return .secondary }
        if store.connectionFault != nil { return Theme.error }
        if store.isOpenDConnected { return Theme.success }
        return Theme.warning
    }

    private var sidebarStatusText: String {
        if store.preview { return "界面预览 · 离线数据" }
        if store.installingOpenD { return "正在安装 OpenD…" }
        if !store.futuPluginEnabled { return "OpenD 插件已停用" }
        if store.openDInstallation == nil { return "OpenD 未安装" }
        if store.checking { return "正在检查本机 OpenD…" }
        if store.isOpenDConnected, AppStore.isUncheckedConnectionMessage(store.connectionMessage) {
            return "OpenD 已连接"
        }
        return store.connectionMessage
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
                        // Compact 40pt titlebar zone matching macOS compact chrome (traffic lights + pinned toggle).
                        Color.clear.frame(height: 40)

                        VStack(spacing: 2) {
                            ForEach(Page.primaryPages) { item in
                                navigationButton(item)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)

                        Spacer()

                        Rectangle()
                            .fill(Theme.divider)
                            .frame(height: 1)

                        VStack(spacing: 2) {
                            navigationButton(.settings)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 6)

                        HStack(alignment: .center, spacing: 8) {
                            Circle()
                                .fill(sidebarStatusColor)
                                .frame(width: 6, height: 6)
                                .frame(width: 16, alignment: .center)
                                .accessibilityHidden(true)
                            Text(sidebarStatusText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .help(sidebarStatusText)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 12)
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
                    .padding(.leading, store.sidebarVisible ? 30 : 118)
                    .padding(.trailing, 30)
                    .frame(maxWidth: 1600, alignment: .leading)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)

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
                .overlay(alignment: .top) {
                    if let toast = store.toastMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.success)
                            Text(toast)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Theme.panel)
                                .overlay(Capsule(style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
                        )
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: store.toastMessage)
            }

            // Pinned sidebar toggle right beside the green traffic light (40pt compact titlebar, aligned on y = 20pt).
            if !store.showingOnboarding {
            SidebarToggleNSButton(
                helpText: store.sidebarVisible ? "隐藏边栏（⌥⌘S）" : "显示边栏（⌥⌘S）",
                accessibilityTitle: store.sidebarVisible ? "隐藏边栏" : "显示边栏"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { store.sidebarVisible.toggle() }
            }
            .frame(width: 26, height: 26)
            .frame(height: 40, alignment: .center)
            .padding(.leading, 82)
            }

            }
        }
        .animation(.easeOut(duration: 0.24), value: store.showingOnboarding)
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
        .frame(minWidth: 1180, minHeight: 720)
    }

    private func navigationButton(_ page: Page) -> some View {
        let isSelected = store.page == page
        return Button { store.page = page } label: {
            HStack(spacing: 8) {
                Image(systemName: page.symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(isSelected && controlActiveState != .inactive ? Theme.accent : .secondary)
                    .frame(width: 16, alignment: .center)
                Text(page.rawValue)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Theme.ink : .secondary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 31)
            .background(
                isSelected
                    ? (controlActiveState == .inactive ? Theme.inactiveSelection : Theme.sidebarSelection)
                    : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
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

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Market.allCases) { market in
                let selected = store.market == market
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) { store.market = market }
                } label: {
                    Text(market.title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : .secondary)
                        .frame(minWidth: 76, minHeight: 26)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Theme.segmentActive)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Theme.border, lineWidth: 0.5)
                                    )
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(market.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.divider, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("市场")
    }
}

@MainActor private final class FocusAwareTextField: NSTextField {
    var inactivePlaceholder: String = "" {
        didSet { updatePlaceholderVisibility() }
    }
    private var isFocused = false

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocused = true
            updatePlaceholderVisibility()
        }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        isFocused = false
        updatePlaceholderVisibility()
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
            .font(.system(size: 13, weight: weight))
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
            .font(.system(size: 13))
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
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = FocusAwareTextField()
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
        VStack(alignment: .leading, spacing: 2) {
            MenuBarActionRow(title: "打开 Lynx") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider().padding(.vertical, 4)
            MenuBarActionRow(
                title: store.refreshing ? store.progress : "立即刷新",
                shortcut: "⌘R",
                disabled: store.refreshing || store.preview || store.showingOnboarding
            ) {
                store.refresh()
            }
            HStack(spacing: 8) {
                Text("自动刷新")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Picker("自动刷新", selection: store.preference(\.refreshMinutes)) {
                    Text("关闭").tag(0)
                    Text("10 分钟").tag(10)
                    Text("30 分钟").tag(30)
                    Text("1 小时").tag(60)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            Divider().padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Market.allCases) { market in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(market.title)：\(store.record(market).message)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let date = store.record(market).lastSuccess {
                            Text("上次成功 \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text(store.connectionMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(store.connectionFault != nil ? Theme.error : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    if store.checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        let canCheck = store.futuPluginEnabled && !store.isEditingPort && !store.refreshing && store.validPort && !store.preview && !store.installingOpenD
                        Button { store.checkConnection() } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                                .foregroundStyle(canCheck ? .secondary : .tertiary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canCheck)
                        .help("刷新 OpenD 连接状态")
                        .accessibilityLabel("刷新 OpenD 连接状态")
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)

            Divider().padding(.vertical, 4)

            MenuBarActionRow(title: "退出 Lynx", shortcut: "⌘Q") {
                store.stop()
                NSApp.terminate(nil)
            }
        }
        .padding(8)
        .frame(width: 276)
    }
}

private struct MenuBarActionRow: View {
    let title: String
    var shortcut: String? = nil
    var disabled = false
    let action: () -> Void
    @ViewState<Bool> private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.6) : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered && !disabled ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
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
