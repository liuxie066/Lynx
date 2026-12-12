import SwiftUI
#if canImport(LynxCore)
import LynxCore
#endif

struct OnboardingView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState<Date> private var animationStart = Date()
    @ViewState<Bool> private var animationFinished = false
    @ViewState<String?> private var hoveredID = nil
    @ViewState<Set<String>> private var selectedIDs = Set(DefaultWatchlist.presets.map(\.id))

    private var connecting: Bool { store.onboardingStep == .openD }
    private var connected: Bool { !store.preview && store.futuPluginEnabled && store.isOpenDConnected }

    var body: some View {
        GeometryReader { viewport in
            let height = viewport.size.height
            let isWelcome = store.onboardingStep == .welcome
            ZStack {
                GlacierBackdrop(welcome: isWelcome)
                if isWelcome {
                    welcome(height: height)
                } else {
                    ScrollView {
                        wizard(height: height)
                            .frame(maxWidth: .infinity)
                    }
                    .id(store.onboardingStep)
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.24), value: store.onboardingStep)
        .task {
            do {
                try await Task.sleep(for: .seconds(reduceMotion ? 0.2 : 1.5))
                animationFinished = true
            } catch { }
        }
        .onChange(of: store.onboardingStep) { _, _ in animationFinished = true }
    }

    private func welcome(height: CGFloat) -> some View {
        TimelineView(.animation(paused: animationFinished)) { timeline in
            let elapsed = animationFinished ? 1.5 : max(0, timeline.date.timeIntervalSince(animationStart))
            let size: CGFloat = height <= 760 ? 82 : 92
            VStack(spacing: 0) {
                LynxMark(elapsed: reduceMotion ? 1.5 : elapsed)
                    .frame(width: size, height: size)
                    .opacity(reduceMotion ? reveal(elapsed, from: 0) : 1)
                Text("Lynx").font(Theme.Typography.brandDisplay).tracking(-2)
                    .padding(.top, 16)
                    .opacity(reveal(elapsed, from: 0.48))
                    .offset(y: reduceMotion ? 0 : 7 * (1 - reveal(elapsed, from: 0.48)))
                Text("港美股期权卖方监控工作台")
                    .font(.system(size: 16)).tracking(0.42).foregroundStyle(Theme.onboardingSecondary)
                    .padding(.top, 12)
                    .opacity(reveal(elapsed, from: 0.65))
                VStack(spacing: 14) {
                    Button { store.enterOnboardingOpenD() } label: {
                        Text("开始配置").font(Theme.Typography.metricHero).frame(width: 134, height: 40)
                    }
                    .buttonStyle(.lynxPrimary).controlSize(.large).keyboardShortcut(.defaultAction)
                    Button("跳过，直接进入") { store.skipOnboarding() }
                        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 10, verticalPadding: 6))
                        .font(Theme.Typography.body()).foregroundStyle(Theme.onboardingSecondary)
                    saveError
                }
                .padding(.top, height <= 760 ? 32 : 44)
                .opacity(reveal(elapsed, from: 0.86))
            }
            .frame(maxWidth: 520)
            .offset(y: -height * 0.03)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                Label("本地运行 · 默认只读行情 · 不下单", systemImage: "lock")
                    .font(Theme.Typography.secondary()).foregroundStyle(Theme.onboardingSecondary)
                    .padding(.bottom, height * 0.05)
                    .opacity(reveal(elapsed, from: 1.12))
            }
        }
    }

    private func reveal(_ elapsed: Double, from start: Double) -> Double {
        if reduceMotion { return min(1, elapsed / 0.2) }
        let t = min(1, max(0, (elapsed - start) / 0.33))
        return 1 - pow(1 - t, 3)
    }

    private func wizard(height: CGFloat) -> some View {
        let compact = height <= 760
        let top = min(82, max(49, height * 0.2 - 102))
        let bottom = min(67, max(44, height * 0.17 - 82))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LynxMark().frame(width: 26, height: 26)
                Text("Lynx").font(.system(size: 22, weight: .semibold)).tracking(-0.7)
                Spacer()
                HStack(spacing: 13) {
                    step(1, "连接行情", active: connecting, done: !connecting && connected)
                    Rectangle().fill(Theme.controlBorder).frame(width: 36, height: 1)
                    step(2, "选择标的", active: !connecting)
                }
            }
            VStack(alignment: .leading, spacing: compact ? 8 : 9) {
                Text(connecting ? "连接本机 OpenD" : "选择监控标的")
                    .font(compact ? .system(size: 24, weight: .semibold) : Theme.Typography.stepTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(connecting ? "Lynx 通过本机 OpenD 读取港美股期权行情。" : "勾选要关注的标的。预设行权价可在「监控配置」中修改。")
                    .font(Theme.Typography.title(.regular)).foregroundStyle(Theme.onboardingSecondary)
            }
            .padding(.top, compact ? 27 : min(43, height * 0.045))
            .padding(.bottom, compact ? 23 : min(28, height * 0.03))
            if connecting {
                PluginsPage(onboarding: true)
                Text("Lynx 不保存富途账号密码。")
                    .font(Theme.Typography.secondary()).foregroundStyle(Theme.onboardingSecondary).padding(.top, 16)
            } else {
                stockTable(rowHeight: min(40, max(35, (height * 0.045).rounded())))
                if store.checking {
                    Text("连接检查仍在进行，完成引导后可在期权雷达页手动刷新。")
                        .font(Theme.Typography.secondary()).foregroundStyle(Theme.onboardingSecondary).padding(.top, 8)
                }
            }
            saveError
            Spacer(minLength: 18)
            actions
        }
        .frame(maxWidth: 724, minHeight: max(0, height - top - bottom))
        .padding(.top, top).padding(.bottom, bottom)
        .padding(.horizontal, 28)
    }

    private func step(_ number: Int, _ title: String, active: Bool, done: Bool = false) -> some View {
        HStack(spacing: 7) {
            Group {
                if done {
                    Image(systemName: "checkmark")
                } else {
                    Text(String(number))
                }
            }
            .font(Theme.Typography.micro(.semibold))
            .foregroundStyle(active ? Color.white : (number == 1 ? Theme.accent : .secondary))
            .frame(width: 19, height: 19)
            .background(active ? Theme.accentProminent : (number == 1 ? Theme.selection : .clear), in: Circle())
            .overlay(Circle().strokeBorder(active || number == 1 ? .clear : Theme.controlBorder))
            Text(title).font(Theme.Typography.secondary(.medium))
                .foregroundStyle(active ? Theme.accent : Theme.onboardingSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(number) 步，\(title)")
        .accessibilityValue(active ? "当前步骤" : (done ? "已连接" : ""))
    }

    @ViewBuilder private var saveError: some View {
        if let error = store.onboardingError {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.error).textSelection(.enabled).padding(.top, 10)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button("上一步") {
                if connecting { store.onboardingStep = .welcome }
                else { store.enterOnboardingOpenD() }
            }.buttonStyle(.lynxSecondary)
            Spacer()
            if connecting {
                Button { store.onboardingStep = .defaultStocks } label: {
                    Text(connected ? "下一步" : "稍后连接").frame(minWidth: connected ? 66 : 44)
                }
                .buttonStyle(connected ? .lynxPrimary : .lynxSecondary)
            } else {
                let existing = Set(store.configuration.stocks.map(\.id))
                let count = selectedIDs.subtracting(existing).count
                Text(existing.isEmpty ? "已选 \(count) 只" : "新增 \(count) 只")
                    .font(Theme.Typography.body()).monospacedDigit().foregroundStyle(Theme.onboardingSecondary)
                Button("跳过，直接进入") { store.skipOnboarding() }
                    .buttonStyle(HoverTextButtonStyle()).foregroundStyle(Theme.onboardingSecondary)
                Button("导入并开始") { store.completeOnboarding(selectedIDs: selectedIDs) }
                    .buttonStyle(.lynxPrimary)
            }
        }
        .controlSize(.large)
    }

    private func stockTable(rowHeight: CGFloat) -> some View {
        Card {
            ForEach(Market.allCases) { market in
                let presets = DefaultWatchlist.presets.filter { $0.market == market }
                let available = presets.filter { existingStock($0) == nil }
                let count = presets.count - available.filter { !selectedIDs.contains($0.id) }.count
                HStack(spacing: 10) {
                    let bindings = available.map { selection($0) }
                    Toggle(sources: bindings.isEmpty ? [.constant(true)] : bindings, isOn: \.self) {
                        Text(market.title).font(Theme.Typography.body(.semibold)).padding(.leading, 5)
                    }
                    .disabled(available.isEmpty)
                    .accessibilityLabel("\(market.title)全选")
                    Text("\(count) / \(presets.count)").font(Theme.Typography.secondary())
                        .monospacedDigit().foregroundStyle(Theme.onboardingSecondary)
                    Spacer()
                    ForEach(Strategy.allCases) { strategy in
                        StrikeHeader(strategy: strategy).frame(width: 166, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 24).frame(height: rowHeight + 1)
                .background(Theme.subtle)
                .overlay(alignment: .bottom) { RowDivider() }
                ForEach(presets) { preset in
                    stockRow(preset, height: rowHeight)
                        .background(hoveredID == preset.id ? Theme.selection : Color.clear)
                        .onHover { inside in
                            if inside { hoveredID = preset.id }
                            else if hoveredID == preset.id { hoveredID = nil }
                        }
                        .overlay(alignment: .bottom) {
                            if preset.id != presets.last?.id { RowDivider().padding(.leading, 50).padding(.trailing, 24) }
                        }
                }
            }
        }
        .toggleStyle(.checkbox).tint(Theme.accentProminent)
    }

    private func existingStock(_ preset: DefaultStockPreset) -> WatchStock? {
        store.configuration.stocks.first { $0.id == preset.id }
    }

    private func selection(_ preset: DefaultStockPreset) -> Binding<Bool> {
        Binding(get: { selectedIDs.contains(preset.id) }, set: { checked in
            if checked { selectedIDs.insert(preset.id) } else { selectedIDs.remove(preset.id) }
        })
    }

    private func stockRow(_ preset: DefaultStockPreset, height: CGFloat) -> some View {
        let existing = existingStock(preset)
        let stock = existing ?? preset.makeStock()
        let checked = existing != nil || selectedIDs.contains(preset.id)
        return Toggle(isOn: existing == nil ? selection(preset) : .constant(true)) {
            HStack(spacing: 10) {
                Text(preset.code).font(Theme.Typography.body(.semibold))
                    .frame(width: 62, alignment: .leading)
                Text(preset.name).foregroundStyle(Theme.onboardingSecondary)
                if existing != nil {
                    Text("已关注").font(Theme.Typography.micro()).foregroundStyle(Theme.onboardingSecondary)
                        .help("导入时保留已有参数")
                }
                Spacer()
                ForEach(Strategy.allCases) { strategy in
                    strike(stock, strategy).frame(width: 166, alignment: .trailing)
                }
            }
            .font(Theme.Typography.body())
            .padding(.leading, 5)
            .opacity(checked ? 1 : 0.55)
            .frame(height: height).contentShape(Rectangle())
        }
        .disabled(existing != nil)
        .padding(.horizontal, 24)
    }

    @ViewBuilder private func strike(_ stock: WatchStock, _ strategy: Strategy) -> some View {
        let settings = stock[strategy]
        let value = (strategy == .csp ? settings.maxStrike : settings.minStrike).trimmingCharacters(in: .whitespacesAndNewlines)
        if !settings.enabled || value.isEmpty {
            Text(settings.enabled ? "待设置" : "未开启")
                .font(Theme.Typography.secondary()).foregroundStyle(Theme.onboardingSecondary)
        } else {
            HStack(spacing: 5) {
                Text(strategy == .csp ? "≤" : "≥").foregroundStyle(Theme.onboardingSecondary)
                Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).help(value)
                Text(stock.market.currency).font(Theme.Typography.micro()).foregroundStyle(Theme.onboardingSecondary)
                    .frame(width: 26, alignment: .trailing)
            }
        }
    }
}

private struct StrikeHeader: View {
    let strategy: Strategy
    @ViewState<Bool> private var showingHelp = false

    var body: some View {
        let title = "\(strategy.rawValue) \(strategy.requiredStrikeLabel)"
        Button { showingHelp.toggle() } label: {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "questionmark.circle")
            }
            .frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 2, verticalPadding: 0))
        .font(Theme.Typography.secondary(.medium)).foregroundStyle(Theme.onboardingSecondary)
        .accessibilityLabel("查看\(title)说明")
        .popover(isPresented: $showingHelp) {
            VStack(alignment: .leading, spacing: 8) {
                Text(strategy == .csp ? "CSP · 接货上限" : "CC · 卖出下限").font(Theme.Typography.title())
                Text(strategy == .csp
                    ? "限定你愿意接货的最高价，实际不超过现价。"
                    : "限定你愿意卖出的最低价，不低于现价。开启实盘持仓校验时，还须不低于持仓平均成本 × 1.02。")
                    .font(Theme.Typography.body()).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }.frame(width: 246, alignment: .leading).padding(16)
        }
    }
}
