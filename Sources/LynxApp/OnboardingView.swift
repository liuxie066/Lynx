import SwiftUI
#if canImport(LynxCore)
import LynxCore
#endif

/// A window-sized, local-only introduction. Drawing never changes view state.
struct OnboardingView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState<Date> private var animationStart = Date()
    @ViewState<Bool> private var animationFinished = false
    @ViewState<Set<String>> private var selectedIDs = Set(DefaultWatchlist.presets.map(\.id))

    var body: some View {
        ZStack {
            Theme.canvas
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch store.onboardingStep {
                        case .welcome: welcome
                        case .openD: openD
                        case .defaultStocks: defaultStocks
                        }
                        if let error = store.onboardingError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.error).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: store.onboardingStep == .welcome ? 460 : (store.onboardingStep == .openD ? 580 : 720))
                    .padding(.horizontal, 32).padding(.vertical, 56)
                    .padding(.bottom, store.onboardingStep == .welcome ? MainWindowMetrics.toolbarHeight : 0)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                }
            }.padding(.top, MainWindowMetrics.toolbarHeight)
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(reduceMotion ? 0.2 : 1.5))
                await MainActor.run { animationFinished = true }
            } catch { }
        }
    }

    private var welcome: some View {
        TimelineView(.animation(paused: animationFinished)) { timeline in
            let elapsed = animationFinished ? 1.5 : max(0, timeline.date.timeIntervalSince(animationStart))
            VStack(spacing: 24) {
                Canvas { context, size in
                    drawBrand(context: context, size: size, elapsed: elapsed)
                }
                .frame(width: 96, height: 96)
                .accessibilityLabel("Lynx 四面几何徽标")
                VStack(spacing: 8) {
                    Text("Lynx").font(Theme.Typography.brandDisplay).tracking(-0.5)
                    Text("港美股期权卖方监控工作台").font(Theme.Typography.title(.regular)).foregroundStyle(.secondary)
                }
                .opacity(reveal(elapsed, from: 0.72))
                .offset(y: reduceMotion ? 0 : 8 * (1 - reveal(elapsed, from: 0.72)))
                Rectangle().fill(Theme.divider).frame(height: 1)
                VStack(alignment: .leading, spacing: 12) {
                    capability("bolt.horizontal", "直连本机官方 OpenD，纯本地运行，无云同步")
                    capability("slider.horizontal.3", "按接货上限与筛选门槛梳理 CSP / CC 期权机会")
                    capability("lock.shield", "默认纯行情模拟，只读不下单、不触碰交易密码")
                }.opacity(reveal(elapsed, from: 0.92))
                VStack(spacing: 12) {
                    Button("开始配置") { store.enterOnboardingOpenD() }
                        .buttonStyle(.lynxPrimary)
                        .controlSize(.large).keyboardShortcut(.defaultAction)
                    Button("跳过，直接进入") { store.skipOnboarding() }
                        .buttonStyle(HoverTextButtonStyle()).foregroundStyle(.secondary)
                        .font(Theme.Typography.secondary())
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8).opacity(reveal(elapsed, from: 1.12))
            }.foregroundStyle(Theme.ink)
        }
    }

    private func capability(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).font(Theme.Typography.body()) } icon: {
            Image(systemName: symbol).font(Theme.Typography.title(.regular)).foregroundStyle(.secondary).frame(width: 20)
        }
    }

    private func reveal(_ elapsed: Double, from start: Double) -> Double {
        if reduceMotion { return min(1, elapsed / 0.2) }
        let t = min(1, max(0, (elapsed - start) / 0.33))
        return 1 - pow(1 - t, 3)
    }

    private func drawBrand(context: GraphicsContext, size: CGSize, elapsed: Double) {
        let bounds = CGRect(origin: .zero, size: size)
        var combined = Path()
        for facet in LynxBrandGeometry.Facet.allCases {
            let path = LynxBrandGeometry.path(for: facet, in: bounds)
            combined.addPath(path)
            var layer = context
            let t = min(1, max(0, (elapsed - Double(facet.rawValue) * 0.045) / 0.445))
            let progress = reduceMotion ? 1 : 1 - pow(1 - t, 4)
            let left = facet == .upperLeft || facet == .lowerLeft
            let upper = facet == .upperLeft || facet == .upperRight
            layer.opacity = reduceMotion ? min(1, elapsed / 0.2) : progress
            layer.translateBy(x: size.width / 2, y: size.height / 2)
            layer.translateBy(x: (left ? -1 : 1) * 16 * (1 - progress), y: (upper ? -1 : 1) * 16 * (1 - progress))
            layer.rotate(by: .degrees((left ? -3.5 : 3.5) * (1 - progress)))
            layer.scaleBy(x: 0.94 + 0.06 * progress, y: 0.94 + 0.06 * progress)
            layer.translateBy(x: -size.width / 2, y: -size.height / 2)
            layer.fill(path, with: .color(Theme.ink.opacity(upper ? 1 : 0.86)))
        }
        if !reduceMotion, elapsed > 0.5, elapsed < 1.05 {
            var highlight = context
            highlight.clip(to: combined)
            let x = -size.width + size.width * 3 * (elapsed - 0.5) / 0.55
            let width = size.width * 0.28
            highlight.fill(Path(bounds), with: .linearGradient(
                Gradient(colors: [.clear, .white.opacity(0.3), .clear]),
                startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + width, y: width * 0.53)
            ))
        }
    }

    private var openD: some View {
        VStack(alignment: .leading, spacing: 24) {
            stepTitle("步骤 1 / 2 · 配置本机 OpenD", "连接本机富途 OpenD",
                      "Lynx 通过本机官方 OpenD 获取只读行情，不保存富途账号密码，退出 Lynx 也不停止 OpenD。")
            PluginsPage(onboarding: true)
            HStack {
                Button("上一步") { store.onboardingStep = .welcome }
                    .buttonStyle(.lynxSecondary)
                Spacer()
                Button("跳过此步") { store.onboardingStep = .defaultStocks }.buttonStyle(HoverTextButtonStyle()).foregroundStyle(.secondary)
                Button("下一步") { store.onboardingStep = .defaultStocks }
                    .buttonStyle(.lynxPrimary)
            }
        }
    }

    private enum StockTableLayout {
        static let codeWidth: CGFloat = 62
        static let strikeColumnWidth: CGFloat = 136
        static let strikeSpacing: CGFloat = 16
    }

    private var defaultStocks: some View {
        VStack(alignment: .leading, spacing: 24) {
            stepTitle(
                "步骤 2 / 2 · 默认监控标的",
                "选择你的第一组标的",
                "导入后按预设开启 CSP / CC 并预填参考行权价（可在「监控配置」页随时修改）。CSP 最高行权价限定愿意接货的最高价（实际不超过现价）；CC 最低行权价限定愿意卖出的最低价（不低于现价，开启实盘持仓校验时同时不低于持仓平均成本 × 1.02）。"
            )
            Card {
                ForEach(Market.allCases) { market in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            let allWatched = remainingPresetIDs(for: market).isEmpty
                            Toggle("\(market.title) · 全选", isOn: groupSelection(market))
                                .font(Theme.Typography.title())
                                .disabled(allWatched)
                            Spacer(minLength: 12)
                            HStack(spacing: StockTableLayout.strikeSpacing) {
                                Text("CSP · 最高行权价")
                                    .frame(width: StockTableLayout.strikeColumnWidth, alignment: .trailing)
                                Text("CC · 最低行权价")
                                    .frame(width: StockTableLayout.strikeColumnWidth, alignment: .trailing)
                            }
                            .font(Theme.Typography.micro(.medium))
                            .foregroundStyle(.secondary)
                        }
                        ForEach(DefaultWatchlist.presets.filter { $0.market == market }) { preset in
                            let existingStock = store.configuration.stocks.first { $0.id == preset.id }
                            HStack(spacing: 12) {
                                Toggle(isOn: Binding(get: { existingStock != nil || selectedIDs.contains(preset.id) }, set: { checked in
                                    if checked { selectedIDs.insert(preset.id) } else { selectedIDs.remove(preset.id) }
                                })) {
                                    HStack(spacing: 8) {
                                        Text(preset.code).monospaced().frame(width: StockTableLayout.codeWidth, alignment: .leading)
                                        Text(preset.name).lineLimit(1)
                                        if existingStock != nil {
                                            Text("已关注")
                                                .font(Theme.Typography.micro())
                                                .foregroundStyle(.secondary)
                                                .help("已关注标的保留原参数，导入时不会覆盖")
                                        }
                                    }
                                }.disabled(existingStock != nil)
                                Spacer(minLength: 12)
                                HStack(spacing: StockTableLayout.strikeSpacing) {
                                    Text(cspStrikeSummary(preset: preset, existing: existingStock))
                                        .frame(width: StockTableLayout.strikeColumnWidth, alignment: .trailing)
                                    Text(ccStrikeSummary(preset: preset, existing: existingStock))
                                        .frame(width: StockTableLayout.strikeColumnWidth, alignment: .trailing)
                                }
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            }
                        }
                    }.padding(Theme.inset)
                    if market != Market.allCases.last { Divider() }
                }
            }
            HStack {
                Button("上一步") { store.enterOnboardingOpenD() }
                    .buttonStyle(.lynxSecondary)
                Spacer()
                Button("跳过，直接进入") { store.skipOnboarding() }.buttonStyle(HoverTextButtonStyle()).foregroundStyle(.secondary)
                Button("导入并开始") { store.completeOnboarding(selectedIDs: selectedIDs) }
                    .buttonStyle(.lynxPrimary)
            }
            if store.checking {
                Text("连接检查仍在进行，完成引导后可在期权雷达页手动刷新。")
                    .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
            }
        }
    }

    private func cspStrikeSummary(preset: DefaultStockPreset, existing: WatchStock?) -> String {
        guard let existing else {
            return "≤ \(preset.defaultCSPMaxStrike) \(preset.market.currency)"
        }
        guard existing.csp.enabled else { return "未开启" }
        let strike = existing.csp.maxStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        return strike.isEmpty ? "待设置" : "≤ \(strike) \(existing.market.currency)"
    }

    private func ccStrikeSummary(preset: DefaultStockPreset, existing: WatchStock?) -> String {
        guard let existing else {
            guard let strike = preset.defaultCCMinStrike else { return "未开启" }
            return "≥ \(strike) \(preset.market.currency)"
        }
        guard existing.cc.enabled else { return "未开启" }
        let strike = existing.cc.minStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        return strike.isEmpty ? "待设置" : "≥ \(strike) \(existing.market.currency)"
    }

    private func stepTitle(_ step: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(step).font(Theme.Typography.secondary()).foregroundStyle(.secondary)
            Text(title).font(Theme.Typography.stepTitle)
            Text(detail)
                .font(Theme.Typography.secondary())
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func remainingPresetIDs(for market: Market) -> Set<String> {
        Set(DefaultWatchlist.presets.filter { preset in
            preset.market == market && !store.configuration.stocks.contains(where: { $0.id == preset.id })
        }.map(\.id))
    }

    private func groupSelection(_ market: Market) -> Binding<Bool> {
        let ids = remainingPresetIDs(for: market)
        return Binding(get: { ids.isEmpty || ids.isSubset(of: selectedIDs) }, set: { checked in
            guard !ids.isEmpty else { return }
            if checked { selectedIDs.formUnion(ids) } else { selectedIDs.subtract(ids) }
        })
    }
}
