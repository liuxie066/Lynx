import SwiftUI
#if canImport(LynxCore)
import LynxCore
#endif

private struct ThresholdFieldMeta: Identifiable {
    let id: String
    let title: String
    let unit: String
    let description: String
    let isPercent: Bool

    static let all: [ThresholdFieldMeta] = [
        ThresholdFieldMeta(
            id: "maxDelta",
            title: "最大绝对 Delta",
            unit: "",
            description: "限制期权被行权的近似概率上限。数值越小越保守，例如 0.35 表示 |Delta| 不超过 0.35。",
            isPercent: false
        ),
        ThresholdFieldMeta(
            id: "maxSpread",
            title: "最大价差比例",
            unit: "",
            description: "买卖价差与中间价的比值上限：(Ask − Bid) / Mid。用于过滤流动性差、滑点过大的合约。",
            isPercent: false
        ),
        ThresholdFieldMeta(
            id: "minAnnual",
            title: "最低年化收益率",
            unit: "%",
            description: "扣除估算手续费后的年化净权利金收益率下限。低于此阈值的合约会被筛除。",
            isPercent: true
        ),
        ThresholdFieldMeta(
            id: "minPrem",
            title: "最低净权利金",
            unit: "CNY",
            description: "单手合约扣除手续费后的最低净权利金（按公开汇率折算人民币），避免收益过低不划算。",
            isPercent: false
        ),
        ThresholdFieldMeta(
            id: "minIVRV",
            title: "最低 IV / RV",
            unit: "",
            description: "隐含波动率与历史波动率的比值下限。大于 1 表示当前期权定价相对历史波动偏贵，更利于卖方。",
            isPercent: false
        ),
        ThresholdFieldMeta(
            id: "minIVMinusRV",
            title: "最低 IV − RV",
            unit: "",
            description: "隐含波动率减去历史波动率的绝对差值下限（小数表示，如 0.04 = 4 个百分点），与 IV/RV 共同把关溢价空间。",
            isPercent: false
        )
    ]
}

private struct InfoPopoverButton: View {
    let title: String
    let description: String
    @ViewState<Bool> private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            Image(systemName: "info.circle")
                .font(Theme.Typography.secondary())
                .foregroundStyle(presented ? Theme.accent : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看\(title)说明")
        .accessibilityLabel("查看\(title)说明")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Theme.Typography.body(.semibold))
                Text(description)
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 270, alignment: .leading)
        }
    }
}

private func formatDecimal(_ value: Double) -> String {
    if value == value.rounded() { return String(format: "%.0f", value) }
    var text = String(format: "%.4f", value)
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text
}

struct ConfigurationPage: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<Bool> private var adding = false
    @ViewState<Bool> private var resolving = false
    @ViewState<Task<Void, Never>?> private var addTask = nil
    @ViewState<String> private var symbol = ""
    @ViewState<Bool> private var addCSPEnabled = true
    @ViewState<String> private var addCSPMinStrike = ""
    @ViewState<String> private var addCSPMaxStrike = ""
    @ViewState<Bool> private var addCCEnabled = false
    @ViewState<String> private var addCCMinStrike = ""
    @ViewState<String> private var addCCMaxStrike = ""
    @ViewState<String?> private var addError = nil
    @ViewState<UUID?> private var activeAddToken = nil
    @ViewState<WatchStock?> private var pendingDeleteStock = nil
    @ViewState<String> private var searchText = ""

    private var deleteAlertTitle: String {
        guard let stock = pendingDeleteStock else { return "删除关注标的？" }
        if let name = stock.name, !name.isEmpty {
            return "删除关注标的 \(stock.code)（\(name)）？"
        }
        return "删除关注标的 \(stock.code)？"
    }

    var body: some View {
        let marketDefaults = store.marketDefaults(store.market)
        VStack(alignment: .leading, spacing: 8) {
            Text("通用配置")
                .font(Theme.Typography.body(.semibold))
                .foregroundStyle(.secondary)
            UniversalFilterCard(market: store.market, defaults: marketDefaults) { updated in
                store.setMarketDefaults(updated, for: store.market)
            } onReset: {
                store.resetMarketDefaults(for: store.market)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Text("标的配置")
                    .font(Theme.Typography.body(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if !store.stocks.isEmpty {
                    TahoeInputContainer(height: 28) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            FocusHidingTextField(
                                placeholder: "搜索标的（代码或名称）…",
                                text: $searchText,
                                alignment: .leading,
                                monospacedDigits: false,
                                accessibilityLabel: "搜索标的（代码或名称）"
                            )
                            .font(Theme.Typography.secondary())
                            if !searchText.isEmpty {
                                let clearButton = Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help("清空搜索（Esc）")
                                .accessibilityLabel("清空搜索")
                                if !adding && pendingDeleteStock == nil {
                                    clearButton.keyboardShortcut(.cancelAction)
                                } else {
                                    clearButton
                                }
                            }
                        }
                    }
                    .frame(width: 240)
                    .onExitCommand {
                        if !searchText.isEmpty {
                            searchText = ""
                        }
                    }
                }
            }
            .padding(.top, 4)

            ForEach(Strategy.allCases) { strategy in
                ConfigurationStrategyCard(
                    strategy: strategy,
                    marketDefaults: marketDefaults,
                    searchText: searchText,
                    onRequestRemove: { pendingDeleteStock = $0 }
                )
            }
        }
        .onChange(of: store.market) { _, _ in
            searchText = ""
        }
        .sheet(isPresented: $adding) {
            addStockSheet
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { pendingDeleteStock != nil },
                set: { presented in if !presented { pendingDeleteStock = nil } }
            ),
            presenting: pendingDeleteStock
        ) { stock in
            Button("删除", role: .destructive) {
                pendingDeleteStock = nil
                store.removeStock(stock.id)
                store.showToast("已删除关注标的 \(stock.code)")
            }
            Button("取消", role: .cancel) {
                pendingDeleteStock = nil
            }
        } message: { _ in
            Text("将同时移除该标的在 CSP 与 CC 中的监控配置与自定义门槛，此操作不可撤销。如仅需暂停当前策略，关闭左侧开关即可。")
        }
        .onChange(of: adding) { _, open in
            store.isAddingStock = open || resolving
        }
        .onChange(of: resolving) { _, active in
            store.isAddingStock = adding || active
        }
        .onDisappear {
            store.isAddingStock = false
        }
        .onAppear {
            if store.pendingAddStockSheet {
                store.pendingAddStockSheet = false
                presentAddStockSheet()
            }
        }
        .onChange(of: store.pendingAddStockSheet) { _, pending in
            if pending {
                store.pendingAddStockSheet = false
                presentAddStockSheet()
            }
        }
    }

    private func presentAddStockSheet() {
        addError = nil
        symbol = ""
        addCSPEnabled = true
        addCSPMinStrike = ""
        addCSPMaxStrike = ""
        addCCEnabled = false
        addCCMinStrike = ""
        addCCMaxStrike = ""
        adding = true
    }

    private var addStockSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("添加股票").font(Theme.Typography.sheetTitle)
                Spacer()
                Text("\(store.market.title) · \(store.market.currency)")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 6) {
                Text("股票名称或代码").font(Theme.Typography.secondary(.medium))
                TahoeInputContainer(height: 36) {
                    FocusHidingTextField(
                        placeholder: store.market == .us ? "例如：NVDA、英伟达" : "例如：00700、腾讯",
                        text: $symbol,
                        alignment: .leading,
                        monospacedDigits: false,
                        disabled: resolving,
                        accessibilityLabel: "股票名称或代码"
                    )
                }
            }
            .padding(.bottom, 16)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("CSP").font(Theme.Typography.body(.semibold))
                        Text("现金担保卖出看跌").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("启用 CSP", isOn: $addCSPEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.accentProminent)
                        .controlSize(.small)
                        .disabled(resolving)
                }
                if addCSPEnabled {
                    HStack(spacing: 12) {
                        sheetStrikeField("最低行权价", placeholder: "自动", text: $addCSPMinStrike, required: false)
                        sheetStrikeField("最高行权价（接货上限）", placeholder: "必填", text: $addCSPMaxStrike, required: true)
                    }
                }
            }
            .padding(.vertical, 15)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("CC").font(Theme.Typography.body(.semibold))
                        Text("备兑卖出看涨").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("启用 CC", isOn: $addCCEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.accentProminent)
                        .controlSize(.small)
                        .disabled(resolving)
                }
                if addCCEnabled {
                    HStack(spacing: 12) {
                        sheetStrikeField("最低行权价", placeholder: "必填", text: $addCCMinStrike, required: true)
                        sheetStrikeField("最高行权价", placeholder: "自动", text: $addCCMaxStrike, required: false)
                    }
                }
            }
            .padding(.vertical, 15)

            Text("DTE 自动按市场默认填入（美股 7–60 天 / 港股 7–90 天），添加后可在列表中修改。")
                .font(Theme.Typography.micro())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
                .padding(.bottom, 16)

            if let addError {
                Text(addError)
                    .foregroundStyle(Theme.error)
                    .font(Theme.Typography.secondary())
                    .padding(.bottom, 12)
            }

            HStack(spacing: 10) {
                Spacer()
                Button("取消", role: .cancel) {
                    cancelAddStock()
                }
                .buttonStyle(.lynxSecondary)
                .keyboardShortcut(.cancelAction)
                Button(resolving ? "识别中…" : "添加") {
                    submitAddStock()
                }
                .buttonStyle(.lynxPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(resolving || symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .background {
            // Allow ⌘W to cancel and dismiss the sheet immediately, including while resolving.
            Button("关闭弹窗") { cancelAddStock() }
                .keyboardShortcut("w", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .padding(24)
        .frame(width: 440)
        .onDisappear { cancelAddStock(dismiss: false) }
    }

    private func sheetStrikeField(_ label: String, placeholder: String, text: Binding<String>, required: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                Text(label).font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                if required {
                    Text("*").font(Theme.Typography.secondary(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            TahoeInputContainer(height: 34) {
                FocusHidingTextField(
                    placeholder: placeholder,
                    text: text,
                    disabled: resolving,
                    accessibilityLabel: label
                )
                Text(store.market.currency)
                    .font(Theme.Typography.micro())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cancelAddStock(dismiss: Bool = true) {
        activeAddToken = nil
        addTask?.cancel()
        addTask = nil
        resolving = false
        if dismiss { adding = false }
    }

    private func submitAddStock() {
        var csp = StrategySettings()
        csp.enabled = addCSPEnabled
        csp.minStrike = addCSPMinStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        csp.maxStrike = addCSPMaxStrike.trimmingCharacters(in: .whitespacesAndNewlines)

        var cc = StrategySettings()
        cc.enabled = addCCEnabled
        cc.minStrike = addCCMinStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        cc.maxStrike = addCCMaxStrike.trimmingCharacters(in: .whitespacesAndNewlines)

        let query = symbol, market = store.market
        let token = UUID()
        activeAddToken = token
        addError = nil
        resolving = true
        addTask = Task {
            defer {
                if activeAddToken == token {
                    resolving = false
                    addTask = nil
                    activeAddToken = nil
                }
            }
            do {
                _ = try await store.addConfiguredStock(query: query, market: market, csp: csp, cc: cc)
                guard activeAddToken == token else { return }
                symbol = ""; addError = nil; adding = false
            } catch {
                guard activeAddToken == token else { return }
                if Task.isCancelled { adding = false }
                else { addError = error.localizedDescription }
            }
        }
    }
}

private struct UniversalFilterCard: View {
    let market: Market
    let defaults: MarketFilterDefaults
    let onChange: (MarketFilterDefaults) -> Void
    let onReset: () -> Void
    @ViewState<Bool> private var expanded = false
    @ViewState<String?> private var validationError = nil

    private var summary: String {
        let ann = formatDecimal(defaults.minAnnualYield * 100)
        return "Delta ≤ \(formatDecimal(defaults.maxAbsoluteDelta)) · 价差 ≤ \(formatDecimal(defaults.maxSpread)) · 年化 ≥ \(ann)% · 净权利金 ≥ \(formatDecimal(defaults.minNetPremiumCNY)) CNY · IV/RV ≥ \(formatDecimal(defaults.minIVRV)) · IV−RV ≥ \(formatDecimal(defaults.minIVMinusRV))"
    }

    var body: some View {
        Card {
            HStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(market.title)筛选门槛")
                        .font(Theme.Typography.title())
                    Text(expanded ? "CSP 与 CC 共用" : summary)
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                if expanded {
                    Button("恢复默认") {
                        validationError = nil
                        onReset()
                    }
                        .buttonStyle(HoverTextButtonStyle())
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(Theme.accent)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(Theme.Typography.micro(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                .help("\(expanded ? "收起" : "展开")\(market.title)筛选门槛")
                .accessibilityLabel("\(expanded ? "收起" : "展开")\(market.title)通用配置")
                .accessibilityValue(expanded ? "已展开" : "已收起")
            }
            .padding(.horizontal, Theme.inset)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
            }

            if expanded {
                Divider()
                VStack(spacing: 0) {
                    universalPairRow(
                        left: ThresholdFieldMeta.all[0], leftKeyPath: \.maxAbsoluteDelta, leftScale: 1,
                        right: ThresholdFieldMeta.all[1], rightKeyPath: \.maxSpread, rightScale: 1
                    )
                    Divider().padding(.horizontal, Theme.inset)
                    universalPairRow(
                        left: ThresholdFieldMeta.all[2], leftKeyPath: \.minAnnualYield, leftScale: 100,
                        right: ThresholdFieldMeta.all[3], rightKeyPath: \.minNetPremiumCNY, rightScale: 1
                    )
                    Divider().padding(.horizontal, Theme.inset)
                    universalPairRow(
                        left: ThresholdFieldMeta.all[4], leftKeyPath: \.minIVRV, leftScale: 1,
                        right: ThresholdFieldMeta.all[5], rightKeyPath: \.minIVMinusRV, rightScale: 1
                    )
                    if let validationError {
                        Divider().padding(.horizontal, Theme.inset)
                        Label(validationError, systemImage: "exclamationmark.circle")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(Theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.inset)
                            .padding(.vertical, 10)
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    Rectangle().fill(Theme.subtle)
                }
            }
        }
        .onChange(of: market) { _, _ in validationError = nil }
    }

    private func universalPairRow(
        left: ThresholdFieldMeta, leftKeyPath: WritableKeyPath<MarketFilterDefaults, Double>, leftScale: Double,
        right: ThresholdFieldMeta, rightKeyPath: WritableKeyPath<MarketFilterDefaults, Double>, rightScale: Double
    ) -> some View {
        HStack(spacing: 36) {
            universalFieldCell(meta: left, keyPath: leftKeyPath, scale: leftScale)
            universalFieldCell(meta: right, keyPath: rightKeyPath, scale: rightScale)
        }
        .padding(.horizontal, Theme.inset)
        .padding(.vertical, 11)
    }

    private func universalFieldCell(
        meta: ThresholdFieldMeta,
        keyPath: WritableKeyPath<MarketFilterDefaults, Double>,
        scale: Double
    ) -> some View {
        UniversalDecimalField(
            meta: meta,
            value: defaults[keyPath: keyPath],
            scale: scale,
            onCommit: { newValue in
                var updated = defaults
                updated[keyPath: keyPath] = newValue
                if let err = updated.validationMessage {
                    validationError = err
                    return false
                }
                validationError = nil
                onChange(updated)
                return true
            },
            onInvalidText: {
                validationError = "\(meta.title) 需为有效数字"
            }
        )
    }
}

private struct UniversalDecimalField: View {
    let meta: ThresholdFieldMeta
    let value: Double
    let scale: Double
    let onCommit: (Double) -> Bool
    let onInvalidText: () -> Void
    @ViewState private var draft = ""
    @FocusState private var isFocused: Bool

    private var formattedValue: String {
        formatDecimal(scale == 1 ? value : ((value * scale * 100).rounded() / 100))
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Text(meta.title).font(Theme.Typography.body())
                InfoPopoverButton(title: meta.title, description: meta.description)
            }
            Spacer(minLength: 10)
            TahoeInputContainer(height: 32) {
                TextField(isFocused ? "" : meta.title, text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.body())
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .focused($isFocused)
                    .accessibilityLabel("通用 \(meta.title)")
                    .onAppear { draft = formattedValue }
                    .onChange(of: value) { _, _ in
                        if !isFocused { draft = formattedValue }
                    }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { commitOrRevert() }
                    }
                    .onSubmit {
                        commitOrRevert()
                    }
                if !meta.unit.isEmpty {
                    Text(meta.unit)
                        .font(Theme.Typography.micro())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 116)
        }
        .frame(maxWidth: .infinity)
    }

    private func commitOrRevert() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Double(trimmed), parsed.isFinite else {
            onInvalidText()
            draft = formattedValue
            return
        }
        let stored = scale == 1 ? parsed : parsed / scale
        if onCommit(stored) {
            draft = formatDecimal(scale == 1 ? stored : ((stored * scale * 100).rounded() / 100))
        } else {
            draft = formattedValue
        }
    }
}

enum ConfigStockFilter: String, CaseIterable, Identifiable {
    case all
    case enabled
    case missingStrike
    case customized

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .enabled: return "已启用"
        case .missingStrike: return "待补行权价"
        case .customized: return "已自定义"
        }
    }

    func matches(_ stock: WatchStock, strategy: Strategy) -> Bool {
        let settings = stock[strategy]
        switch self {
        case .all: return true
        case .enabled: return settings.enabled
        case .missingStrike: return !settings.canEnable(for: strategy)
        case .customized: return settings.overrideCount > 0
        }
    }

    static func filter(
        stocks: [WatchStock],
        strategy: Strategy,
        filter: ConfigStockFilter,
        query: String
    ) -> [WatchStock] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return stocks.filter { stock in
            guard filter.matches(stock, strategy: strategy) else { return false }
            guard !trimmed.isEmpty else { return true }
            if stock.code.lowercased().contains(trimmed) { return true }
            if let name = stock.name?.lowercased(), name.contains(trimmed) { return true }
            return false
        }
    }
    struct EmptyStateDescriptor: Equatable {
        let title: String
        let subtitle: String?
        let resetFilterLabel: String?
    }

    static func emptyState(
        strategy: Strategy,
        filter: ConfigStockFilter,
        query: String,
        allStocks: [WatchStock]
    ) -> EmptyStateDescriptor {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let title: String
            switch filter {
            case .all:
                title = "没有符合条件的标的"
            case .enabled:
                title = "暂无已启用 \(strategy.rawValue) 的标的"
            case .missingStrike:
                title = "所有标的均已填写\(strategy.requiredStrikeLabel)"
            case .customized:
                title = "暂无已自定义筛选门槛的标的"
            }
            return EmptyStateDescriptor(
                title: title,
                subtitle: nil,
                resetFilterLabel: filter == .all ? nil : "查看全部标的"
            )
        }

        if filter == .all {
            return EmptyStateDescriptor(
                title: "未找到匹配 “\(trimmed)” 的标的",
                subtitle: nil,
                resetFilterLabel: nil
            )
        }

        let allMatches = Self.filter(stocks: allStocks, strategy: strategy, filter: .all, query: trimmed).count
        if allMatches > 0 {
            return EmptyStateDescriptor(
                title: "在「\(filter.title)」中未找到匹配 “\(trimmed)” 的标的",
                subtitle: "全部标的中共有 \(allMatches) 只匹配 “\(trimmed)”",
                resetFilterLabel: "在全部标的中查看（\(allMatches)）"
            )
        }
        return EmptyStateDescriptor(
            title: "未找到匹配 “\(trimmed)” 的标的",
            subtitle: nil,
            resetFilterLabel: nil
        )
    }
}

private struct ConfigurationStrategyCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let strategy: Strategy
    let marketDefaults: MarketFilterDefaults
    let searchText: String
    let onRequestRemove: (WatchStock) -> Void
    @ViewState<ConfigStockFilter> private var filter = .all

    var body: some View {
        let allStocks = store.stocks
        let filteredStocks = ConfigStockFilter.filter(
            stocks: allStocks,
            strategy: strategy,
            filter: filter,
            query: searchText
        )

        Card {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(strategy.rawValue)
                        .font(Theme.Typography.cardHeroTitle)
                        .foregroundStyle(Theme.ink)
                    Text(strategy.title)
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 16)
                if !allStocks.isEmpty {
                    filterSegmentedControl(stocks: allStocks)
                }
                Text(store.market.currency)
                    .font(Theme.Typography.secondary())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Theme.inset)
            .frame(minHeight: 52)
            Divider()

            ConfigurationHeader(strategy: strategy)
            if allStocks.isEmpty {
                EmptyState(symbol: "plus.circle", title: "还没有关注股票", detail: "添加股票并设定行权价，DTE 自动按市场默认填入。")
            } else if filteredStocks.isEmpty {
                let empty = ConfigStockFilter.emptyState(
                    strategy: strategy,
                    filter: filter,
                    query: searchText,
                    allStocks: allStocks
                )
                VStack(spacing: 6) {
                    Text(empty.title)
                        .font(Theme.Typography.body(.medium))
                        .foregroundStyle(Theme.ink)
                    if let subtitle = empty.subtitle {
                        Text(subtitle)
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.secondary)
                    }
                    if let resetLabel = empty.resetFilterLabel {
                        Button(resetLabel) {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                filter = .all
                            }
                        }
                        .buttonStyle(HoverTextButtonStyle())
                        .font(Theme.Typography.secondary(.medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            } else {
                ForEach(Array(filteredStocks.enumerated()), id: \.element.id) { index, stock in
                    ConfigurationRow(
                        code: stock.code,
                        name: stock.name,
                        market: stock.market,
                        strategy: strategy,
                        defaults: marketDefaults,
                        settings: store.settings(stockID: stock.id, strategy: strategy),
                        onRequestRemove: { onRequestRemove(stock) }
                    )
                    .contextMenu {
                        Button("删除关注标的…", role: .destructive) { onRequestRemove(stock) }
                    }
                    if index < filteredStocks.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .onChange(of: store.market) { _, _ in
            filter = .all
        }
    }

    private func filterPillButton(item: ConfigStockFilter, count: Int) -> some View {
        let active = filter == item
        let pillShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let labelColor: Color = active ? Theme.ink : .secondary
        let countColor: Color = active ? Theme.accent : Color.secondary.opacity(0.65)
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                filter = item
            }
        } label: {
            HStack(spacing: 5) {
                Text(item.title)
                    .font(Theme.Typography.secondary(active ? .medium : .regular))
                    .foregroundStyle(labelColor)
                Text("\(count)")
                    .font(Theme.Typography.micro(active ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(countColor)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                if active {
                    pillShape
                        .fill(Theme.segmentActive)
                        .lynxElevation(.control)
                        .overlay(pillShape.strokeBorder(Theme.buttonSecondaryBorder, lineWidth: 0.5))
                }
            }
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(strategy.rawValue) \(item.title)，\(count) 个标的")
    }

    private func filterSegmentedControl(stocks: [WatchStock]) -> some View {
        let trackShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 2) {
            ForEach(ConfigStockFilter.allCases) { item in
                let count = stocks.filter { item.matches($0, strategy: strategy) }.count
                filterPillButton(item: item, count: count)
            }
        }
        .padding(2)
        .background {
            trackShape
                .fill(Theme.segmentTrack)
                .overlay(trackShape.strokeBorder(Theme.border, lineWidth: 0.5))
        }
    }
}

enum ConfigTableLayout {
    static let spacing: CGFloat = 12
    static let symbolWidth: CGFloat = 108
    static let enabledWidth: CGFloat = 48
    static let inputWidth: CGFloat = 116
    static let deleteWidth: CGFloat = 28
    static let actionSpacing: CGFloat = 8
    static let customizeWidth: CGFloat = 120
    static let actionWidth: CGFloat = deleteWidth + actionSpacing + customizeWidth

    static var minimumRowWidth: CGFloat {
        symbolWidth + enabledWidth + inputWidth * 4 + actionWidth + spacing * 6
    }

    static var minimumPageWidth: CGFloat {
        minimumRowWidth + Theme.inset * 2 + 60
    }
}

private struct ConfigurationHeader: View {
    let strategy: Strategy
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: ConfigTableLayout.spacing) {
                Text("标的").frame(width: ConfigTableLayout.symbolWidth, alignment: .leading)
                Text("启用").frame(width: ConfigTableLayout.enabledWidth, alignment: .leading)
                ForEach(["最低行权价", "最高行权价", "最短 DTE", "最长 DTE"], id: \.self) { column in
                    let required = (strategy == .csp && column == "最高行权价") || (strategy == .cc && column == "最低行权价")
                    HStack(spacing: 2) {
                        Text(column)
                        if required {
                            Text("*").font(Theme.Typography.secondary(.semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Color.clear.frame(width: ConfigTableLayout.actionWidth, height: 1)
            }
            .font(Theme.Typography.secondary(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.inset)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Rectangle().fill(Theme.subtle)
            }
            Divider()
        }
    }
}

private struct ConfigurationRow: View {
    let code: String
    let name: String?
    let market: Market
    let strategy: Strategy
    let defaults: MarketFilterDefaults
    @Binding var settings: StrategySettings
    let onRequestRemove: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @ViewState<Bool> private var expanded = false
    @ViewState<Bool> private var guidedRequiredStrike = false
    @ViewState<Int> private var requiredFocusTrigger = 0
    @ViewState<String?> private var focusedField = nil

    var body: some View {
        let labels = settings.overriddenLabels
        let count = labels.count
        let canEnable = settings.canEnable(for: strategy)
        let isSwitchLocked = !settings.enabled && !canEnable
        let requiredFieldTitle = strategy.requiredStrikeLabel
        let showGuidedHint = guidedRequiredStrike && !canEnable
        let enabledBinding = Binding<Bool>(
            get: { settings.enabled },
            set: { newValue in
                if newValue && !settings.canEnable(for: strategy) {
                    guidedRequiredStrike = true
                    requiredFocusTrigger += 1
                    return
                }
                settings.enabled = newValue
                if newValue {
                    guidedRequiredStrike = false
                }
            }
        )
        let inlineMessage = settings.validationMessage(for: strategy)
            ?? (showGuidedHint ? "请先填写\(requiredFieldTitle)，填写后即可开启" : nil)

        let disabledRowOpacity: Double = colorScheme == .dark ? 0.68 : 0.55
        let lockedSwitchOpacity: Double = colorScheme == .dark ? 0.60 : 1.0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ConfigTableLayout.spacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(code).font(Theme.Typography.title()).foregroundStyle(Theme.ink)
                    if let name, !name.isEmpty {
                        Text(name).font(Theme.Typography.micro()).foregroundStyle(.secondary).lineLimit(1).help(name)
                    }
                }
                .frame(width: ConfigTableLayout.symbolWidth, alignment: .leading)
                .opacity(settings.enabled ? 1 : disabledRowOpacity)
                Toggle("启用 \(code) \(strategy.rawValue)", isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.accentProminent)
                    .controlSize(.small)
                    .disabled(isSwitchLocked)
                    .opacity(isSwitchLocked ? lockedSwitchOpacity : 1)
                    .overlay {
                        if isSwitchLocked {
                            Button {
                                guidedRequiredStrike = true
                                requiredFocusTrigger += 1
                            } label: {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("请先填写\(requiredFieldTitle)后开启")
                            .accessibilityLabel("请先填写\(requiredFieldTitle)后再开启 \(code) \(strategy.rawValue)")
                        }
                    }
                    .frame(width: ConfigTableLayout.enabledWidth, alignment: .leading)
                parameter("最低行权价", text: $settings.minStrike, showGuidedHint: showGuidedHint)
                parameter("最高行权价", text: $settings.maxStrike, showGuidedHint: showGuidedHint)
                parameter("最短 DTE", text: $settings.minDTE, showGuidedHint: showGuidedHint)
                parameter("最长 DTE", text: $settings.maxDTE, showGuidedHint: showGuidedHint)
                HStack(spacing: ConfigTableLayout.actionSpacing) {
                    DestructiveIconButton(
                        symbol: "trash",
                        help: "删除关注标的 \(code)",
                        accessibilityLabel: "删除关注标的 \(code)",
                        action: onRequestRemove
                    )
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            if labels.isEmpty {
                                Text("自定义")
                                    .font(Theme.Typography.secondary(.regular))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            } else {
                                ViewThatFits(in: .horizontal) {
                                    overrideChipsRow(labels: labels, maxVisible: 2)
                                    overrideChipsRow(labels: labels, maxVisible: 1)
                                    Text("已覆盖 \(count) 项")
                                        .font(Theme.Typography.secondary(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(Theme.Typography.disclosureChevron)
                                .foregroundStyle(count > 0 ? Theme.accent : .secondary)
                        }
                    }
                    .buttonStyle(HoverTextButtonStyle(horizontalPadding: count > 0 ? 4 : 6, verticalPadding: 3))
                    .frame(width: ConfigTableLayout.customizeWidth, alignment: .trailing)
                    .foregroundStyle(count > 0 ? Theme.accent : .secondary)
                    .help(labels.isEmpty ? "展开自定义筛选门槛" : "已覆盖：\(labels.joined(separator: "、"))")
                    .accessibilityLabel("\(code) \(strategy.rawValue) 自定义筛选门槛\(labels.isEmpty ? "" : "，已覆盖 \(labels.joined(separator: "、"))")")
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                }
                .frame(width: ConfigTableLayout.actionWidth, alignment: .trailing)
            }
            .padding(.horizontal, Theme.inset)
            .frame(minHeight: 72)

            if expanded {
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 24),
                            GridItem(.flexible(), spacing: 24),
                            GridItem(.flexible(), spacing: 24)
                        ],
                        alignment: .leading,
                        spacing: 12
                    ) {
                        deltaOverrideField
                        doubleOverrideField(meta: ThresholdFieldMeta.all[1], keyPath: \.maxSpread, fallback: defaults.maxSpread)
                        percentOverrideField(meta: ThresholdFieldMeta.all[2], keyPath: \.minAnnualYield, fallback: defaults.minAnnualYield)
                        doubleOverrideField(meta: ThresholdFieldMeta.all[3], keyPath: \.minNetPremiumCNY, fallback: defaults.minNetPremiumCNY)
                        doubleOverrideField(meta: ThresholdFieldMeta.all[4], keyPath: \.minIVRV, fallback: defaults.minIVRV)
                        doubleOverrideField(meta: ThresholdFieldMeta.all[5], keyPath: \.minIVMinusRV, fallback: defaults.minIVMinusRV)
                    }
                    Divider()
                    HStack {
                        Text("留空跟随通用配置，填写即覆盖当前标的")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("恢复跟随通用") {
                            settings.clearOverrides()
                        }
                        .buttonStyle(HoverTextButtonStyle())
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(Theme.accent)
                        .disabled(count == 0 && settings.advanced == nil)
                    }
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    Rectangle().fill(Theme.subtle)
                }
            }

            if let message = inlineMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Theme.warning)
                    .padding(.horizontal, Theme.inset)
                    .padding(.bottom, 14)
            }
        }
        .onChange(of: canEnable) { _, unlocked in
            if unlocked {
                guidedRequiredStrike = false
            }
        }
        .onDisappear {
            if settings.enabled && !settings.canEnable(for: strategy) {
                settings.enabled = false
            }
        }
    }

    private func overrideChipsRow(labels: [String], maxVisible: Int) -> some View {
        let shown = Array(labels.prefix(maxVisible))
        let overflow = max(0, labels.count - shown.count)
        let chipShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return HStack(spacing: 4) {
            ForEach(shown, id: \.self) { label in
                Text(label)
                    .font(Theme.Typography.micro(.medium))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(chipShape.fill(Theme.selection))
                    .overlay(chipShape.strokeBorder(Theme.selectionBorder, lineWidth: 0.5))
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(Theme.Typography.micro(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(chipShape.fill(Theme.segmentTrack))
            }
        }
    }

    private var deltaOverrideField: some View {
        let meta = ThresholdFieldMeta.all[0]
        let isOverridden = !settings.maxAbsoluteDelta.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(meta.title).font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                InfoPopoverButton(title: meta.title, description: meta.description)
            }
            TahoeInputContainer(highlighted: isOverridden, height: 32) {
                FocusHidingTextField(
                    placeholder: "跟随 \(formatDecimal(defaults.maxAbsoluteDelta))",
                    text: $settings.maxAbsoluteDelta,
                    weight: isOverridden ? .medium : .regular,
                    accessibilityLabel: "\(code) \(strategy.rawValue) \(meta.title)"
                )
            }
        }
    }

    private func doubleOverrideField(
        meta: ThresholdFieldMeta,
        keyPath: WritableKeyPath<AdvancedOverrides, Double?>,
        fallback: Double
    ) -> some View {
        let valueBinding = Binding<Double?>(
            get: { settings.overrides?[keyPath: keyPath] },
            set: { newValue in
                var overrides = settings.overrides ?? AdvancedOverrides()
                overrides[keyPath: keyPath] = newValue
                settings.overrides = overrides.isEmpty ? nil : overrides
                settings.advanced = nil
            }
        )
        return OverrideDecimalField(
            meta: meta,
            value: valueBinding,
            fallback: fallback,
            scale: 1,
            unit: meta.unit,
            accessibilityLabel: "\(code) \(strategy.rawValue) \(meta.title)"
        )
    }

    private func percentOverrideField(
        meta: ThresholdFieldMeta,
        keyPath: WritableKeyPath<AdvancedOverrides, Double?>,
        fallback: Double
    ) -> some View {
        let valueBinding = Binding<Double?>(
            get: { settings.overrides?[keyPath: keyPath] },
            set: { newValue in
                var overrides = settings.overrides ?? AdvancedOverrides()
                overrides[keyPath: keyPath] = newValue
                settings.overrides = overrides.isEmpty ? nil : overrides
                settings.advanced = nil
            }
        )
        return OverrideDecimalField(
            meta: meta,
            value: valueBinding,
            fallback: fallback,
            scale: 100,
            unit: "%",
            accessibilityLabel: "\(code) \(strategy.rawValue) \(meta.title)"
        )
    }

    private func parameter(_ label: String, text: Binding<String>, showGuidedHint: Bool) -> some View {
        let isRequired = (strategy == .csp && label == "最高行权价") || (strategy == .cc && label == "最低行权价")
        let placeholder: String
        if label == "最短 DTE" {
            placeholder = "\(market.defaultMinDTE)"
        } else if label == "最长 DTE" {
            placeholder = "\(market.defaultMaxDTE)"
        } else if isRequired {
            placeholder = "必填"
        } else {
            placeholder = "自动"
        }
        let isWarning = isRequired && showGuidedHint
        let isFocused = focusedField == label
        let disabledOpacity: Double = colorScheme == .dark ? 0.68 : 0.55
        return TahoeInputContainer(borderColor: isWarning ? Theme.warning : nil, height: 32) {
            RoundedInput(
                placeholder: placeholder,
                text: text,
                label: "\(code) \(strategy.rawValue) \(label)",
                borderless: true,
                focusTrigger: isRequired ? requiredFocusTrigger : 0,
                onSubmit: isRequired ? {
                    if settings.enabled && !settings.canEnable(for: strategy) {
                        settings.enabled = false
                    }
                    NSApp.keyWindow?.makeFirstResponder(nil)
                } : nil,
                onFocusChange: { focused in
                    if focused {
                        focusedField = label
                    } else {
                        if focusedField == label { focusedField = nil }
                        if isRequired {
                            if settings.enabled && !settings.canEnable(for: strategy) {
                                settings.enabled = false
                            }
                            guidedRequiredStrike = false
                        }
                    }
                }
            )
            .frame(height: 20)
            Text(label.contains("DTE") ? "天" : market.currency)
                .font(Theme.Typography.micro())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(width: ConfigTableLayout.inputWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity((settings.enabled || isFocused || isWarning) ? 1 : disabledOpacity)
    }
}

private struct OverrideDecimalField: View {
    let meta: ThresholdFieldMeta
    @Binding var value: Double?
    let fallback: Double
    let scale: Double
    let unit: String
    let accessibilityLabel: String
    @ViewState private var draft = ""
    @FocusState private var isFocused: Bool

    private var formattedValue: String {
        value.map { formatDecimal($0 * scale) } ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(meta.title).font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                InfoPopoverButton(title: meta.title, description: meta.description)
            }
            TahoeInputContainer(highlighted: value != nil, height: 32) {
                TextField(isFocused ? "" : "跟随 \(formatDecimal(fallback * scale))", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.body(value != nil ? .medium : .regular))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .focused($isFocused)
                    .accessibilityLabel(accessibilityLabel)
                    .onAppear { draft = formattedValue }
                    .onChange(of: draft) { _, raw in
                        let trimmed = raw.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty {
                            if value != nil { value = nil }
                        } else if let parsed = Double(trimmed), parsed.isFinite {
                            let stored = scale == 1 ? parsed : parsed / scale
                            if value != stored { value = stored }
                        }
                    }
                    .onChange(of: value) { _, newValue in
                        if !isFocused || newValue == nil {
                            let normalized = newValue.map { formatDecimal($0 * scale) } ?? ""
                            if draft != normalized { draft = normalized }
                        }
                    }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            let normalized = formattedValue
                            if draft != normalized { draft = normalized }
                        }
                    }
                    .onSubmit {
                        let normalized = formattedValue
                        if draft != normalized { draft = normalized }
                    }
                if !unit.isEmpty {
                    Text(unit).font(Theme.Typography.micro()).foregroundStyle(.secondary)
                }
            }
        }
    }
}
