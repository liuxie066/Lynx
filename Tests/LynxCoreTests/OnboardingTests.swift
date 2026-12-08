import Foundation
import Testing
import LynxCore
@testable import LynxApp

@Test func onboardingPreferencesThreeStates() throws {
    for completed: Bool? in [nil, false, true] {
        var pref = Preferences(); pref.onboardingCompleted = completed
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(pref)) == pref)
    }
    #expect(try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8)).onboardingCompleted == nil)
}

@Test func defaultWatchlistEnablesCSPAndCCWithDefaultStrikes() throws {
    #expect(DefaultWatchlist.presets.count == 10)
    #expect(Set(DefaultWatchlist.presets.map(\.id)).count == 10)
    #expect(!DefaultWatchlist.presets.contains { $0.id == "us.TIGR" })
    let cspOnlyIDs = Set(DefaultWatchlist.presets.filter { $0.defaultCCMinStrike == nil }.map(\.id))
    #expect(cspOnlyIDs == ["us.GOOGL", "us.SPY"])
    for preset in DefaultWatchlist.presets {
        let stock = preset.makeStock()
        #expect(stock.csp.enabled)
        let cspMax = try #require(Double(stock.csp.maxStrike))
        #expect(cspMax > 0)
        #expect(stock.csp.minStrike.isEmpty && stock.cc.maxStrike.isEmpty)
        for strategy in Strategy.allCases {
            #expect(stock[strategy].validationMessage(for: strategy) == nil)
            #expect(stock[strategy].minDTE == "7")
            #expect(stock[strategy].maxDTE == String(stock.market.defaultMaxDTE))
        }
        if let expectedCCMin = preset.defaultCCMinStrike {
            #expect(stock.cc.enabled && stock.cc.minStrike == expectedCCMin)
            let ccMin = try #require(Double(stock.cc.minStrike))
            #expect(ccMin >= cspMax)
            let midpoint = (cspMax + ccMin) / 2
            let cspPolicy = try EffectivePolicy(settings: stock.csp, strategy: .csp, market: stock.market, spot: midpoint)
            #expect(cspPolicy.maxStrike == cspMax && cspPolicy.minStrike == cspMax * 0.80)
            let ccPolicy = try EffectivePolicy(settings: stock.cc, strategy: .cc, market: stock.market, spot: midpoint)
            #expect(ccPolicy.minStrike == ccMin && abs(ccPolicy.maxStrike - ccMin * 1.20) < 1e-9)
        } else {
            #expect(!stock.cc.enabled && stock.cc.minStrike.isEmpty)
            let cspPolicy = try EffectivePolicy(settings: stock.csp, strategy: .csp, market: stock.market, spot: cspMax)
            #expect(cspPolicy.maxStrike == cspMax && cspPolicy.minStrike == cspMax * 0.80)
        }
    }
}

@MainActor private func withOnboardingStore(_ body: (AppStore, URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("configuration.json")
    try body(AppStore(preview: false, configurationURL: url), url)
}

@Test @MainActor func freshOnboardingSurvivesIncidentalSaveAndOldUsersStayQuiet() throws {
    try withOnboardingStore { store, url in
        #expect(store.showingOnboarding)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        var pref = store.preferences; pref.closeReminderShown = true; store.setPreferences(pref)
        #expect(AppStore(preview: false, configurationURL: url).showingOnboarding)
        var old = AppConfiguration(); old.preferences = Preferences()
        try ConfigurationFile(url: url).save(old)
        let upgraded = AppStore(preview: false, configurationURL: url)
        #expect(!upgraded.showingOnboarding && upgraded.preferences.onboardingCompleted == nil)
        #expect(AppStore(preview: false, configurationURL: url, resetOnboarding: true).showingOnboarding)
    }
}

@Test @MainActor func damagedConfigurationWinsOverResetAndSettingsReopen() throws {
    try withOnboardingStore { _, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("broken".utf8); try original.write(to: url)
        let store = AppStore(preview: false, configurationURL: url, resetOnboarding: true)
        store.reopenOnboarding()
        #expect(!store.showingOnboarding && store.storageError != nil)
        store.completeOnboarding(selectedIDs: Set(DefaultWatchlist.presets.map(\.id)))
        #expect(try Data(contentsOf: url) == original)
    }
}

@Test @MainActor func atomicImportFailureRetainsWizardAndRollsBackThenRetries() throws {
    try withOnboardingStore { store, url in
        // A directory in place of the JSON makes atomic file replacement fail.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(store.showingOnboarding && store.onboardingError != nil)
        #expect(store.configuration.stocks.isEmpty && store.preferences.onboardingCompleted == false)
        try FileManager.default.removeItem(at: url)
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(!store.showingOnboarding && store.onboardingError == nil)
        let saved = try ConfigurationFile(url: url).load()
        #expect(saved.stocks.count == 1 && saved.preferences?.onboardingCompleted == true)
        #expect(store.page == .configuration && !store.refreshing)
    }
}

@Test @MainActor func importIsIdempotentAndSettingsReopenPreservesPageAndMarket() throws {
    try withOnboardingStore { store, _ in
        var stock = try WatchStock(market: .us, code: "NVDA")
        stock.cc.minStrike = "987"; stock.csp.maxStrike = "42"
        try store.insertStock(stock)
        store.page = .settings; store.market = .hk
        store.reopenOnboarding()
        store.applyScheduledMarketSwitchIfNeeded(now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(store.market == .hk)
        store.lastHandshake = Date()
        store.completeOnboarding(selectedIDs: ["us.NVDA", "us.PDD"])
        #expect(store.configuration.stocks.first == stock)
        #expect(store.configuration.stocks.count == 2)
        #expect(store.page == .settings && store.market == .hk && !store.refreshing)
        store.reopenOnboarding(); store.skipOnboarding()
        #expect(store.page == .settings && store.market == .hk && !store.refreshing)
    }
}

@Test @MainActor func explicitSkipNeverRefreshesAndCheckingCompletionDoesNotPromiseRefresh() throws {
    try withOnboardingStore { store, _ in
        try store.insertStock(DefaultWatchlist.presets[0].makeStock())
        store.lastHandshake = Date()
        store.skipOnboarding()
        #expect(store.page == .options && !store.refreshing)
    }
    try withOnboardingStore { store, _ in
        store.lastHandshake = Date(); store.checking = true
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(store.page == .options && !store.refreshing && !store.showingOnboarding)
    }
}

@Test @MainActor func connectedCompletionRefreshesAndAgentRefreshStillWorksDuringWizard() async throws {
    try withOnboardingStore { store, _ in
        store.lastHandshake = Date()
        store.scan = { _, _, _ in .closed("休市") }
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(store.page == .options && store.refreshing)
        store.stop()
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.insertStock(DefaultWatchlist.presets[0].makeStock())
    store.scan = { _, _, _ in .closed("休市") }
    let response = await store.agentHandle(Data(#"{"command":"refresh","arguments":{}}"#.utf8))
    let json = try JSONSerialization.jsonObject(with: response) as! [String: Any]
    #expect(json["ok"] as? Bool == true)
    #expect(store.showingOnboarding && store.refreshing)
    store.stop()
}

@Test @MainActor func previewOnboardingDoesNotSaveOrLaunchOrChangeLocalPath() throws {
    try withOnboardingStore { _, url in
        let store = AppStore(preview: true, configurationURL: url, resetOnboarding: true)
        #expect(store.showingOnboarding)
        store.setCustomOpenDAppPath("/fake/path")
        store.launchOpenDApp(); store.startOpenDInstall(); store.checkLatestOpenDRelease()
        #expect(store.futuPlugin.customAppPath == nil && !store.installingOpenD && !store.checkingOpenDRelease)
        store.completeOnboarding(selectedIDs: ["hk.09992"])
        #expect(!store.showingOnboarding && !FileManager.default.fileExists(atPath: url.path))
    }
}

@Test @MainActor func resultWriteFailureDoesNotUndoSuccessfulConfigurationCommit() throws {
    try withOnboardingStore { store, url in
        try FileManager.default.createDirectory(at: store.resultsURL, withIntermediateDirectories: true)
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(!store.showingOnboarding && store.storageError == nil && store.historyError != nil)
        #expect(try ConfigurationFile(url: url).load().preferences?.onboardingCompleted == true)
    }
}

private func onboardingBaseline(_ market: Market, contract: String) throws -> MarketRecord {
    let stock = try WatchStock(market: market, code: market == .us ? "AAPL" : "00700")
    var row = StockResult(stock: stock, strategy: .cc)
    row.candidates = [try rankedCandidate(contract, yield: 0.02, distance: 0.1, strategy: .cc)]
    var record = MarketRecord()
    _ = record.accept(MarketResult(market: market, startedAt: Date(), completedAt: Date(), stocks: [row]))
    return record
}

@Test @MainActor func onboardingImportInvalidatesOnlyAddedMarketsAndPersistsNotificationReset() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)
    try store.insertStock(DefaultWatchlist.presets[0].makeStock())
    let us = try onboardingBaseline(.us, contract: "old")
    let hk = try onboardingBaseline(.hk, contract: "hk-old")
    store.records = ["us": us, "hk": hk]
    store.page = .settings
    store.reopenOnboarding()
    // A running scan must be cancelled when its input stock list changes.
    store.scan = { _, _, _ in try await Task.sleep(for: .seconds(30)); return .closed("unexpected") }
    store.refresh()
    #expect(store.refreshing)
    store.completeOnboarding(selectedIDs: ["us.PDD"])
    #expect(store.record(.us).stale && store.record(.us).baseline.isEmpty)
    #expect(store.records["hk"] == hk)
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    for command in ["recommendations", "status"] {
        let request = try JSONSerialization.data(withJSONObject: ["command": command, "arguments": ["market": "us"]])
        let response = await store.agentHandle(request)
        let json = try JSONSerialization.jsonObject(with: response) as! [String: Any]
        let data = json["data"] as! [String: Any]
        if command == "status" {
            let markets = data["markets"] as! [String: Any]
            #expect((markets["us"] as! [String: Any])["stale"] as? Bool == true)
        } else { #expect(data["stale"] as? Bool == true) }
    }
    let reopened = AppStore(preview: false, configurationURL: url)
    #expect(reopened.record(.us).baseline.isEmpty)
    var next = try #require(onboardingBaseline(.us, contract: "new").result)
    // The first new complete result establishes the notification baseline.
    #expect(reopened.records["us"]?.accept(next).isEmpty == true)
    next.completedAt = Date()
    #expect(reopened.records["us"]?.accept(next).isEmpty == true)
}

@Test @MainActor func onboardingNoAdditionsOrFailedSaveKeepRecordsUnchanged() throws {
    try withOnboardingStore { store, url in
        try store.insertStock(DefaultWatchlist.presets[0].makeStock())
        store.records["us"] = try onboardingBaseline(.us, contract: "old")
        let original = store.records
        store.reopenOnboarding()
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(store.records == original)
        store.reopenOnboarding(); store.skipOnboarding()
        #expect(store.records == original)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let configuration = store.configuration
        store.reopenOnboarding()
        store.completeOnboarding(selectedIDs: ["us.PDD"])
        #expect(store.records == original && store.configuration == configuration)
        #expect(store.showingOnboarding && store.onboardingError != nil)
    }
}

@Test @MainActor func onboardingCompletionSelectsImportedMarketButSkipAndRevisitPreserveMarket() throws {
    // 2026-12-08 12:00 Beijing: empty watchlists default to HK.
    let noon = ISO8601DateFormatter().date(from: "2026-12-08T04:00:00Z")!
    try withOnboardingStore { _, url in
        let store = AppStore(preview: false, configurationURL: url, autoSelectMarket: true, now: noon)
        #expect(store.market == .hk)
        store.completeOnboarding(selectedIDs: ["us.NVDA"], now: noon)
        #expect(store.market == .us && store.page == .configuration)
        store.market = .hk; store.reopenOnboarding()
        store.completeOnboarding(selectedIDs: ["us.PDD"], now: noon)
        #expect(store.market == .hk)
    }
    try withOnboardingStore { store, _ in
        store.market = .hk
        store.skipOnboarding()
        #expect(store.market == .hk)
    }
}

@Test @MainActor func onboardingCompletionWhileCheckingRoutesToOptionsMatchingFooterCopy() throws {
    try withOnboardingStore { store, _ in
        store.checking = true
        store.lastHandshake = nil
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        #expect(store.showingOnboarding == false)
        #expect(store.page == .options)
    }
}

@Test @MainActor func recoverableHistoryWriteErrorClearsAfterSuccessfulSave() throws {
    try withOnboardingStore { store, _ in
        try FileManager.default.createDirectory(at: store.resultsURL, withIntermediateDirectories: true)
        store.saveResults()
        #expect(store.historyError != nil)
        try FileManager.default.removeItem(at: store.resultsURL)
        store.saveResults()
        #expect(store.historyError == nil)
    }
}
