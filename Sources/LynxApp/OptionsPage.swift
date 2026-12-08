import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

struct OptionsPage: View {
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
        HStack(spacing: 16) {
            MarketPicker()
            Spacer(minLength: 16)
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
                }
                .help(store.refreshing ? store.progress : record.message)

                if let result = record.result {
                    let showStaleSuffix = record.stale && badge.text != "历史参考"
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text("上次成功 \(result.completedAt.formatted(date: .omitted, time: .shortened))\(showStaleSuffix ? " · 历史参考" : "")")
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(record.stale ? Theme.warning : .secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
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
            }

            Button(store.refreshing ? "刷新中…" : "立即刷新") { store.refresh() }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(store.refreshing || store.preview)
                .help("刷新两个市场的行情（⌘R）")
        }
        ForEach(Strategy.allCases) { strategy in OptionsCard(strategy: strategy) }
        Text(
            store.checkAccountCoverage
                ? "手续费为估算，以实际账户收费为准。已开启实盘资金与持仓覆盖校验（只读查询，自动扣除已有空头期权占用）。"
                : "手续费为估算，以实际账户收费为准。仅做一手期权行情分析，不验证真实账户资金或持仓。"
        )
        .font(Theme.Typography.secondary())
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct OptionDisplayRow: Identifiable {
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
        if connectionFault != nil || record.message.contains("失败") || record.message.contains("异常") || record.message.contains("无法") {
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
                    name: groups[e.stockID]?.stock.name, childIndex: offset)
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
    @ViewState<CGFloat?> private var measuredTableHeight = nil
    @ViewState<String?> private var hoveredRowID = nil
    @ViewState<Bool> private var reasonsExpanded = false

    // Presentation fixtures are isolated behind --preview and never become live results.
    private func fixture(stock: WatchStock, index: Int, child: Bool) -> OptionDisplayRow {
        OptionDisplayRow(id: stock.id + (child ? "-child" : ""), symbol: stock.code, child: child,
                         spot: [189.50, 135.20, 338.40][index % 3], expiry: child ? "2026-12-25" : "2026-12-18",
                         strikeValue: strategy == .csp ? 180 : 200, premiumValue: child ? 152 : 235,
                         holdingYield: child ? 0.0084 : 0.0131, annualYield: child ? 0.121 : 0.19,
                         distanceValue: 0.0501, cash: strategy == .csp ? 18000 : nil, shares: 100,
                         change: child ? "—" : ["持平", "新增", "上升 1 位"][index % 3], stockID: stock.id,
                         rank: child ? nil : index + 1, otherCount: child ? 0 : 1, name: stock.name, childIndex: child ? 1 : 0)
    }
    var body: some View {
        let stocks = store.stocks.filter { $0[strategy].enabled }
        let record = store.record(store.market)
        let rows: [OptionDisplayRow] = store.preview ? stocks.enumerated().flatMap { index, stock in
            expanded.contains(stock.id) ? [fixture(stock: stock, index: index, child: false), fixture(stock: stock, index: index, child: true)] : [fixture(stock: stock, index: index, child: false)]
        } : record.result.map { OptionPresentation.rows(result: $0, strategy: strategy, expanded: expanded, changes: record.changes) } ?? []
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
                    DisclosureGroup(isExpanded: $reasonsExpanded) {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(reasonStocks) { stock in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(stock.stock.code)
                                            .font(Theme.Typography.secondary(.semibold))
                                            .foregroundStyle(Theme.ink)
                                        Text(stock.incomplete ? "数据不完整" : stock.candidates.isEmpty ? "无合格候选" : "其他合约筛选原因")
                                            .font(Theme.Typography.secondary())
                                            .foregroundStyle(.secondary)
                                    }
                                    ForEach(stock.groupedReasons) { group in
                                        Text(formattedReason(group))
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                    } label: {
                        Text("查看 \(reasonStocks.count) 个标的的筛选与排除原因")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Theme.inset)
                    .padding(.vertical, 12)
                }
            }
        }
    }
    private func formattedReason(_ group: ScreeningReasonGroup) -> AttributedString {
        var line = AttributedString()
        if let subject = group.subject {
            var code = AttributedString(subject)
            code.font = Theme.Typography.mono(12, weight: .medium)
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
    private func optionsTable(_ rows: [OptionDisplayRow]) -> some View {
        Table(rows) {
            TableColumn("标的 / 现价") { row in
                cell(row, alignment: .leading) {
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
                    .padding(.leading, row.child ? 24 : 16)
                }
                .background(NativeOptionRowAppearance(
                    child: row.child,
                    hovered: hoveredRowID == row.id,
                    showTopDivider: rows.first?.id != row.id,
                    rowCount: rows.count,
                    scrollable: rows.count > OptionPresentation.maxUnscrolledRows
                ) { height in
                    if measuredTableHeight.map({ abs($0 - height) > 0.5 }) ?? true {
                        measuredTableHeight = height
                    }
                })
            }.width(min: 140, ideal: 168)
            TableColumn("到期日") { row in
                cell(row) {
                    Text(row.expiryLabel)
                        .font(row.child ? Theme.Typography.secondary() : Theme.Typography.body())
                        .foregroundStyle(.secondary)
                        .help(row.expiry)
                        .accessibilityLabel(row.expiry)
                }
            }.width(min: 66, ideal: 76)
            TableColumn("行权价") { row in
                cell(row) { secondaryNumber(row.currencySymbol + row.strike, child: row.child) }
            }.width(min: 74, ideal: 84)
            TableColumn("每手净权利金") { row in
                cell(row) { heroNumber(row.currencySymbol + row.premium, font: row.child ? Theme.Typography.secondary() : (row.rank != nil ? Theme.Typography.title() : Theme.Typography.body(.semibold)), emphasized: !row.child) }
            }.width(min: 94, ideal: 104)
            TableColumn("持有期收益率") { row in
                cell(row) { heroNumber(row.yield, font: row.child ? Theme.Typography.secondary() : (row.rank != nil ? Theme.Typography.metricHero : Theme.Typography.title()), emphasized: !row.child, accent: row.rank != nil) }
            }.width(min: 86, ideal: 96)
            TableColumn("年化收益率") { row in
                cell(row) { secondaryNumber(row.annual, child: row.child) }
            }.width(min: 76, ideal: 84)
            TableColumn(strategy == .csp ? "接货折价" : "上行空间") { row in
                cell(row) { secondaryNumber(row.distance, child: row.child) }
            }.width(min: 68, ideal: 76)
            TableColumn(strategy == .csp ? "担保现金" : "担保股数") { row in
                cell(row) { secondaryNumber((row.cash == nil ? "" : row.currencySymbol) + row.collateral, child: row.child) }
            }.width(min: 92, ideal: 104)
            TableColumn("距上次推荐变化") { row in
                cell(row) {
                    let highlight = row.change == "新增" || row.change.hasPrefix("上升")
                    Text(row.change)
                        .font(Theme.Typography.secondary(highlight ? .medium : .regular))
                        .foregroundStyle(highlight ? Theme.accent : .secondary)
                }
            }.width(min: 94, ideal: 100)
            TableColumn("") { row in
                cell(row) {
                if !row.child && row.otherCount > 0 {
                    Button {
                        if expanded.contains(row.stockID) { expanded.remove(row.stockID) } else { expanded.insert(row.stockID) }
                    } label: {
                        Image(systemName: expanded.contains(row.stockID) ? "chevron.down" : "chevron.right")
                            .font(Theme.Typography.micro(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                        .accessibilityLabel("\(expanded.contains(row.stockID) ? "收起" : "展开") \(row.symbol) 的 \(row.otherCount) 个其他候选")
                        .accessibilityValue(expanded.contains(row.stockID) ? "已展开" : "已收起")
                        .help("\(row.otherCount) 个其他合格候选")
                }
                }
            }.width(24)
        }.tableStyle(.inset).alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden).background(Theme.panel)
            .font(Theme.Typography.body())
            .frame(height: measuredTableHeight ?? OptionPresentation.tableHeight(rowCount: rows.count))
            .onChange(of: rows.count) { _, _ in measuredTableHeight = nil }
            .accessibilityLabel("\(store.market.title) \(strategy.rawValue) 合约")
    }
    private func toggleExpand(_ stockID: String) {
        if expanded.contains(stockID) {
            expanded.remove(stockID)
        } else {
            expanded.insert(stockID)
        }
    }
    private func cell<Content: View>(_ row: OptionDisplayRow, alignment: Alignment = .trailing, @ViewBuilder content: () -> Content) -> some View {
        let expandable = !row.child && row.otherCount > 0
        return content()
            .frame(maxWidth: .infinity, minHeight: 68, alignment: alignment)
            .foregroundStyle(row.child ? .secondary : Theme.ink)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    hoveredRowID = row.id
                } else if hoveredRowID == row.id {
                    hoveredRowID = nil
                }
            }
            .onTapGesture {
                if expandable { toggleExpand(row.stockID) }
            }
    }
    private func heroNumber(_ value: String, font: Font, emphasized: Bool, accent: Bool = false) -> some View {
        Text(value)
            .font(font)
            .foregroundStyle(accent ? Theme.ink : (emphasized ? Theme.ink : .secondary))
            .monospacedDigit()
            .contentTransition(.numericText())
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    private func secondaryNumber(_ value: String, child: Bool) -> some View {
        Text(value)
            .font(child ? Theme.Typography.secondary() : Theme.Typography.body())
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .contentTransition(.numericText())
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    @ViewBuilder private func emptyState(stocks: [WatchStock], record: MarketRecord) -> some View {
        if stocks.isEmpty {
            EmptyState(symbol: "slider.horizontal.3", title: "尚无已启用标的", detail: "添加关注股票，并开启 \(strategy.rawValue) 后开始分析。")
            Button("前往监控配置") { store.page = .configuration }.buttonStyle(.bordered)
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

// Color the native row, including intercell gaps, rather than each SwiftUI cell.
private struct NativeOptionRowAppearance: NSViewRepresentable {
    let child: Bool
    let hovered: Bool
    let showTopDivider: Bool
    let rowCount: Int
    let scrollable: Bool
    let onMeasuredHeight: (CGFloat) -> Void
    func makeNSView(context: Context) -> RowProbe { RowProbe() }
    func updateNSView(_ view: RowProbe, context: Context) {
        view.child = child
        view.hovered = hovered
        view.showTopDivider = showTopDivider
        view.rowCount = rowCount
        view.scrollable = scrollable
        view.onMeasuredHeight = onMeasuredHeight
        view.applyAppearance()
    }
    final class RowProbe: NSView {
        private static let dividerIdentifier = NSUserInterfaceItemIdentifier("LynxRowTopDivider")
        var child = false
        var hovered = false
        var showTopDivider = false
        var rowCount = 0
        var scrollable = false
        var onMeasuredHeight: ((CGFloat) -> Void)?
        private var lastReportedHeight: CGFloat = 0
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyAppearance()
        }
        override func layout() {
            super.layout()
            applyAppearance()
        }
        func applyAppearance() {
            var ancestor = superview
            var row: NSTableRowView?
            while let current = ancestor {
                if let currentRow = current as? NSTableRowView { row = currentRow }
                if let table = current as? NSTableView {
                    let rowColor: Color = hovered ? Theme.hoverFill : (child ? Theme.subtle : Theme.panel)
                    let color = NSColor(rowColor)
                    if row?.backgroundColor != color { row?.backgroundColor = color }
                    if let row {
                        for subview in row.subviews where String(describing: type(of: subview)).contains("Separator") {
                            if !subview.isHidden { subview.isHidden = true }
                        }
                        let divider: NSBox
                        if let existing = row.subviews.first(where: { $0.identifier == Self.dividerIdentifier }) as? NSBox {
                            divider = existing
                        } else {
                            let box = NSBox()
                            box.identifier = Self.dividerIdentifier
                            box.boxType = .custom
                            box.borderWidth = 0
                            box.fillColor = NSColor(Theme.divider)
                            box.autoresizingMask = [.width, .maxYMargin]
                            row.addSubview(box)
                            divider = box
                        }
                        divider.frame = NSRect(x: 0, y: 0, width: row.bounds.width, height: 1)
                        divider.isHidden = !showTopDivider
                    }
                    let spacing = NSSize(width: 8, height: 0)
                    if table.intercellSpacing != spacing { table.intercellSpacing = spacing }
                    if !table.gridStyleMask.isEmpty {
                        table.gridStyleMask = []
                    }
                    if let scrollView = table.enclosingScrollView {
                        if scrollView.borderType != .noBorder { scrollView.borderType = .noBorder }
                        if scrollView.drawsBackground { scrollView.drawsBackground = false }
                        if scrollView.hasVerticalScroller != scrollable {
                            scrollView.hasVerticalScroller = scrollable
                        }
                        let elasticity: NSScrollView.Elasticity = scrollable ? .automatic : .none
                        if scrollView.verticalScrollElasticity != elasticity {
                            scrollView.verticalScrollElasticity = elasticity
                        }
                    }
                    for (index, column) in table.tableColumns.enumerated() {
                        if !(column.headerCell is ReferenceHeaderCell) {
                            column.headerCell = ReferenceHeaderCell(textCell: column.title)
                            table.headerView?.needsDisplay = true
                        }
                        if let header = column.headerCell as? ReferenceHeaderCell {
                            header.numeric = index != 0
                        }
                    }
                    if let header = table.headerView, header.frame.height != OptionPresentation.headerHeight {
                        var frame = header.frame
                        frame.size.height = OptionPresentation.headerHeight
                        header.frame = frame
                    }
                    let visibleRows = min(table.numberOfRows, OptionPresentation.maxUnscrolledRows)
                    if visibleRows > 0 {
                        let bottomY = table.rect(ofRow: visibleRows - 1).maxY
                        if bottomY > 0 {
                            let headerH = table.headerView?.frame.height ?? OptionPresentation.headerHeight
                            let target = ceil(bottomY + headerH)
                            if abs(target - lastReportedHeight) > 0.5 {
                                lastReportedHeight = target
                                let callback = onMeasuredHeight
                                DispatchQueue.main.async { callback?(target) }
                            }
                        }
                    }
                    return
                }
                ancestor = current.superview
            }
        }
    }
}

private final class ReferenceHeaderCell: NSTableHeaderCell {
    var numeric = false
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSColor(Theme.subtle).setFill()
        cellFrame.fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = numeric ? .right : .left
        let text = NSAttributedString(string: stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ])
        var rect = cellFrame.insetBy(dx: 8, dy: 0)
        if !numeric { rect.origin.x += 16; rect.size.width -= 16 }
        rect.origin.y += max(0, (cellFrame.height - text.size().height) / 2)
        text.draw(in: rect)
    }
}
