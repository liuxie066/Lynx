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
        MenuBarExtra("Lynx", systemImage: "chart.xyaxis.line") { LynxMenu().environmentObject(store) }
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
    static let canvas = adaptive(light: 0xF2F5FA, dark: 0x16181D)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x24272E)
    static let sidebar = adaptive(light: 0xECEFF5, dark: 0x1E2128)
    static let border = adaptive(light: 0xE1E6EE, dark: 0x363A44)
    static let accent = adaptive(light: 0x0067D9, dark: 0x6AA9FF)
    static let subtle = adaptive(light: 0xF5F8FC, dark: 0x2B2F38)
    static let success = adaptive(light: 0x237347, dark: 0x7DD7A4)
    static let successBackground = adaptive(light: 0xEAF6EE, dark: 0x1E3629)
    static let warning = adaptive(light: 0x8A5700, dark: 0xE8BD6A)
    static let warningBackground = adaptive(light: 0xFFF3D9, dark: 0x3D311E)
    static let error = adaptive(light: 0xB42332, dark: 0xFF9AA5)
    static let errorBackground = adaptive(light: 0xFDEDEF, dark: 0x44272E)
    static let selectionInk = adaptive(light: 0x005BC0, dark: 0x8ABEFF)
    static let selection = adaptive(light: 0xE6F1FF, dark: 0x1E3654)
    static let inactiveSelection = adaptive(light: 0xE3E6EC, dark: 0x343842)
    static let inset: CGFloat = 22
    static let gap: CGFloat = 22
    static let cardRadius: CGFloat = 16
    static let ink = adaptive(light: 0x1D222B, dark: 0xF2F4F8)
    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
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
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Theme.border, lineWidth: 1))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.04), radius: 10, x: 0, y: 3)
    }
}

struct StrategyHeader: View {
    let strategy: Strategy
    let detail: String
    var body: some View {
        HStack(spacing: 10) {
            Text(strategy.rawValue)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.selectionInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.selection, in: Capsule())
            Text(strategy.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            Spacer(minLength: 16)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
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

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedPage: Page?
    @ViewState<Bool> private var sidebarVisible = true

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
        HStack(spacing: 0) {
            if sidebarVisible {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(colorScheme == .dark ? "BrandMarkDark" : "BrandMarkLight")
                            .resizable().scaledToFit().frame(width: 22, height: 22).accessibilityHidden(true)
                        Text("Lynx").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Button { sidebarVisible.toggle() } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help("隐藏边栏")
                        .accessibilityLabel("隐藏边栏")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 30)
                    .padding(.bottom, 12)

                    VStack(spacing: 4) {
                        ForEach(Page.primaryPages) { item in
                            navigationButton(item)
                        }
                    }.padding(.horizontal, 10)

                    Spacer()

                    navigationButton(.settings).padding(.horizontal, 10)

                    Divider()
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 10)

                    HStack(alignment: .center, spacing: 8) {
                        Circle()
                            .fill(sidebarStatusColor)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(sidebarStatusText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .help(sidebarStatusText)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
                .frame(width: 220)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                    if reduceTransparency {
                        shape.fill(Theme.sidebar)
                    } else {
                        shape.fill(.regularMaterial)
                            .overlay(shape.fill(Theme.sidebar.opacity(colorScheme == .dark ? 0.55 : 0.65)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Theme.border.opacity(0.85), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06), radius: 14, x: 0, y: 4)
                .padding(.vertical, 12)
                .padding(.leading, 12)
                .onMoveCommand { direction in
                    let pages = Page.allCases
                    let index = pages.firstIndex(of: store.page ?? .options) ?? 0
                    if direction == .down { store.page = pages[min(index + 1, pages.count - 1)] }
                    if direction == .up { store.page = pages[max(index - 1, 0)] }
                    if direction == .up || direction == .down { focusedPage = store.page }
                }
            }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if !sidebarVisible {
                        Button { sidebarVisible.toggle() } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(Theme.panel.opacity(0.85), in: Circle())
                                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("显示边栏")
                        .accessibilityLabel("显示边栏")
                    }
                    Text((store.page ?? .options).rawValue)
                        .font(.system(size: 22, weight: .semibold))
                    Spacer()
                }
                .padding(.leading, sidebarVisible ? 28 : 88)
                .padding(.trailing, 28)
                .padding(.top, 16)
                .padding(.bottom, 10)

                if let error = store.storageError ?? store.historyError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(Theme.warning)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, 28)
                        .padding(.bottom, 10)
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
                    .padding(.horizontal, 28)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 1600, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Theme.canvas)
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
        Button { store.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).frame(width: 18)
                Text(page.rawValue)
                Spacer()
            }
            .font(.system(size: 14, weight: store.page == page ? .medium : .regular))
            .foregroundStyle(store.page == page && controlActiveState != .inactive ? Theme.selectionInk : Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                store.page == page
                    ? (controlActiveState == .inactive ? Theme.inactiveSelection : Theme.selection)
                    : .clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPage, equals: page)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(store.page == page ? .isSelected : [])
    }
}

struct MarketPicker: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        NativeMarketPicker(selection: $store.market).frame(width: 184, height: 32)
    }
}

private struct NativeMarketPicker: NSViewRepresentable {
    @Binding var selection: Market
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: Market.allCases.map(\.title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.select(_:)))
        control.segmentStyle = .rounded
        control.controlSize = .large
        control.font = .systemFont(ofSize: 13)
        for index in Market.allCases.indices { control.setWidth(88, forSegment: index) }
        control.setAccessibilityLabel("市场")
        return control
    }
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.selectedSegment = Market.allCases.firstIndex(of: selection) ?? 0
    }
    @MainActor final class Coordinator: NSObject {
        var parent: NativeMarketPicker
        init(_ parent: NativeMarketPicker) { self.parent = parent }
        @objc func select(_ sender: NSSegmentedControl) {
            guard Market.allCases.indices.contains(sender.selectedSegment) else { return }
            parent.selection = Market.allCases[sender.selectedSegment]
        }
    }
}

struct RoundedInput: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let label: String
    var enabled = true
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.alignment = .right
        field.delegate = context.coordinator
        field.cell?.usesSingleLineMode = true
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        field.isEnabled = enabled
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
