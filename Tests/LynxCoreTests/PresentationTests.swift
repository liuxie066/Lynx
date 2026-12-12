import Foundation
import AppKit
import SwiftUI
import Testing
@testable import LynxCore
@testable import LynxApp

private func presentationResult(stocks: Int, contracts: Int, strategy: Strategy = .cc) throws -> MarketResult {
    let groups = try (0..<stocks).map { index in
        let stock = try WatchStock(market: .us, code: "STOCK\(index)")
        var group = StockResult(stock: stock, strategy: strategy)
        group.candidates = try (0..<contracts).map { offset in
            var e = evidence(strategy: strategy, id: "\(stock.id).\(offset)", shares: 50)
            e.stockID = stock.id
            return Candidate(evidence: e, policy: try policy(strategy: strategy), sellLimit: 2, fee: 3, netPremium: 97,
                             holdingYield: 0.02 - Double(offset) * 0.0001, annualYield: 0.3,
                             distance: Double(stocks - index) * 0.01, collateral: 5000, spread: 0.1)
        }
        return group
    }
    return MarketResult(market: .us, startedAt: Date(), completedAt: Date(), stocks: groups)
}

@Test func tablePresentationPreservesRankingAndExpandedHierarchy() throws {
    let result = try presentationResult(stocks: 4, contracts: 3)
    let best = result.representatives(.cc)
    let changes = [best[0].id: "上升 2 位"]
    let collapsed = OptionPresentation.rows(result: result, strategy: .cc, expanded: [], changes: changes)
    #expect(collapsed.map(\.id) == best.map(\.id))
    #expect(collapsed.map(\.rank) == [1, 2, 3, nil])
    #expect(collapsed.allSatisfy { !$0.child && $0.otherCount == 2 && $0.collateral == "50 股" })
    #expect(collapsed[0].change == "上升 2 位")
    let expanded = OptionPresentation.rows(result: result, strategy: .cc, expanded: [best[0].evidence.stockID], changes: changes)
    #expect(expanded.count == 6)
    #expect(expanded.prefix(3).map(\.id) == result.stocks[0].candidates.map(\.id))
    #expect(expanded.prefix(3).map(\.child) == [false, true, true])
    #expect(expanded[1].rank == nil && expanded[1].change == "—" && expanded[1].otherCount == 0)
    #expect(OptionPresentation.rows(result: result, strategy: .csp, expanded: [], changes: [:]).isEmpty)
}

@Test func largeExpandedTableKeepsEveryContractWithBoundedViewport() throws {
    let result = try presentationResult(stocks: 100, contracts: 60)
    let start = ContinuousClock.now
    let rows = OptionPresentation.rows(result: result, strategy: .cc, expanded: Set(result.stocks.map { $0.stock.id }), changes: [:])
    let elapsed = ContinuousClock.now - start
    #expect(rows.count == 6000)
    #expect(Set(rows.map(\.id)).count == 6000)
    #expect(rows.filter { !$0.child }.count == 100)
    #expect(rows.filter { $0.rank != nil }.count == 3)
    #expect(OptionPresentation.maxUnscrolledRows == 5)
    #expect(OptionPresentation.tableHeight(rowCount: 1) < OptionPresentation.tableHeight(rowCount: 3))
    #expect(OptionPresentation.tableHeight(rowCount: 3) < OptionPresentation.tableHeight(rowCount: 5))
    #expect(OptionPresentation.tableHeight(rowCount: 6) == OptionPresentation.tableHeight(rowCount: 5))
    #expect(OptionPresentation.tableHeight(rowCount: rows.count) == OptionPresentation.tableHeight(rowCount: 5))
    print("Presentation benchmark: 6,000 contracts, 100 stocks, \(elapsed); viewport \(OptionPresentation.tableHeight(rowCount: rows.count)) pt")
}

@Test func singleCandidateHasNoDisclosureAndEmptyResultHasNoRows() throws {
    let result = try presentationResult(stocks: 1, contracts: 1)
    let rows = OptionPresentation.rows(result: result, strategy: .cc, expanded: [result.stocks[0].stock.id], changes: [:])
    #expect(rows.count == 1 && rows[0].otherCount == 0 && !rows[0].child)
    let empty = try presentationResult(stocks: 0, contracts: 0)
    #expect(OptionPresentation.rows(result: empty, strategy: .cc, expanded: [], changes: [:]).isEmpty)
}

@Test @MainActor func cancelledNameResolutionCannotAddStockAfterDismissal() async throws {
    let store = AppStore(preview: true)
    let before = store.configuration.stocks
    let (started, signalStarted) = AsyncStream<Void>.makeStream()
    let (release, signalRelease) = AsyncStream<Void>.makeStream()
    defer { signalStarted.finish(); signalRelease.finish() }
    store.resolve = { _, market, _ in
        signalStarted.yield(())
        // Return a stock even after cancellation; the write boundary must still reject it.
        for await _ in release { break }
        return try WatchStock(market: market, code: "CANCELLED")
    }
    let task = Task { try await store.resolveAndAdd("CANCELLED", market: .us) }
    for await _ in started { break }
    task.cancel()
    signalRelease.yield(())
    do {
        _ = try await task.value
        Issue.record("Cancelled request unexpectedly succeeded")
    } catch is CancellationError { }
    #expect(store.configuration.stocks == before)
}

@Test @MainActor func nativeInputEditsCurrentStockAfterBindingChanges() throws {
    let store = AppStore(preview: true)
    let stocks = store.stocks
    #expect(stocks.count >= 2)
    let first = store.settings(stockID: stocks[0].id, strategy: .csp).maxStrike
    let second = store.settings(stockID: stocks[1].id, strategy: .csp).maxStrike
    let input = RoundedInput(placeholder: "", text: first, label: "最高行权价")
    let coordinator = input.makeCoordinator()
    let field = NSTextField()
    field.stringValue = "200"
    coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    #expect(first.wrappedValue == "200")
    coordinator.parent = RoundedInput(placeholder: "", text: second, label: "最高行权价")
    field.stringValue = "300"
    coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    #expect(second.wrappedValue == "300")
    #expect(first.wrappedValue == "200")
}

@Test func sixPageNavigationOrderIncludesDayuPlugins() {
    #expect(Page.allCases == [.options, .configuration, .plugins, .extensions, .ai, .settings])
    #expect(Page.primaryPages == [.options, .configuration, .plugins, .extensions, .ai])
    #expect(Page.options.rawValue == "期权雷达")
    #expect(Page.configuration.rawValue == "监控配置")
    #expect(Page.plugins.rawValue == "数据源")
    #expect(Page.ai.rawValue == "AI 集成")
    #expect(Page.settings.rawValue == "设置")
}

@Test @MainActor func menuBarBrandIconIsTemplateLogoImage() {
    let icon = MenuBarBrandIcon.templateImage
    #expect(icon.isTemplate)
    #expect(icon.size == NSSize(width: 18, height: 18))
    #expect(icon.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil)
}

@Test func screeningReasonsNormalizeContractNamesAndAggregateDuplicates() {
    let raw = [
        "TCH270225P340000：IV/RV 低于 1.0",
        "TCH270225P340000：IV−RV 低于 0.0",
        "TCH270225P340000：绝对 Delta 超过 0.35",
        "TCH270225P340000：IV/RV 低于 1.0",
        "hk.TCH261218P340000：账户可用现金不足覆盖 1 手 CSP",
        "TCH261218P340000：IV/RV 低于 1.0",
        "行权价与期限范围内没有合格合约",
    ]
    let groups = StockResult.groupReasons(raw)
    #expect(groups.count == 3)
    #expect(groups[0] == ScreeningReasonGroup(subject: nil, details: ["行权价与期限范围内没有合格合约"]))
    #expect(groups[1] == ScreeningReasonGroup(
        subject: "TCH261218P340000",
        details: ["账户可用现金不足覆盖 1 手 CSP", "IV/RV 低于 1.0"]
    ))
    #expect(groups[2] == ScreeningReasonGroup(
        subject: "TCH270225P340000",
        details: ["IV/RV 低于 1.0", "IV−RV 低于 0.0", "绝对 Delta 超过 0.35"]
    ))
    #expect(groups[1].formattedLine == "TCH261218P340000：账户可用现金不足覆盖 1 手 CSP；IV/RV 低于 1.0")
    #expect(StockResult.normalizeReasonSubject("us.NVDA261218P100000") == "NVDA261218P100000")
}

@Test func optionDisplayRowUsesHKDollarForHongKongStocksAndDollarForUSStocks() {
    func row(stockID: String) -> OptionDisplayRow {
        OptionDisplayRow(
            id: stockID + ".opt", symbol: "09992", child: false, spot: 134.4,
            expiry: "2027-02-25", strikeValue: 130, premiumValue: 1237,
            holdingYield: 0.05, annualYield: 0.2308, distanceValue: 0.0788,
            cash: 26000, shares: 200, change: "—", stockID: stockID
        )
    }
    #expect(row(stockID: "hk.09992").currencySymbol == "HK$")
    #expect(row(stockID: "HK.03690").currencySymbol == "HK$")
    #expect(row(stockID: "us.AAPL").currencySymbol == "$")
    #expect(row(stockID: "US.NVDA").currencySymbol == "$")
}

@Test func menuBarPresentationSelectsMarketByTimeAndExtractsTopThreePerStrategy() throws {
    let tz = TimeZone(identifier: "Asia/Shanghai")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let daytime = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 30))!
    let nighttime = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 21, minute: 30))!

    let bothStocks = [
        try WatchStock(market: .us, code: "NVDA"),
        try WatchStock(market: .hk, code: "00700")
    ]
    #expect(MenuBarPresentation.autoMarket(at: daytime, stocks: bothStocks, timeZone: tz) == .hk)
    #expect(MenuBarPresentation.autoMarket(at: nighttime, stocks: bothStocks, timeZone: tz) == .us)
    #expect(MenuBarPresentation.autoMarket(at: daytime, stocks: [bothStocks[0]], timeZone: tz) == .us)
    #expect(MenuBarPresentation.autoMarket(at: nighttime, stocks: [bothStocks[1]], timeZone: tz) == .hk)

    #expect(MenuBarPresentation.marketSelectionHint(selected: .hk, auto: .hk) == "当前时段自动显示港股")
    #expect(MenuBarPresentation.marketSelectionHint(selected: .us, auto: .hk) == "已手动切换至美股")

    let cspResult = try presentationResult(stocks: 5, contracts: 2, strategy: .csp)
    var record = MarketRecord()
    record.result = cspResult

    let topCSP = MenuBarPresentation.topCandidates(record: record, strategy: .csp)
    let topCC = MenuBarPresentation.topCandidates(record: record, strategy: .cc)
    #expect(topCSP.count == 3)
    #expect(topCSP.map(\.rank) == [1, 2, 3])
    #expect(topCC.isEmpty)
    #expect(MenuBarPresentation.totalCandidateCount(record: record, strategy: .csp) == 5)
    #expect(MenuBarPresentation.totalCandidateCount(record: record, strategy: .cc) == 0)
    #expect(MenuBarPresentation.sectionMeta(market: .us, totalCount: 5) == "Top 3 · USD")
    #expect(MenuBarPresentation.sectionMeta(market: .hk, totalCount: 2) == "2 个推荐 · HKD")
    #expect(MenuBarPresentation.sectionMeta(market: .hk, totalCount: 0) == "0 个推荐 · HKD")
    #expect(MenuBarPresentation.emptyStateText == "暂无推荐标的")

    let emptyRecord = MarketRecord()
    #expect(MenuBarPresentation.topCandidates(record: emptyRecord, strategy: .csp).isEmpty)
    #expect(MenuBarPresentation.topCandidates(record: emptyRecord, strategy: .cc).isEmpty)
}

@Test func menuBarStatusBadgeReflectsMarketAndConnectionState() throws {
    var closed = MarketRecord()
    closed.message = "休市"
    let closedBadge = MenuBarPresentation.statusBadge(
        record: closed, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    )
    #expect(closedBadge == .init(text: "休市", tone: .warning))
    #expect(OptionPresentation.statusBadge(
        record: closed, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil
    ) == .init(text: "休市", tone: .warning))

    let faultBadge = MenuBarPresentation.statusBadge(
        record: closed, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: "连接失败", hasHandshake: false
    )
    #expect(faultBadge == .init(text: "连接异常", tone: .error))

    let refreshingBadge = MenuBarPresentation.statusBadge(
        record: closed, refreshing: true, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    )
    #expect(refreshingBadge == .init(text: "刷新中", tone: .accent))

    // A bare OpenD handshake without a fresh market scan must never claim the market is open.
    let unchecked = MarketRecord()
    #expect(MenuBarPresentation.statusBadge(
        record: unchecked, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    ) == .init(text: "等待行情", tone: .neutral))
    #expect(OptionPresentation.statusBadge(
        record: unchecked, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil
    ) == .init(text: "等待行情", tone: .neutral))

    // Loaded historical or invalidated results stay marked as historical reference, never open.
    let result = try presentationResult(stocks: 1, contracts: 1, strategy: .csp)
    var historical = MarketRecord()
    historical.result = result
    historical.stale = true
    historical.message = "历史结果 · 等待刷新"
    #expect(OptionPresentation.statusBadge(
        record: historical, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil
    ) == .init(text: "历史参考", tone: .warning))
    let menuHist = MenuBarPresentation.statusBadge(
        record: historical, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    )
    #expect(menuHist.tone == .warning && menuHist.text.hasPrefix("历史参考"))

    // Incomplete scan result surfaces as incomplete warning, not open.
    var incomplete = MarketRecord()
    incomplete.result = result
    incomplete.stale = true
    incomplete.message = "数据不完整 · 查看各标的原因"
    #expect(OptionPresentation.statusBadge(
        record: incomplete, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil
    ) == .init(text: "数据不完整", tone: .warning))
    let menuIncomplete = MenuBarPresentation.statusBadge(
        record: incomplete, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    )
    #expect(menuIncomplete.tone == .warning && menuIncomplete.text.hasPrefix("数据不完整"))

    // Fresh complete scan result shows open.
    var live = MarketRecord()
    _ = live.accept(result)
    #expect(OptionPresentation.statusBadge(
        record: live, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil
    ) == .init(text: "开市", tone: .success))
    let menuLive = MenuBarPresentation.statusBadge(
        record: live, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: nil, hasHandshake: true
    )
    #expect(menuLive.tone == .success && menuLive.text.hasPrefix("开市"))
}

@Test @MainActor func mainWindowCloseUsesSavedPreferenceAndIgnoresOtherWindows() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("configuration.json")
    let initial = AppStore(preview: false, configurationURL: url)
    #expect(initial.preferences.keepInMenuBarOnClose)
    initial.preference(\.keepInMenuBarOnClose).wrappedValue = false

    let store = AppStore(preview: false, configurationURL: url)
    try #require(!store.preferences.keepInMenuBarOnClose)
    var exits = 0
    store.terminateApp = { exits += 1 }
    let main = NSWindow()
    main.isReleasedWhenClosed = false
    main.contentView = NSHostingView(rootView: WindowChromeConfigurator().environmentObject(store))
    main.contentView?.layoutSubtreeIfNeeded()
    let other = NSWindow()
    other.isReleasedWhenClosed = false
    other.title = "Lynx"
    other.close()
    await Task.yield()
    #expect(exits == 0)
    main.close()
    await Task.yield()
    #expect(exits == 1)
    #expect(!store.preferences.closeReminderShown)

    store.preference(\.keepInMenuBarOnClose).wrappedValue = true
    store.preference(\.closeReminderShown).wrappedValue = true
    let reopened = AppStore(preview: false, configurationURL: url)
    try #require(reopened.preferences.closeReminderShown)
    #expect(reopened.preferences.keepInMenuBarOnClose)
    reopened.terminateApp = { exits += 1 }
    reopened.mainWindowDidClose()
    #expect(exits == 1)
    reopened.preference(\.keepInMenuBarOnClose).wrappedValue = false
    reopened.mainWindowDidClose()
    #expect(exits == 2)
}

@Test @MainActor func mainWindowOuterFrameReachesExactMinimum1180x720() {
    _ = NSApplication.shared
    let store = AppStore(preview: true)
    let window = NSWindow(
        contentRect: NSRect(x: 60, y: 50, width: 1320, height: 820),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    defer {
        window.contentViewController = nil
        window.contentView = nil
        window.close()
    }
    let hosting = NSHostingController(rootView: RootView().environmentObject(store))
    hosting.sizingOptions = [.minSize]
    window.contentViewController = hosting
    WindowChromeConfigurator.apply(to: window)
    _ = hosting.view.fittingSize
    hosting.view.layoutSubtreeIfNeeded()
    window.updateConstraintsIfNeeded()
    window.layoutIfNeeded()
    #expect(window.minSize == MainWindowMetrics.minOuterSize)
    #expect(window.contentMinSize == MainWindowMetrics.minOuterSize)
    #expect(window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size == MainWindowMetrics.minOuterSize)

    // Resizing to the exact target minimum outer frame (1180x720) must not be inflated by the 52pt unified titlebar.
    window.setFrame(NSRect(x: 60, y: 50, width: 1180, height: 720), display: false)
    window.layoutIfNeeded()
    #expect(window.frame.size == MainWindowMetrics.minOuterSize)

    // On macOS 26+, SwiftUI enforces min-size Auto Layout constraints on programmatic offscreen setFrame as well;
    // on macOS 14–15 headless AppKit, interactive resize enforces window.minSize/contentMinSize verified above.
    if #available(macOS 26, *) {
        window.setFrame(NSRect(x: 60, y: 50, width: 900, height: 500), display: false)
        window.layoutIfNeeded()
        #expect(window.frame.size == MainWindowMetrics.minOuterSize)
    }
}

@Test func optionDisplayRowsReflectExpandedStateForChevronRefresh() throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let stock = try WatchStock(market: .us, code: "AAPL")
    var settings = StrategySettings()
    settings.enabled = true
    settings.maxStrike = "250"
    let policy = try EffectivePolicy(settings: settings, strategy: .csp, market: .us, spot: 190)
    func makeCandidate(_ id: String, yield: Double) -> Candidate {
        let e = OptionEvidence(
            id: id, stockID: stock.id, strategy: .csp, expiry: "2026-12-18", dte: 14,
            spot: 190, strike: 180, multiplier: 100, bid: 2.0, ask: 2.1, tick: 0.05,
            openInterest: 500, delta: -0.2, iv: 0.35, rv: 0.2, cnyRate: 7.2,
            earningsBlocked: false, receivedAt: now, spotObservedAt: now
        )
        return Candidate(evidence: e, policy: policy, sellLimit: 2.05, fee: 3, netPremium: 202,
                         holdingYield: yield, annualYield: yield * 20, distance: 0.05, collateral: 18000, spread: 0.05)
    }
    var row = StockResult(stock: stock, strategy: .csp)
    row.candidates = [makeCandidate("us.AAPL-1", yield: 0.015), makeCandidate("us.AAPL-2", yield: 0.010)]
    let result = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [row])

    let collapsed = OptionPresentation.rows(result: result, strategy: .csp, expanded: [], changes: [:])
    #expect(collapsed.count == 1)
    #expect(collapsed[0].isExpanded == false)
    #expect(collapsed[0].otherCount == 1)

    let expanded = OptionPresentation.rows(result: result, strategy: .csp, expanded: [stock.id], changes: [:])
    #expect(expanded.count == 2)
    #expect(expanded[0].isExpanded == true)
    #expect(expanded[1].child == true)
    #expect(expanded[1].isExpanded == false)
}

@Test @MainActor func healthyMarketBadgeAndUnifiedOpenDStatusStayConsistent() throws {
    let result = try presentationResult(stocks: 1, contracts: 1, strategy: .csp)
    var healthy = MarketRecord()
    _ = healthy.accept(result)

    // Another market's connectionFault must not override a healthy fresh live market's badge.
    #expect(OptionPresentation.statusBadge(
        record: healthy, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: "港股超时"
    ) == .init(text: "开市", tone: .success))
    let menuHealthy = MenuBarPresentation.statusBadge(
        record: healthy, refreshing: false, preview: false,
        futuPluginEnabled: true, connectionFault: "港股超时", hasHandshake: false
    )
    #expect(menuHealthy.tone == .success && menuHealthy.text.hasPrefix("开市"))

    // Unified OpenD display handles preview and disabled states cleanly.
    let previewStore = AppStore(preview: true)
    #expect(previewStore.openDStatusDisplay.text == "界面预览 · 离线数据")
    #expect(previewStore.openDStatusDisplay.tone == .neutral)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-status-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let liveStore = AppStore(preview: false, configurationURL: dir.appendingPathComponent("configuration.json"))
    liveStore.setFutuPluginEnabled(false)
    #expect(liveStore.openDStatusDisplay.text == "OpenD 插件已停用")
    #expect(liveStore.openDStatusDisplay.tone == .neutral)
}

@Test func defaultElevationProfileMaintainsMonotonicHierarchyAndEnergyConservation() {
    let profile = Theme.elevation
    #expect(profile == .lynxDefault)

    // Level 0 (flat) emits zero shadows and zero rim highlight.
    #expect(profile.synthesizeLayers(for: .flat, isDark: false).isEmpty)
    #expect(profile.synthesizeLayers(for: .flat, isDark: true).isEmpty)
    #expect(profile.topRimOpacity(for: .flat, isDark: true) == 0)

    // Raised tiers strictly increase in maximum vertical reach and blur radius.
    let raised: [ElevationLevel] = [.control, .card, .stickyChrome, .floating]
    for isDark in [false, true] {
        var previousMaxY: CGFloat = 0
        var previousMaxRadius: CGFloat = 0
        for level in raised {
            let layers = profile.synthesizeLayers(for: level, isDark: isDark)
            let spec = profile.spec(for: level)
            #expect(layers.count == spec.layerCount)
            #expect(layers.count >= 2)

            // Within each stack: y and radius strictly expand, while per-layer opacity monotonically softens.
            for index in 1..<layers.count {
                #expect(layers[index].y > layers[index - 1].y)
                #expect(layers[index].radius > layers[index - 1].radius)
                #expect(layers[index].opacity <= layers[index - 1].opacity)
            }

            // Exact Porter-Duff composite opacity conservation: 1 - prod(1 - alpha_i) == targetAlpha.
            let expectedAlpha = isDark ? spec.darkTotalAlpha : spec.lightTotalAlpha
            let composite = ElevationProfile.compositeOpacity(of: layers)
            #expect(abs(composite - expectedAlpha) < 1e-9)

            // Across tiers: spatial reach expands strictly from control -> card -> stickyChrome -> floating.
            let maxY = layers.last?.y ?? 0
            let maxRadius = layers.last?.radius ?? 0
            #expect(maxY > previousMaxY)
            #expect(maxRadius > previousMaxRadius)
            previousMaxY = maxY
            previousMaxRadius = maxRadius
        }
    }
}

@Test func elevationProfileAdaptsDarkModeHighContrastAndScrollIntensity() {
    let profile = Theme.elevation

    // Light tint inherits cool graphite blue hue; dark tint uses pure black with stronger grounding.
    #expect(profile.lightTint.blue > profile.lightTint.red)
    #expect(profile.darkTint == .hex(0x000000))

    let lightCard = ElevationProfile.compositeOpacity(of: profile.synthesizeLayers(for: .card, isDark: false))
    let darkCard = ElevationProfile.compositeOpacity(of: profile.synthesizeLayers(for: .card, isDark: true))
    #expect(darkCard > lightCard)

    // Dark mode adds subtle top rim highlight on raised bordered surfaces; light mode and high contrast omit it.
    #expect(profile.topRimOpacity(for: .card, isDark: true) > 0)
    #expect(profile.topRimOpacity(for: .card, isDark: false) == 0)
    #expect(profile.topRimOpacity(for: .card, isDark: true, increasedContrast: true) == 0)

    // High contrast scales diffuse shadows down predictably so borders lead.
    let highContrastCard = ElevationProfile.compositeOpacity(
        of: profile.synthesizeLayers(for: .card, isDark: false, increasedContrast: true)
    )
    #expect(abs(highContrastCard - lightCard * profile.increasedContrastScale) < 1e-9)

    // Sticky toolbar intensity modulates smoothly from 0 (resting flush) to full scrolled shadow.
    #expect(profile.synthesizeLayers(for: .stickyChrome, isDark: false, intensity: 0).isEmpty)
    let halfSticky = profile.synthesizeLayers(for: .stickyChrome, isDark: false, intensity: 0.5)
    let fullSticky = profile.synthesizeLayers(for: .stickyChrome, isDark: false, intensity: 1.0)
    #expect(halfSticky.count == fullSticky.count)
    #expect(halfSticky.map(\.radius) == fullSticky.map(\.radius))
    #expect(abs(ElevationProfile.compositeOpacity(of: halfSticky) - ElevationProfile.compositeOpacity(of: fullSticky) * 0.5) < 1e-9)
}

@Test @MainActor func configurationPageFitsMinimumWindowWithoutHorizontalOverflow() {
    let sidebarWidth: CGFloat = 216
    let legacyScrollbarWidth: CGFloat = 15
    let availableAtMinWindow = MainWindowMetrics.minOuterSize.width - sidebarWidth
    let availableWithLegacyScrollbar = availableAtMinWindow - legacyScrollbarWidth

    // ConfigTableLayout must fit inside the 1180pt minimum window even with a 15pt persistent scrollbar,
    // preventing centered ScrollView overflow from shifting the page's left margin relative to other tabs.
    #expect(ConfigTableLayout.minimumPageWidth <= availableWithLegacyScrollbar)

    // Verify real SwiftUI layout of ConfigurationPage at the tightest viewport width (949pt).
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-config-width-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = AppStore(preview: true, configurationURL: dir.appendingPathComponent("configuration.json"))
    store.page = .configuration
    let view = VStack(alignment: .leading, spacing: Theme.gap) {
        ConfigurationPage()
    }
    .padding(.horizontal, Theme.pageInset)
    .environmentObject(store)
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: availableWithLegacyScrollbar, height: 800)
    hosting.layoutSubtreeIfNeeded()
    #expect(hosting.fittingSize.width <= availableWithLegacyScrollbar)
}

@Test @MainActor func radarFitsMinimumWindowWithPersistentScrollbars() throws {
    let store = AppStore(preview: true)
    store.market = .hk
    let sidebarWidth: CGFloat = 216
    let scrollbar: CGFloat = 17
    let viewport = MainWindowMetrics.minOuterSize.width - sidebarWidth - scrollbar
    for count in [3, 6] {
        store.configuration.stocks = try (0..<count).map { index in
            var stock = try WatchStock(market: .hk, code: String(1000 + index))
            stock.name = "较长的港股标的名称"
            stock.csp.enabled = true
            stock.csp.maxStrike = "320"
            return stock
        }
        let card = OptionsCard(strategy: .csp)
            .padding(.horizontal, Theme.pageInset)
            .environmentObject(store)
        // fittingSize asks for the untruncated name. Propose the actual viewport to
        // exercise SwiftUI's compression priorities, including the inner table's gutter.
        let controller = NSHostingController(rootView: card)
        for width in [viewport, viewport - scrollbar] {
            let size = controller.sizeThatFits(in: NSSize(width: width, height: 600))
            #expect(size.width <= width.nextUp) // Allow one rounding step when summing fractional column widths.
        }
        if count > OptionPresentation.maxUnscrolledRows {
            // A ScrollView can itself fit even when its content overflows.
            let host = NSHostingView(rootView: card)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width <= viewport - scrollbar)
        }
        #expect(OptionPresentation.tableHeight(rowCount: count) ==
            OptionPresentation.headerHeight + CGFloat(min(count, 5)) * OptionPresentation.defaultRowHeight)
    }
}

@Test @MainActor func lynxDropdownHugsContentUpToMaxWidthAndPreservesFixedWidth() {
    func measuredWidth<V: View>(_ view: V, containerWidth: CGFloat = 600) -> CGFloat {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: containerWidth, height: 60)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.width
    }

    let shortOptions = [
        LynxDropdownOption(value: "", label: "请选择实盘账户"),
        LynxDropdownOption(value: "1", label: "富途香港 · 美股/港股 · 保证金 (***7973) · 有资产"),
        LynxDropdownOption(value: "2", label: "富途香港 · 美股/港股/新加坡/日本 · 融资融券保证金综合实盘账户 (***7973) · 有资产")
    ]

    let placeholderWidth = measuredWidth(
        LynxDropdown(
            title: "实盘账户",
            selection: .constant(""),
            options: shortOptions,
            placeholderValue: "",
            maxWidth: 380
        )
    )
    let accountWidth = measuredWidth(
        LynxDropdown(
            title: "实盘账户",
            selection: .constant("1"),
            options: shortOptions,
            placeholderValue: "",
            maxWidth: 380
        )
    )
    let longWidth = measuredWidth(
        LynxDropdown(
            title: "实盘账户",
            selection: .constant("2"),
            options: shortOptions,
            placeholderValue: "",
            maxWidth: 380
        )
    )
    let fixedWidth = measuredWidth(
        LynxDropdown(
            title: "刷新间隔",
            selection: .constant(10),
            options: [LynxDropdownOption(value: 10, label: "10 分钟")],
            fixedWidth: 130
        )
    )

    // Short and medium labels must hug content rather than expanding to the full 380pt maxWidth.
    #expect(placeholderWidth < 180)
    #expect(accountWidth > placeholderWidth)
    #expect(accountWidth < 350)
    // Overflowing labels must clamp at maxWidth instead of growing unbounded.
    #expect(longWidth <= 380.5)
    #expect(longWidth >= 375)
    // Fixed-width dropdowns keep their exact declared width.
    #expect(abs(fixedWidth - 130) <= 1.0)
}

@Test func screeningReasonBucketsClassifyAndAggregateAcrossStocks() throws {
    let meta = try WatchStock(market: .us, code: "META")
    let amd = try WatchStock(market: .us, code: "AMD")
    var metaResult = StockResult(stock: meta, strategy: .csp)
    metaResult.reasons = [
        "US.META261218P580000：绝对 Delta 超过 0.35；买卖价差过大",
        "US.META261218P560000：绝对 Delta 超过 0.35",
        "US.META261218P540000：账户可用现金不足覆盖 1 手 CSP（需 USD 54,000，扣除已有 Short Put 后可用 USD 46,200）",
        "US.META261218P520000：IV/RV 低于 1.05；IV−RV 低于 0.04"
    ]
    var amdResult = StockResult(stock: amd, strategy: .csp)
    amdResult.reasons = [
        "US.AMD261218P130000：绝对 Delta 超过 0.35"
    ]

    let buckets = StockResult.reasonBuckets(from: [metaResult, amdResult])
    #expect(buckets.first?.category == .delta)
    #expect(buckets.first?.hitCount == 3)
    #expect(buckets.first?.stocks.map(\.stockCode) == ["META", "AMD"])
    #expect(buckets.first?.stocks.first?.hitCount == 2)

    // Both IV/RV and IV-RV on the same contract collapse to 1 hit in .ivrv while preserving both details.
    let ivrvBucket = try #require(buckets.first(where: { $0.category == .ivrv }))
    #expect(ivrvBucket.hitCount == 1)
    #expect(ivrvBucket.stocks.first?.groups.first?.details.count == 2)

    let coverageBucket = try #require(buckets.first(where: { $0.category == .coverage }))
    #expect(coverageBucket.hitCount == 1)
    #expect(coverageBucket.stocks.first?.stockCode == "META")
}

@Test func optionDisplayRowCarriesInspectorDetailsAndCoverageSummary() throws {
    let stock = try WatchStock(market: .us, code: "AAPL")
    var e = evidence(strategy: .csp, id: "US.AAPL261218P180000", shares: 100)
    e.stockID = stock.id
    e.dte = 28
    e.bid = 2.36
    e.ask = 2.44
    e.delta = -0.27
    e.openInterest = nil
    e.iv = 0.284
    e.rv = 0.211
    var candidate = Candidate(
        evidence: e,
        policy: try policy(strategy: .csp),
        sellLimit: 2.40,
        fee: 4.82,
        netPremium: 235.18,
        holdingYield: 0.0131,
        annualYield: 0.246,
        distance: 0.0501,
        collateral: 18000,
        spread: 0.0333
    )
    candidate.coverageSummary = "资金可覆盖 2 手（扣除已有 Short Put 后可用 USD 46,200，需 USD 18,000）"
    candidate.coverageMaxContracts = 2
    var group = StockResult(stock: stock, strategy: .csp)
    group.candidates = [candidate]
    let marketResult = MarketResult(market: .us, startedAt: Date(), completedAt: Date(), stocks: [group])

    let rows = OptionPresentation.rows(result: marketResult, strategy: .csp, expanded: [], changes: [:])
    let row = try #require(rows.first)
    #expect(row.strategy == .csp)
    #expect(row.normalizedContractCode == "AAPL261218P180000")
    #expect(row.dte == 28)
    #expect(row.expiryDetailLabel.contains("28 DTE"))
    #expect(row.quoteDetailLabel.contains("2.36") && row.quoteDetailLabel.contains("2.44") && row.quoteDetailLabel.contains("2.4"))
    #expect(row.feeLabel == "$4.82")
    #expect(row.deltaLabel == "-0.27")
    #expect(row.openInterestLabel == "不可用")
    #expect(row.ivLabel == "28.4%" && row.rvLabel == "21.1%")
    #expect((row.ivrvRatio ?? 0) > 1.34)
    #expect(row.coverageSummary?.contains("资金可覆盖 2 手") == true)
    #expect(row.coverageMaxContracts == 2)
}

@Test func configStockFilterAndOverriddenLabelsMatchConfigurationState() throws {
    var aapl = try WatchStock(market: .us, code: "AAPL")
    aapl.name = "苹果"
    aapl.csp.enabled = true
    aapl.csp.maxStrike = "185"
    aapl.csp.maxAbsoluteDelta = "0.30"
    aapl.csp.overrides = AdvancedOverrides()
    aapl.csp.overrides?.minAnnualYield = 0.15
    aapl.csp.overrides?.maxSpread = 0.12

    var meta = try WatchStock(market: .us, code: "META")
    meta.name = "Meta"
    meta.csp.enabled = false
    meta.csp.maxStrike = ""

    var msft = try WatchStock(market: .us, code: "MSFT")
    msft.name = "微软"
    msft.csp.enabled = true
    msft.csp.maxStrike = "400"

    let stocks = [aapl, meta, msft]
    #expect(aapl.csp.overriddenLabels == ["Delta", "价差", "年化"])
    #expect(aapl.csp.overriddenLabels.count == aapl.csp.overrideCount)
    #expect(msft.csp.overriddenLabels.isEmpty)

    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .all, query: "").map(\.code) == ["AAPL", "META", "MSFT"])
    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .enabled, query: "").map(\.code) == ["AAPL", "MSFT"])
    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .missingStrike, query: "").map(\.code) == ["META"])
    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .customized, query: "").map(\.code) == ["AAPL"])
    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .all, query: "苹果").map(\.code) == ["AAPL"])
    #expect(ConfigStockFilter.filter(stocks: stocks, strategy: .csp, filter: .all, query: "msft").map(\.code) == ["MSFT"])
}

@Test func collapsedSidebarToggleLeavesGenerousClearanceFromTrafficLights() {
    #expect(MainWindowMetrics.sidebarToggleCollapsedLeading >= 92)
    #expect(
        MainWindowMetrics.collapsedTitleLeading
            >= MainWindowMetrics.sidebarToggleCollapsedLeading + MainWindowMetrics.sidebarToggleWidth + 8
    )
}

@Test func configStockFilterEmptyStateDistinguishesStatusFilterAndUnifiedSearch() throws {
    var nvda = try WatchStock(market: .us, code: "NVDA")
    nvda.name = "英伟达"
    nvda.csp.enabled = true
    nvda.csp.maxStrike = "130"
    nvda.cc.enabled = false
    nvda.cc.minStrike = "160"

    let stocks = [nvda]

    let customizedEmpty = ConfigStockFilter.emptyState(
        strategy: .cc,
        filter: .customized,
        query: "",
        allStocks: stocks
    )
    #expect(customizedEmpty.title == "暂无已自定义筛选门槛的标的")
    #expect(customizedEmpty.subtitle == nil)
    #expect(customizedEmpty.resetFilterLabel == "查看全部标的")

    let searchMiss = ConfigStockFilter.emptyState(
        strategy: .csp,
        filter: .all,
        query: "tsla",
        allStocks: stocks
    )
    #expect(searchMiss.title == "未找到匹配 “tsla” 的标的")
    #expect(searchMiss.resetFilterLabel == nil)

    let filteredSearchWithAllMatch = ConfigStockFilter.emptyState(
        strategy: .cc,
        filter: .customized,
        query: "nvda",
        allStocks: stocks
    )
    #expect(filteredSearchWithAllMatch.title == "在「已自定义」中未找到匹配 “nvda” 的标的")
    #expect(filteredSearchWithAllMatch.subtitle == "全部标的中共有 1 只匹配 “nvda”")
    #expect(filteredSearchWithAllMatch.resetFilterLabel == "在全部标的中查看（1）")

    let filteredSearchNoMatchAnywhere = ConfigStockFilter.emptyState(
        strategy: .cc,
        filter: .customized,
        query: "zzzz",
        allStocks: stocks
    )
    #expect(filteredSearchNoMatchAnywhere.title == "未找到匹配 “zzzz” 的标的")
    #expect(filteredSearchNoMatchAnywhere.subtitle == nil)
    #expect(filteredSearchNoMatchAnywhere.resetFilterLabel == nil)
}
