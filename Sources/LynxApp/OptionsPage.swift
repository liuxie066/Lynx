import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

struct OptionsToolbarControls: View {
    @EnvironmentObject private var store: AppStore

    private var statusBadge: MenuBarPresentation.StatusBadge {
        OptionPresentation.statusBadge(
            record: store.record(store.market),
            refreshing: store.refreshing,
            progress: store.progress,
            preview: store.preview,
            futuPluginEnabled: store.futuPluginEnabled,
            connectionFault: store.connectionFault
        )
    }

    private func color(for tone: MenuBarPresentation.Tone) -> Color {
        switch tone {
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.error
        case .accent: return Theme.accent
        case .neutral: return .secondary
        }
    }

    private var cadenceText: String {
        let minutes = store.preferences.refreshMinutes
        if minutes <= 0 { return "手动刷新" }
        if minutes == 60 { return "每 1 小时刷新" }
        return "每 \(minutes) 分钟刷新"
    }

    var body: some View {
        let record = store.record(store.market)
        let badge = statusBadge
        let badgeColor = color(for: badge.tone)
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    if store.refreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(badgeColor).frame(width: 6, height: 6)
                    }
                    Text(badge.text)
                        .font(Theme.Typography.secondary(.medium))
                        .foregroundStyle(badge.tone == .error || badge.tone == .warning ? badgeColor : .secondary)
                        .lineLimit(1)
                }
                .help(store.refreshing ? store.progress : record.message)

                if let result = record.result {
                    let showStaleSuffix = record.stale && badge.text != "历史参考"
                    let displayTime = record.lastSuccess ?? result.completedAt
                    let timeLabel = (record.lastSuccess != nil || result.complete) ? "上次成功" : "上次尝试"
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text("\(timeLabel) \(displayTime.formatted(date: .omitted, time: .shortened))\(showStaleSuffix ? " · 历史参考" : "")")
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(record.stale ? Theme.warning : .secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(1)
                } else if !record.message.isEmpty && !store.refreshing {
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text(record.message)
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text("·")
                    .foregroundStyle(.quaternary)
                Text(cadenceText)
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            let hasEnabledStocks = store.configuration.stocks.contains { $0.csp.enabled || $0.cc.enabled }
            Button(store.refreshing ? "刷新中…" : "立即刷新") { store.refresh() }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
                .disabled(store.refreshing || store.preview || !store.futuPluginEnabled || !store.canSave || !hasEnabledStocks)
                .help("刷新两个市场的行情（⌘R）")
        }
    }
}

struct OptionsPage: View {
    var body: some View {
        ForEach(Strategy.allCases) { strategy in OptionsCard(strategy: strategy) }
    }
}

struct OptionDisplayRow: Identifiable, Equatable {
    let id: String
    let symbol: String
    let child: Bool
    let spot: Double
    let expiry: String
    let strikeValue: Double
    let premiumValue: Double
    let holdingYield: Double
    let annualYield: Double
    let distanceValue: Double
    let cash: Double?
    let shares: Int?
    let change: String
    var stockID: String = ""
    var explanation: String = ""
    var rank: Int? = nil
    var otherCount = 0
    var name: String? = nil
    var childIndex = 0
    var isExpanded = false
    var strategy: Strategy = .csp
    var dte: Int? = nil
    var bid: Double? = nil
    var ask: Double? = nil
    var sellLimit: Double? = nil
    var fee: Double? = nil
    var spreadValue: Double? = nil
    var deltaValue: Double? = nil
    var openInterest: Int? = nil
    var ivValue: Double? = nil
    var rvValue: Double? = nil
    var coverageSummary: String? = nil
    var coverageMaxContracts: Int? = nil
    // Format only cells requested by Table, rather than every off-screen contract.
    private func money(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(2))) }
    var price: String { money(spot) }
    var strike: String { money(strikeValue) }
    var premium: String { money(premiumValue) }
    var yield: String { percent(holdingYield) }
    var annual: String { percent(annualYield) }
    var distance: String { percent(distanceValue) }
    var collateral: String { cash.map(money) ?? shares.map { "\($0) 股" } ?? "不可用" }
    var currencySymbol: String { stockID.lowercased().hasPrefix("hk.") ? "HK$" : "$" }
    var normalizedContractCode: String { StockResult.normalizeReasonSubject(id) }
    var expiryDetailLabel: String {
        if let dte { return "\(expiry) (\(dte) DTE)" }
        return expiry
    }
    var quoteDetailLabel: String {
        guard let bid, let ask else { return "不可用" }
        let pair = "\(currencySymbol)\(money(bid)) / \(currencySymbol)\(money(ask))"
        if let sellLimit {
            return "\(pair)（限价 \(currencySymbol)\(money(sellLimit))）"
        }
        return pair
    }
    var spreadLabel: String { spreadValue.map(percent) ?? "不可用" }
    var feeLabel: String { fee.map { currencySymbol + money($0) } ?? "不可用" }
    var deltaLabel: String {
        deltaValue.map { String(format: "%.2f", $0) } ?? "不可用"
    }
    var openInterestLabel: String {
        openInterest.map { $0.formatted(.number) } ?? "不可用"
    }
    var ivLabel: String? { ivValue.map { String(format: "%.1f%%", $0 * 100) } }
    var rvLabel: String? { rvValue.map { String(format: "%.1f%%", $0 * 100) } }
    var ivrvRatio: Double? {
        guard let iv = ivValue, let rv = rvValue, rv > 0 else { return nil }
        return iv / rv
    }
    var expiryLabel: String {
        let parts = expiry.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else { return expiry }
        return "\(month)月\(day)日"
    }
}

// Keep presentation linear in the visible contracts; the native Table owns scrolling/reuse.
enum OptionPresentation {
    static func statusBadge(
        record: MarketRecord,
        refreshing: Bool,
        progress: String = "",
        preview: Bool,
        futuPluginEnabled: Bool,
        connectionFault: String?
    ) -> MenuBarPresentation.StatusBadge {
        if preview { return .init(text: "离线预览", tone: .neutral) }
        if refreshing { return .init(text: progress.isEmpty ? "刷新中" : progress, tone: .accent) }
        if !futuPluginEnabled { return .init(text: "插件已停用", tone: .neutral) }
        let thisMarketFault = record.message.contains("失败") || record.message.contains("异常") || record.message.contains("无法")
        let healthyLiveMarket = record.result != nil && !record.stale
        if thisMarketFault || (connectionFault != nil && !healthyLiveMarket) {
            return .init(text: "连接异常", tone: .error)
        }
        if record.message.contains("休市") {
            return .init(text: "休市", tone: .warning)
        }
        if record.message.contains("数据不完整") {
            return .init(text: "数据不完整", tone: .warning)
        }
        if record.result != nil && !record.stale {
            return .init(text: "开市", tone: .success)
        }
        if record.result != nil {
            return .init(text: "历史参考", tone: .warning)
        }
        return .init(text: "等待行情", tone: .neutral)
    }

    static func rows(result: MarketResult, strategy: Strategy, expanded: Set<String>, changes: [String: String]) -> [OptionDisplayRow] {
        let groups = Dictionary(result.stocks.filter { $0.strategy == strategy }.map { ($0.stock.id, $0) }, uniquingKeysWith: { first, _ in first })
        return result.representatives(strategy).enumerated().flatMap { rank, best in
            let candidates = groups[best.evidence.stockID]?.candidates ?? [best]
            return (expanded.contains(best.evidence.stockID) ? candidates : [best]).enumerated().map { offset, candidate in
                let e = candidate.evidence
                return OptionDisplayRow(id: candidate.id, symbol: String(e.stockID.dropFirst(3)), child: offset > 0,
                    spot: e.spot, expiry: e.expiry, strikeValue: e.strike, premiumValue: candidate.netPremium,
                    holdingYield: candidate.holdingYield, annualYield: candidate.annualYield, distanceValue: candidate.distance,
                    cash: strategy == .csp ? candidate.collateral : nil, shares: e.multiplier,
                    change: offset > 0 ? "—" : changes[candidate.id] ?? "—", stockID: e.stockID, explanation: candidate.explanation,
                    rank: offset == 0 && rank < 3 ? rank + 1 : nil, otherCount: offset == 0 ? max(0, candidates.count - 1) : 0,
                    name: groups[e.stockID]?.stock.name, childIndex: offset,
                    isExpanded: offset == 0 && expanded.contains(best.evidence.stockID),
                    strategy: strategy, dte: e.dte, bid: e.bid, ask: e.ask, sellLimit: candidate.sellLimit,
                    fee: candidate.fee, spreadValue: candidate.spread, deltaValue: e.delta,
                    openInterest: e.openInterest, ivValue: e.iv, rvValue: e.rv,
                    coverageSummary: candidate.coverageSummary, coverageMaxContracts: candidate.coverageMaxContracts)
            }
        }
    }
    static let maxUnscrolledRows = 5
    static let headerHeight: CGFloat = 36
    static let defaultRowHeight: CGFloat = 76
    static func tableHeight(rowCount: Int, rowHeight: CGFloat = defaultRowHeight) -> CGFloat {
        let visible = min(max(0, rowCount), maxUnscrolledRows)
        guard visible > 0 else { return headerHeight }
        return CGFloat(visible) * rowHeight + headerHeight + 8
    }
}

struct OptionsCard: View {
    @EnvironmentObject private var store: AppStore
    let strategy: Strategy
    @ViewState<Set<String>> private var expanded = []
    @ViewState<String?> private var hoveredRowID = nil
    @ViewState<Bool> private var reasonsExpanded = false
    @ViewState<ScreeningReasonCategory?> private var selectedReasonCategory = nil

    // Presentation fixtures are isolated behind --preview and never become live results.
    private func fixture(stock: WatchStock, index: Int, child: Bool) -> OptionDisplayRow {
        let rank: Int? = (!child && index < 3) ? index + 1 : nil
        let expiry = child ? "2026-12-25" : "2026-12-18"
        let strike: Double = strategy == .csp ? 180 : 200
        let contractID = "\(stock.market.rawValue.uppercased()).\(stock.code)\(child ? "261225" : "261218")\(strategy == .csp ? "P" : "C")\(Int(strike * 1000))"
        return OptionDisplayRow(id: contractID, symbol: stock.code, child: child,
                         spot: [189.50, 135.20, 338.40][index % 3], expiry: expiry,
                         strikeValue: strike, premiumValue: child ? 152 : 235,
                         holdingYield: child ? 0.0084 : 0.0131, annualYield: child ? 0.121 : 0.19,
                         distanceValue: 0.0501, cash: strategy == .csp ? 18000 : nil, shares: 100,
                         change: child ? "—" : ["持平", "新增", "上升 1 位"][index % 3], stockID: stock.id,
                         explanation: child ? "离线预览示例 · 同标的其他合格候选" : "离线预览示例 · 按持有期净收益率 0.2% 分档排序",
                         rank: rank, otherCount: child ? 0 : 1, name: stock.name, childIndex: child ? 1 : 0,
                         isExpanded: !child && expanded.contains(stock.id),
                         strategy: strategy, dte: child ? 35 : 28, bid: child ? 1.54 : 2.36, ask: child ? 1.60 : 2.44,
                         sellLimit: child ? 1.57 : 2.40, fee: 4.82, spreadValue: child ? 0.0382 : 0.0333,
                         deltaValue: strategy == .csp ? -0.27 : 0.24, openInterest: 4820,
                         ivValue: 0.284, rvValue: 0.211)
    }
    var body: some View {
        let stocks = store.stocks.filter { $0[strategy].enabled }
        let record = store.record(store.market)
        let rows: [OptionDisplayRow] = if stocks.isEmpty {
            []
        } else if store.preview {
            stocks.enumerated().flatMap { index, stock in
                expanded.contains(stock.id) ? [fixture(stock: stock, index: index, child: false), fixture(stock: stock, index: index, child: true)] : [fixture(stock: stock, index: index, child: false)]
            }
        } else {
            record.result.map { OptionPresentation.rows(result: $0, strategy: strategy, expanded: expanded, changes: record.changes) } ?? []
        }
        Card {
            StrategyHeader(strategy: strategy, detail: "\(rows.filter { $0.rank != nil }.count) 个推荐 · \(stocks.count) 个已启用标的 · \(store.market.currency)")
            Divider()
            if !rows.isEmpty {
                optionsTable(rows)
                if rows.count > OptionPresentation.maxUnscrolledRows {
                    Text("\(rows.count) 条合约 · 在表格内滚动查看")
                        .font(Theme.Typography.micro()).foregroundStyle(.secondary).padding(.horizontal, Theme.inset).padding(.vertical, 8)
                }
            } else {
                emptyState(stocks: stocks, record: record)
            }
            if !store.preview, let result = record.result {
                let reasonStocks = result.stocks.filter { $0.strategy == strategy && !$0.reasons.isEmpty }
                if !reasonStocks.isEmpty {
                    Divider()
                    ScreeningReasonsSection(
                        reasonStocks: reasonStocks,
                        expanded: $reasonsExpanded,
                        selectedCategory: $selectedReasonCategory
                    )
                }
            }
        }
    }
    private func optionsTable(_ rows: [OptionDisplayRow]) -> some View {
        let scrollable = rows.count > OptionPresentation.maxUnscrolledRows
        return VStack(spacing: 0) {
            optionsTableHeader
            Divider().overlay(Theme.divider)
            if scrollable {
                ScrollView(.vertical) {
                    optionsTableRows(rows)
                }
                .frame(height: CGFloat(OptionPresentation.maxUnscrolledRows) * OptionPresentation.defaultRowHeight)
            } else {
                optionsTableRows(rows)
            }
        }
        .background(Theme.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(store.market.title) \(strategy.rawValue) 合约")
    }

    private var optionsTableHeader: some View {
        HStack(spacing: 8) {
            headerCell("标的 / 现价", minWidth: 136, alignment: .leading)
            headerCell("到期日", minWidth: 62)
            headerCell("行权价", minWidth: 68)
            headerCell("每手净权利金", minWidth: 88)
            headerCell("持有期收益率", minWidth: 84)
            headerCell("年化收益率", minWidth: 72)
            headerCell(strategy == .csp ? "接货折价" : "上行空间", minWidth: 64)
            headerCell(strategy == .csp ? "担保现金" : "担保股数", minWidth: 86)
            headerCell("距上次推荐变化", minWidth: 96)
            Color.clear.frame(width: 24, height: 1)
        }
        .padding(.horizontal, 16)
        .frame(height: OptionPresentation.headerHeight)
        .background(Theme.subtle)
    }

    private func headerCell(_ title: String, minWidth: CGFloat, alignment: Alignment = .trailing) -> some View {
        Text(title)
            .font(Theme.Typography.secondary(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(minWidth: minWidth, maxWidth: .infinity, alignment: alignment)
    }

    private func optionsTableRows(_ rows: [OptionDisplayRow]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                optionRowView(row)
                if index < rows.count - 1 {
                    Divider().overlay(Theme.divider)
                }
            }
        }
    }

    private func toggleExpand(_ stockID: String) {
        if expanded.contains(stockID) {
            expanded.remove(stockID)
        } else {
            expanded.insert(stockID)
        }
    }

    private func optionRowView(_ row: OptionDisplayRow) -> some View {
        let highlight = row.change == "新增" || row.change.hasPrefix("上升")
        let expandable = !row.child && row.otherCount > 0
        let rowExpanded = row.isExpanded || expanded.contains(row.stockID)
        let isInspected = store.inspectedOption?.id == row.id
        let rowBg: Color = isInspected
            ? Theme.selection
            : (hoveredRowID == row.id ? Theme.hoverFill : (row.child ? Theme.subtle : Theme.panel))
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let rank = row.rank {
                        Text("#\(rank)")
                            .font(Theme.Typography.micro(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("推荐第 \(rank) 位")
                    }
                    Text(row.child ? "其他候选 \(row.childIndex)" : row.symbol)
                        .font(row.child ? Theme.Typography.secondary() : (row.rank != nil ? Theme.Typography.title() : Theme.Typography.body(.semibold)))
                        .foregroundStyle(row.child ? .secondary : Theme.ink)
                }
                Text(row.child ? "同标的 · \(row.symbol)" : [row.name, row.currencySymbol + row.price].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.Typography.micro())
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .help(row.explanation)
            .padding(.leading, row.child ? 12 : 0)
            .frame(minWidth: 136, maxWidth: .infinity, alignment: .leading)

            Text(row.expiryLabel)
                .font(row.child ? Theme.Typography.secondary() : Theme.Typography.body())
                .foregroundStyle(.secondary)
                .help(row.expiry)
                .accessibilityLabel(row.expiry)
                .frame(minWidth: 62, maxWidth: .infinity, alignment: .trailing)

            secondaryNumber(row.currencySymbol + row.strike, child: row.child)
                .frame(minWidth: 68, maxWidth: .infinity, alignment: .trailing)

            heroNumber(
                row.currencySymbol + row.premium,
                font: row.child ? Theme.Typography.secondary() : (row.rank != nil ? Theme.Typography.title() : Theme.Typography.body(.semibold)),
                emphasized: !row.child
            )
            .frame(minWidth: 88, maxWidth: .infinity, alignment: .trailing)

            heroNumber(
                row.yield,
                font: row.child ? Theme.Typography.secondary() : (row.rank != nil ? Theme.Typography.metricHero : Theme.Typography.title()),
                emphasized: !row.child,
                accent: row.rank != nil
            )
            .frame(minWidth: 84, maxWidth: .infinity, alignment: .trailing)

            secondaryNumber(row.annual, child: row.child)
                .frame(minWidth: 72, maxWidth: .infinity, alignment: .trailing)

            secondaryNumber(row.distance, child: row.child)
                .frame(minWidth: 64, maxWidth: .infinity, alignment: .trailing)

            secondaryNumber((row.cash == nil ? "" : row.currencySymbol) + row.collateral, child: row.child)
                .frame(minWidth: 86, maxWidth: .infinity, alignment: .trailing)

            Text(row.change)
                .font(Theme.Typography.secondary(highlight ? .medium : .regular))
                .foregroundStyle(highlight ? Theme.accent : .secondary)
                .lineLimit(1)
                .frame(minWidth: 96, maxWidth: .infinity, alignment: .trailing)

            Group {
                if expandable {
                    Button {
                        toggleExpand(row.stockID)
                    } label: {
                        Image(systemName: rowExpanded ? "chevron.down" : "chevron.right")
                            .font(Theme.Typography.micro(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(rowExpanded ? "收起" : "展开") \(row.symbol) 的 \(row.otherCount) 个其他候选")
                    .accessibilityValue(rowExpanded ? "已展开" : "已收起")
                    .help("\(rowExpanded ? "收起" : "展开") \(row.otherCount) 个其他合格候选")
                } else {
                    Color.clear.frame(width: 24, height: 28)
                }
            }
            .frame(width: 24, alignment: .center)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: OptionPresentation.defaultRowHeight)
        .background(rowBg)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRowID = row.id
            } else if hoveredRowID == row.id {
                hoveredRowID = nil
            }
        }
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.18)) {
                if store.inspectedOption?.id == row.id {
                    store.inspectedOption = nil
                } else {
                    store.inspectedOption = row
                }
            }
        }
    }

    private func heroNumber(_ value: String, font: Font, emphasized: Bool, accent: Bool = false) -> some View {
        Text(value)
            .font(font)
            .foregroundStyle(accent ? Theme.ink : (emphasized ? Theme.ink : .secondary))
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(.numericText())
    }
    private func secondaryNumber(_ value: String, child: Bool) -> some View {
        Text(value)
            .font(child ? Theme.Typography.secondary() : Theme.Typography.body())
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(.numericText())
    }
    @ViewBuilder private func emptyState(stocks: [WatchStock], record: MarketRecord) -> some View {
        if stocks.isEmpty {
            EmptyState(symbol: "slider.horizontal.3", title: "尚无已启用标的", detail: "添加关注股票，并开启 \(strategy.rawValue) 后开始分析。")
            Button("前往监控配置") { store.page = .configuration }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
                .frame(maxWidth: .infinity).padding(.bottom, 24)
        } else if store.refreshing {
            EmptyState(symbol: "arrow.clockwise", title: "正在获取行情", detail: "完成后会在这里显示合格合约。你可以继续浏览其他页面。")
        } else if record.result != nil {
            EmptyState(symbol: "line.3.horizontal.decrease.circle", title: record.stale ? "暂无可用候选" : "本轮没有合格候选",
                       detail: "展开下方筛选原因查看详情，或在监控配置页调整参数。")
            Button("前往监控配置调整参数 →") { store.page = .configuration }
                .buttonStyle(HoverTextButtonStyle())
                .font(Theme.Typography.secondary(.medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 16)
        } else {
            EmptyState(symbol: "chart.xyaxis.line", title: "等待首次行情", detail: "登录本机 OpenD 后点击刷新，查看符合条件的合约。")
        }
    }
}

private struct ScreeningReasonsSection: View {
    let reasonStocks: [StockResult]
    @Binding var expanded: Bool
    @Binding var selectedCategory: ScreeningReasonCategory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState<ScreeningReasonCategory?> private var hoveredCategory = nil

    private var buckets: [ScreeningReasonBucket] {
        StockResult.reasonBuckets(from: reasonStocks)
    }

    private var activeBucket: ScreeningReasonBucket? {
        guard let selectedCategory else { return nil }
        return buckets.first(where: { $0.category == selectedCategory })
    }

    var body: some View {
        let allBuckets = buckets
        let maxHits = max(1, allBuckets.map(\.hitCount).max() ?? 1)
        let selected = activeBucket

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(Theme.Typography.micro(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text("查看 \(reasonStocks.count) 个标的的筛选与排除原因")
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                    if !allBuckets.isEmpty {
                        Text("· \(allBuckets.count) 类原因")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    Spacer()
                    if expanded {
                        Text("点击左侧原因筛查标的")
                            .font(Theme.Typography.micro())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("筛选与排除原因")
            .accessibilityValue(expanded ? "已展开" : "已收起")

            if expanded {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(allBuckets) { bucket in
                            let isSelected = selected?.category == bucket.category
                            let isHovered = hoveredCategory == bucket.category
                            let ratio = CGFloat(bucket.hitCount) / CGFloat(maxHits)
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                    selectedCategory = isSelected ? nil : bucket.category
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 7) {
                                        Circle()
                                            .fill(isSelected ? Theme.accent : Color.secondary.opacity(0.65))
                                            .frame(width: 5, height: 5)
                                            .accessibilityHidden(true)
                                        Text(bucket.title)
                                            .font(Theme.Typography.secondary(isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? Theme.ink : Theme.ink.opacity(0.9))
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        Text("\(bucket.hitCount) 份")
                                            .font(Theme.Typography.secondary(.medium))
                                            .monospacedDigit()
                                            .foregroundStyle(isSelected ? Theme.accent : .secondary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule(style: .continuous)
                                                .fill(Theme.segmentTrack)
                                            Capsule(style: .continuous)
                                                .fill(isSelected ? Theme.accent : Color.primary.opacity(0.32))
                                                .frame(width: max(4, geo.size.width * ratio))
                                        }
                                    }
                                    .frame(height: 3)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? Theme.selection : (isHovered ? Theme.hoverFill : .clear))
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering {
                                    hoveredCategory = bucket.category
                                } else if hoveredCategory == bucket.category {
                                    hoveredCategory = nil
                                }
                            }
                            .accessibilityLabel("\(bucket.title)，命中 \(bucket.hitCount) 份")
                        }
                    }
                    .frame(minWidth: 240, maxWidth: 340, alignment: .leading)
                    .padding(.trailing, 18)

                    Rectangle()
                        .fill(Theme.divider)
                        .frame(width: 1)
                        .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(selected.map { "已筛选 · \($0.title)" } ?? "全部排除明细")
                                .font(Theme.Typography.micro(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if selected != nil {
                                Button("清除筛选") {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                        selectedCategory = nil
                                    }
                                }
                                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 6, verticalPadding: 2))
                                .font(Theme.Typography.micro(.medium))
                                .foregroundStyle(Theme.accent)
                            }
                        }

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if let selected {
                                    ForEach(selected.stocks) { hit in
                                        stockDetailBlock(
                                            code: hit.stockCode,
                                            status: hit.incomplete ? "数据不完整" : !hit.hasCandidates ? "无合格候选" : "其他合约",
                                            groups: hit.groups
                                        )
                                    }
                                } else {
                                    ForEach(reasonStocks) { stock in
                                        stockDetailBlock(
                                            code: stock.stock.code,
                                            status: stock.incomplete ? "数据不完整" : stock.candidates.isEmpty ? "无合格候选" : "其他合约筛选原因",
                                            groups: stock.groupedReasons
                                        )
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240)
                    }
                    .padding(.leading, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, Theme.inset)
                .padding(.bottom, 16)
            }
        }
        .background(Theme.subtle)
    }

    private func stockDetailBlock(code: String, status: String, groups: [ScreeningReasonGroup]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(code)
                    .font(Theme.Typography.mono(12, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(status)
                    .font(Theme.Typography.micro())
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Text(formattedReason(group))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func formattedReason(_ group: ScreeningReasonGroup) -> AttributedString {
        var line = AttributedString()
        if let subject = group.subject {
            var code = AttributedString(subject)
            code.font = Theme.Typography.mono(11.5, weight: .medium)
            code.foregroundColor = Theme.ink
            line.append(code)
            var sep = AttributedString("：")
            sep.font = Theme.Typography.secondary()
            sep.foregroundColor = .secondary
            line.append(sep)
        }
        var detail = AttributedString(group.details.joined(separator: "；"))
        detail.font = Theme.Typography.secondary()
        detail.foregroundColor = .secondary
        line.append(detail)
        return line
    }
}

struct OptionInspectorDrawer: View {
    let row: OptionDisplayRow
    let checkAccountCoverage: Bool
    let onClose: () -> Void
    let onCopyContract: (String) -> Void
    let onGoToConfig: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let rank = row.rank {
                            Text("#\(rank)")
                                .font(Theme.Typography.micro(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.accent)
                        }
                        Text("\(row.symbol) · \(row.strategy.rawValue)")
                            .font(Theme.Typography.title())
                            .foregroundStyle(Theme.ink)
                        Text(row.child ? "其他候选" : "合约详情")
                            .font(Theme.Typography.micro(.medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Theme.selection)
                            )
                    }
                    Text(row.normalizedContractCode)
                        .font(Theme.Typography.mono(11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                .keyboardShortcut(.cancelAction)
                .help("关闭详情（Esc）")
                .accessibilityLabel("关闭合约详情")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    kpiGrid

                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("盘口与费用拆解")
                        VStack(spacing: 7) {
                            kvRow("到期日", row.expiryDetailLabel)
                            kvRow("行权价 / 现价", "\(row.currencySymbol)\(row.strike) / \(row.currencySymbol)\(row.price)")
                            kvRow("买一 / 卖一", row.quoteDetailLabel)
                            kvRow("买卖价差 / 估算手续费", "\(row.spreadLabel) · \(row.feeLabel)")
                            kvRow("Delta / 未平仓量 OI", "\(row.deltaLabel) / \(row.openInterestLabel)")
                            kvRow(row.strategy == .csp ? "担保现金" : "担保股数", (row.cash == nil ? "" : row.currencySymbol) + row.collateral)
                        }
                    }

                    if let iv = row.ivLabel, let rv = row.rvLabel, let ratio = row.ivrvRatio {
                        VStack(alignment: .leading, spacing: 7) {
                            sectionHeader("波动率溢价（IV vs RV）")
                            HStack {
                                Text("IV \(iv) · RV \(rv)")
                                    .font(Theme.Typography.secondary())
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.2f×", ratio))
                                    .font(Theme.Typography.secondary(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.accent)
                            }
                            GeometryReader { geo in
                                let normalized = min(1.0, max(0.15, (ratio - 0.6) / 1.2))
                                ZStack(alignment: .leading) {
                                    Capsule(style: .continuous).fill(Theme.segmentTrack)
                                    Capsule(style: .continuous)
                                        .fill(Theme.accent)
                                        .frame(width: geo.size.width * normalized)
                                }
                            }
                            .frame(height: 4)
                        }
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        sectionHeader(row.strategy == .csp ? "实盘资金覆盖校验（只读）" : "实盘持仓覆盖校验（只读）")
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(row.coverageSummary != nil ? Theme.success : Color.secondary.opacity(0.6))
                                .frame(width: 6, height: 6)
                                .padding(.top, 5)
                                .accessibilityHidden(true)
                            Text(coverageNoteText)
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(11)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Theme.subtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.divider, lineWidth: 0.75)
                        )
                    }

                    if !row.explanation.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            sectionHeader("排序依据")
                            Text(row.explanation)
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(11)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Theme.subtle)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Theme.divider, lineWidth: 0.75)
                                )
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    onCopyContract(row.normalizedContractCode)
                } label: {
                    Text("复制合约代码")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)

                Button(action: onGoToConfig) {
                    Text("调参 →")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
        .frame(width: 348)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.border).frame(width: 1)
        }
    }

    private var coverageNoteText: String {
        if let summary = row.coverageSummary, !summary.isEmpty {
            return summary
        }
        if checkAccountCoverage {
            return "已开启实盘覆盖校验；请点击「立即刷新」获取最新资金与持仓覆盖明细。"
        }
        return "当前为行情模拟模式（不读取真实账户资金或持仓）；可在「数据源」页按需开启只读实盘覆盖校验。"
    }

    private var kpiGrid: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                kpiCell(title: "持有期收益率", value: row.yield)
                Rectangle().fill(Theme.divider).frame(width: 1)
                kpiCell(title: "年化收益率", value: row.annual)
            }
            Divider()
            HStack(spacing: 0) {
                kpiCell(title: "每手净权利金", value: row.currencySymbol + row.premium)
                Rectangle().fill(Theme.divider).frame(width: 1)
                kpiCell(title: row.strategy == .csp ? "接货安全折价" : "上行空间", value: row.distance)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.divider, lineWidth: 1)
        )
    }

    private func kpiCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.Typography.micro())
                .foregroundStyle(.secondary)
            Text(value)
                .font(Theme.Typography.metricHero)
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.Typography.micro(.semibold))
            .foregroundStyle(.secondary)
    }

    private func kvRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(Theme.Typography.secondary())
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(Theme.Typography.secondary(.medium))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}
