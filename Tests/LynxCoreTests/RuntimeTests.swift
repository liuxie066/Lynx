import Foundation
import Testing
import LynxCore
@testable import LynxApp

actor ScanCounter {
    var count = 0
    func step() { count += 1 }
}
@Test @MainActor func refreshIsSingleFlightAndMarketFailuresStayIndependent() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var setting = StrategySettings(); setting.enabled = true
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = setting
    store.market = .hk; try store.addStock(code: "700")
    store.settings(stockID: "hk.00700", strategy: .cc).wrappedValue = setting
    let count = ScanCounter()
    store.scan = { _, market, stocks in
        await count.step(); try await Task.sleep(for: .milliseconds(15))
        if market == .hk { throw AnalysisError.message("fixture HK failure") }
        return .result(MarketResult(market: market, startedAt: Date(), completedAt: Date(), stocks: stocks.map { StockResult(stock: $0, strategy: .cc) }))
    }
    store.refresh(); store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await count.count == 2)
    #expect(store.record(.us).lastSuccess != nil)
    #expect(store.record(.hk).lastSuccess == nil)
    #expect(store.record(.hk).message.contains("fixture HK failure"))
    let success = store.record(.us).lastSuccess
    store.scan = { _, _, _ in throw AnalysisError.message("fixture disconnected") }
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).lastSuccess == success)
    #expect(store.record(.us).result != nil && store.record(.us).stale)
    let reopened = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    #expect(reopened.record(.us).result != nil && reopened.record(.us).stale)
}
@Test @MainActor func automaticRefreshRequiresDueAndConfigurationChangeCancelsOldResult() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var setting = StrategySettings(); setting.enabled = true
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = setting
    let count = ScanCounter()
    store.scan = { _, market, _ in await count.step(); try await Task.sleep(for: .milliseconds(40)); return .closed("fixture closed") }
    store.refresh(manual: false)
    #expect(!store.refreshing)
    var preferences = Preferences(); preferences.refreshMinutes = 10; store.setPreferences(preferences)
    let now = Date()
    store.refresh(manual: false, now: now)
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    store.refresh(manual: false, now: now.addingTimeInterval(599))
    #expect(!store.refreshing)
    #expect(await count.count == 1)
    store.refresh(manual: false, now: now.addingTimeInterval(600))
    setting.maxDTE = "30"
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = setting
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).result == nil)
    #expect(store.record(.us).baseline.isEmpty)
}
@Test @MainActor func agentWritesUseSameValidationAndRejectOutOfScopeCapabilities() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    func call(_ command: String, _ args: [String: String] = [:]) async throws -> [String: Any] {
        let result = await store.agentHandle(try JSONEncoder().encode(AgentRequest(command: command, arguments: args)))
        return try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
    }
    let invalid = try await call("strategy.set", ["market":"us","symbol":"AAPL","strategy":"CSP","enabled":"true"])
    #expect(invalid["ok"] as? Bool == false)
    #expect(!store.configuration.stocks[0].csp.enabled)
    let valid = try await call("strategy.set", ["market":"us","symbol":"AAPL","strategy":"CSP","enabled":"true","maxStrike":"200"])
    #expect(valid["ok"] as? Bool == true)
    #expect(store.configuration.stocks[0].csp.maxStrike == "200")
    let badSettings = try await call("settings.set", ["port":"22222","refreshMinutes":"3"])
    #expect(badSettings["ok"] as? Bool == false)
    #expect(store.configuration.port == 11111)
    for command in ["trade", "holdings", "fees.set"] { #expect(try await call(command)["ok"] as? Bool == false) }
    let after = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    #expect(after.configuration.stocks[0].csp.maxStrike == "200")
}
@Test func agentTransportRoundTripsAndStopsWithoutAnotherServer() async throws {
    let directory = "/tmp/lx-test-" + String(UUID().uuidString.prefix(8))
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var server: AgentServer? = try AgentServer(directory: directory) { input in input }
    let message = try JSONEncoder().encode(AgentRequest(command: "status"))
    let output = try await Task.detached { try AgentTransport.call(message, socketPath: directory + "/agent.sock") }.value
    #expect(output == message)
    #expect(throws: (any Error).self) { _ = try AgentServer(directory: directory) { $0 } }
    server?.stop(); server = nil
}

@Test @MainActor func skillInstallUpdateAndUninstallPreserveUnmanagedFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let executable = URL(fileURLWithPath: "/Applications/Lynx.app/Contents/MacOS/Lynx")
    let movedExecutable = URL(fileURLWithPath: "/Users/tester/Applications/Lynx.app/Contents/MacOS/Lynx")
    for agent in AgentSkill.allCases {
        let target = folder.appendingPathComponent(agent.rawValue)
        #expect(agent.installationState(targetFolder: target, executablePath: executable.path) == .notInstalled)

        let firstOutcome = try agent.install(executable: executable, targetFolder: target)
        #expect(firstOutcome == .installed)
        #expect(agent.installationState(targetFolder: target, executablePath: executable.path) == .upToDate)

        let skillPath = target.appendingPathComponent("SKILL.md")
        let original = try String(contentsOf: skillPath, encoding: .utf8)
        #expect(original.contains("--agent") && original.contains("managed-by-lynx-v1"))
        #expect(original.contains("checkAccountCoverage"))

        // Re-running install when already up to date is a no-op with clear outcome.
        let noopOutcome = try agent.install(executable: executable, targetFolder: target)
        #expect(noopOutcome == .alreadyUpToDate)

        // Detect outdated template content when executable path still matches.
        let outdatedContent = original.replacingOccurrences(of: "autoUpdateWindow", with: "legacyWindow")
        try outdatedContent.write(to: skillPath, atomically: true, encoding: .utf8)
        #expect(agent.installationState(targetFolder: target, executablePath: executable.path) == .needsUpdate(.contentChanged))
        #expect(agent.installationStatus(targetFolder: target, executablePath: executable.path) == "有可用更新 · 技能内容已更新")
        let contentUpdateOutcome = try agent.install(executable: executable, targetFolder: target)
        #expect(contentUpdateOutcome == .updated(.contentChanged))
        #expect(agent.installationState(targetFolder: target, executablePath: executable.path) == .upToDate)

        // Detect App relocation when executable path changes.
        #expect(agent.installationState(targetFolder: target, executablePath: movedExecutable.path) == .needsUpdate(.appPathChanged))
        #expect(agent.installationStatus(targetFolder: target, executablePath: movedExecutable.path) == "有可用更新 · App 位置已变化")
        let pathUpdateOutcome = try agent.install(executable: movedExecutable, targetFolder: target)
        #expect(pathUpdateOutcome == .updated(.appPathChanged))
        #expect(agent.installationState(targetFolder: target, executablePath: movedExecutable.path) == .upToDate)

        try Data("keep".utf8).write(to: target.appendingPathComponent("user-note.txt"))
        try agent.uninstall(targetFolder: target)
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("user-note.txt").path))
        #expect(agent.installationState(targetFolder: target, executablePath: movedExecutable.path) == .unmanagedConflict)
        #expect(throws: (any Error).self) { try agent.install(executable: movedExecutable, targetFolder: target) }
    }
}

@Test @MainActor func claudeCodeAndCodexSkillsInstallAndUninstallIndependentlyWhenClaudeSymlinksAgents() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let agentsSkills = home.appendingPathComponent(".agents/skills")
    let claudeDir = home.appendingPathComponent(".claude")
    try FileManager.default.createDirectory(at: agentsSkills, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        at: claudeDir.appendingPathComponent("skills"),
        withDestinationURL: agentsSkills
    )

    let claudeFolder = AgentSkill.claude.folder(in: home)
    let codexFolder = AgentSkill.codex.folder(in: home)
    #expect(claudeFolder.path.hasSuffix("/.claude/skills/lynx"))
    #expect(codexFolder.path.hasSuffix("/.codex/skills/lynx"))
    #expect(claudeFolder.resolvingSymlinksInPath() != codexFolder.resolvingSymlinksInPath())

    let executable = URL(fileURLWithPath: "/Applications/Lynx.app/Contents/MacOS/Lynx")
    try AgentSkill.claude.install(executable: executable, targetFolder: claudeFolder)
    #expect(AgentSkill.claude.installationStatus(targetFolder: claudeFolder, executablePath: executable.path) == "已安装 · 已是最新")
    #expect(AgentSkill.codex.installationStatus(targetFolder: codexFolder, executablePath: executable.path) == "尚未安装 Lynx 技能")

    try AgentSkill.codex.install(executable: executable, targetFolder: codexFolder)
    #expect(AgentSkill.codex.installationStatus(targetFolder: codexFolder, executablePath: executable.path) == "已安装 · 已是最新")

    try AgentSkill.claude.uninstall(targetFolder: claudeFolder)
    #expect(AgentSkill.claude.installationStatus(targetFolder: claudeFolder, executablePath: executable.path) == "尚未安装 Lynx 技能")
    #expect(AgentSkill.codex.installationStatus(targetFolder: codexFolder, executablePath: executable.path) == "已安装 · 已是最新")

    try AgentSkill.codex.uninstall(targetFolder: codexFolder)
    #expect(AgentSkill.codex.installationStatus(targetFolder: codexFolder, executablePath: executable.path) == "尚未安装 Lynx 技能")
}
@Test @MainActor func sleepingPreventsNewRefreshAndWakeDoesNotQueueDuplicates() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var setting = StrategySettings(); setting.enabled = true
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = setting
    var prefs = Preferences(); prefs.refreshMinutes = 10; store.setPreferences(prefs)
    let count = ScanCounter()
    store.scan = { _, _, _ in await count.step(); try await Task.sleep(for: .milliseconds(30)); return .closed("closed") }
    store.systemWillSleep(); store.refresh()
    #expect(!store.refreshing)
    store.systemDidWake(); store.systemDidWake()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await count.count == 1)
}

@Test @MainActor func disabledFutuPluginBlocksScanAndAgentUpdatesAppearanceAndPlugin() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)
    try store.addStock(code: "AAPL")
    var setting = StrategySettings(); setting.enabled = true
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = setting

    let count = ScanCounter()
    store.scan = { _, _, _ in await count.step(); return .closed("closed") }
    store.resolve = { _, market, code in try WatchStock(market: market, code: code) }

    store.setFutuPluginEnabled(false)
    #expect(!store.futuPluginEnabled)
    store.refresh()
    #expect(!store.refreshing)
    #expect(await count.count == 0)
    await #expect(throws: (any Error).self) { _ = try await store.resolveAndAdd("MSFT", market: .us) }

    let reopened = AppStore(preview: false, configurationURL: url)
    #expect(!reopened.futuPluginEnabled)

    func call(_ command: String, _ args: [String: String] = [:]) async throws -> [String: Any] {
        let result = await store.agentHandle(try JSONEncoder().encode(AgentRequest(command: command, arguments: args)))
        return try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
    }

    let badAppearance = try await call("settings.set", ["appearance": "neon"])
    #expect(badAppearance["ok"] as? Bool == false)
    #expect(store.preferences.appearance == .system)

    let okUpdate = try await call("settings.set", ["appearance": "dark", "futuPluginEnabled": "true", "port": "11112"])
    #expect(okUpdate["ok"] as? Bool == true)
    #expect(store.preferences.appearance == .dark)
    #expect(store.futuPluginEnabled)
    #expect(store.configuration.port == 11112)
    #expect(store.configuration.effectivePlugins.futuOpenD.port == 11112)

    let status = try await call("status")
    let data = try #require(status["data"] as? [String: Any])
    #expect(data["appearance"] as? String == "dark")
    let plugins = try #require(data["plugins"] as? [String: Any])
    let futu = try #require(plugins["futuOpenD"] as? [String: Any])
    #expect(futu["enabled"] as? Bool == true)
    #expect(futu["port"] as? Int == 11112)

    let persisted = AppStore(preview: false, configurationURL: url)
    #expect(persisted.preferences.appearance == .dark)
    #expect(persisted.futuPluginEnabled)
    #expect(persisted.configuration.port == 11112)
}

@Test @MainActor func addConfiguredStockAutoFillsMarketDTEAndPersistsMarketDefaults() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)
    store.resolve = { _, market, code in try WatchStock(market: market, code: code) }

    var usDefaults = MarketFilterDefaults()
    usDefaults.maxAbsoluteDelta = 0.40
    usDefaults.minIVRV = 1.08
    store.setMarketDefaults(usDefaults, for: .us)

    var csp = StrategySettings()
    csp.enabled = true
    csp.maxStrike = "150"
    var cc = StrategySettings()
    cc.enabled = true
    cc.minStrike = "190"

    let addedUS = try await store.addConfiguredStock(query: "NVDA", market: .us, csp: csp, cc: cc)
    #expect(addedUS.csp.minDTE == "7" && addedUS.csp.maxDTE == "60")
    #expect(addedUS.cc.minDTE == "7" && addedUS.cc.maxDTE == "60")
    #expect(addedUS.csp.maxStrike == "150" && addedUS.cc.minStrike == "190")

    var hkCSP = StrategySettings()
    hkCSP.enabled = true
    hkCSP.maxStrike = "400"
    let addedHK = try await store.addConfiguredStock(query: "700", market: .hk, csp: hkCSP, cc: StrategySettings())
    #expect(addedHK.code == "00700")
    #expect(addedHK.csp.minDTE == "7" && addedHK.csp.maxDTE == "90")

    let reloaded = AppStore(preview: false, configurationURL: url)
    #expect(reloaded.marketDefaults(.us).maxAbsoluteDelta == 0.40)
    #expect(reloaded.marketDefaults(.us).minIVRV == 1.08)
    #expect(reloaded.configuration.stocks.count == 2)
    reloaded.resetMarketDefaults(for: .us)
    #expect(reloaded.marketDefaults(.us).maxAbsoluteDelta == 0.35)
    let reset = AppStore(preview: false, configurationURL: url)
    #expect(reset.marketDefaults(.us).maxAbsoluteDelta == 0.35)


    var invalidCC = StrategySettings()
    invalidCC.enabled = true
    var threwMissingCCMinStrike = false
    do {
        _ = try await store.addConfiguredStock(query: "AAPL", market: .us, csp: StrategySettings(), cc: invalidCC)
    } catch {
        threwMissingCCMinStrike = error.localizedDescription.contains("最低行权价")
    }
    #expect(threwMissingCCMinStrike)
}

@Test @MainActor func coverageToggleDefaultsOffPersistsAndUpdatesViaAgentBridge() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)

    #expect(store.checkAccountCoverage == false)

    func call(_ command: String, _ arguments: [String: String] = [:]) async throws -> [String: Any] {
        let reply = await store.agentHandle(try JSONEncoder().encode(AgentRequest(command: command, arguments: arguments)))
        return try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    let initialStatus = try await call("status")
    let initialData = try #require(initialStatus["data"] as? [String: Any])
    let initialPlugins = try #require(initialData["plugins"] as? [String: Any])
    let initialFutu = try #require(initialPlugins["futuOpenD"] as? [String: Any])
    #expect(initialFutu["checkAccountCoverage"] as? Bool == false)

    let enableResp = try await call("settings.set", ["checkAccountCoverage": "true"])
    #expect(enableResp["ok"] as? Bool == true)
    #expect(store.checkAccountCoverage == true)

    let reloaded = AppStore(preview: false, configurationURL: url)
    #expect(reloaded.checkAccountCoverage == true)

    let disableResp = try await call("settings.set", ["checkAccountCoverage": "false"])
    #expect(disableResp["ok"] as? Bool == true)
    #expect(store.checkAccountCoverage == false)
}

@Test @MainActor func refreshAwaitsInFlightCoverageAccountAutoSelectionWithoutCancelling() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    store.market = .hk
    try store.addStock(code: "00700")
    var cc = StrategySettings(); cc.enabled = true; cc.minStrike = "350"
    store.settings(stockID: "hk.00700", strategy: .cc).wrappedValue = cc

    let scanCount = ScanCounter()
    store.listRealAccounts = { _ in
        try await Task.sleep(for: .milliseconds(80))
        return [
            OpenDAccountSummary(accID: 100001, accType: 1, markets: [.hk], maskedLabel: "10***01", hasAssets: false),
            OpenDAccountSummary(accID: 280016, accType: 1, markets: [.hk, .us], maskedLabel: "28***16", hasAssets: true)
        ]
    }
    store.scan = { _, market, stocks in
        await scanCount.step()
        return .result(MarketResult(
            market: market,
            startedAt: Date(),
            completedAt: Date(),
            stocks: stocks.map { StockResult(stock: $0, strategy: .cc) }
        ))
    }

    // Immediately refreshing right after enabling checkAccountCoverage must wait for auto-selection rather than cancelling.
    store.setCheckAccountCoverage(true)
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(10)) }

    #expect(store.coverageAccountID == "280016")
    #expect(await scanCount.count == 1)
    #expect(store.record(.hk).stale == false)
    #expect(store.record(.hk).message == "刷新成功")

    // Disabling checkAccountCoverage while refresh is waiting must cancel immediately without hanging or scanning.
    store.setCheckAccountCoverage(false)
    store.listRealAccounts = { _ in
        try await Task.sleep(for: .seconds(5))
        return [OpenDAccountSummary(accID: 280016, accType: 1, markets: [.hk], maskedLabel: "28***16", hasAssets: true)]
    }
    store.setCheckAccountCoverage(true)
    store.refresh()
    try await Task.sleep(for: .milliseconds(20))
    store.setCheckAccountCoverage(false)
    while store.refreshing { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await scanCount.count == 1)
}

@Test @MainActor func openDInstallCancellationClassifiesURLErrorCancelledWithoutFailure() {
    #expect(AppStore.isOpenDInstallCancellation(CancellationError(), taskCancelled: false))
    #expect(AppStore.isOpenDInstallCancellation(URLError(.cancelled), taskCancelled: false))
    #expect(AppStore.isOpenDInstallCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), taskCancelled: false))
    #expect(AppStore.isOpenDInstallCancellation(URLError(.networkConnectionLost), taskCancelled: true))
    #expect(!AppStore.isOpenDInstallCancellation(URLError(.timedOut), taskCancelled: false))
}
