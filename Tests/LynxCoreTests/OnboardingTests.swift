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

@Test func defaultWatchlistHasValidAutomaticCCAndNoInventedCSPCap() throws {
    #expect(DefaultWatchlist.presets.count == 8)
    #expect(Set(DefaultWatchlist.presets.map(\.id)).count == 8)
    for preset in DefaultWatchlist.presets {
        let stock = preset.makeStock()
        #expect(stock.cc.enabled && !stock.csp.enabled)
        #expect(stock.cc.minStrike.isEmpty && stock.cc.maxStrike.isEmpty && stock.csp.maxStrike.isEmpty)
        for strategy in Strategy.allCases {
            #expect(stock[strategy].validationMessage(for: strategy) == nil)
            #expect(stock[strategy].minDTE == "7")
            #expect(stock[strategy].maxDTE == String(stock.market.defaultMaxDTE))
        }
        let policy = try EffectivePolicy(settings: stock.cc, strategy: .cc, market: stock.market, spot: 100)
        #expect(policy.minStrike == 100 && policy.maxStrike == 120)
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
        store.completeOnboarding(selectedIDs: ["us.AAPL"])
        #expect(store.showingOnboarding && store.onboardingError != nil)
        #expect(store.configuration.stocks.isEmpty && store.preferences.onboardingCompleted == false)
        try FileManager.default.removeItem(at: url)
        store.completeOnboarding(selectedIDs: ["us.AAPL"])
        #expect(!store.showingOnboarding && store.onboardingError == nil)
        let saved = try ConfigurationFile(url: url).load()
        #expect(saved.stocks.count == 1 && saved.preferences?.onboardingCompleted == true)
        #expect(store.page == .configuration && !store.refreshing)
    }
}

@Test @MainActor func importIsIdempotentAndSettingsReopenPreservesPageAndMarket() throws {
    try withOnboardingStore { store, _ in
        var stock = try WatchStock(market: .us, code: "AAPL")
        stock.cc.minStrike = "987"; stock.csp.maxStrike = "42"
        try store.insertStock(stock)
        store.page = .settings; store.market = .hk
        store.reopenOnboarding()
        store.applyScheduledMarketSwitchIfNeeded(now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(store.market == .hk)
        store.lastHandshake = Date()
        store.completeOnboarding(selectedIDs: ["us.AAPL", "us.NVDA"])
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
        store.completeOnboarding(selectedIDs: ["us.AAPL"])
        #expect(store.page == .options && !store.refreshing && !store.showingOnboarding)
    }
}

@Test @MainActor func connectedCompletionRefreshesAndAgentRefreshStillWorksDuringWizard() async throws {
    try withOnboardingStore { store, _ in
        store.lastHandshake = Date()
        store.scan = { _, _, _ in .closed("休市") }
        store.completeOnboarding(selectedIDs: ["us.AAPL"])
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
        store.completeOnboarding(selectedIDs: ["us.AAPL"])
        #expect(!store.showingOnboarding && store.storageError == nil && store.historyError != nil)
        #expect(try ConfigurationFile(url: url).load().preferences?.onboardingCompleted == true)
    }
}
