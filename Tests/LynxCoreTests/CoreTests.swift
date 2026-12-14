import Foundation
import Testing
@testable import LynxCore

@Test func referenceFrameAndCorruption() throws {
    // Independently specified header: protocol 1001, JSON, request 7, two-byte body.
    let expected = Data([0x46,0x54,0xE9,0x03,0,0,1,0,7,0,0,0,2,0,0,0,
                         0xBF,0x21,0xA9,0xE8,0xFB,0xC5,0xA3,0x84,0x6F,0xB0,
                         0x5B,0x4F,0xA0,0x85,0x9E,0x09,0x17,0xB2,0x20,0x2F] +
                        Array(repeating: UInt8(0), count: 8) + [0x7B,0x7D])
    let encoded = try OpenDFrame(protocolID: 1001, sequenceNumber: 7, body: Data("{}".utf8)).encoded()
    #expect(encoded == expected)
    let header = Data(expected.prefix(44))
    #expect(try OpenDFrame.decode(header: header, body: Data("{}".utf8)).sequenceNumber == 7)
    #expect(throws: OpenDError.checksum) { try OpenDFrame.decode(header: header, body: Data("[]".utf8)) }
    var oversized = header
    oversized.replaceSubrange(12..<16, with: [0xFF,0xFF,0xFF,0x7F])
    #expect(throws: OpenDError.oversizedFrame) { try OpenDFrame.bodyLength(header: oversized) }
    var badFormat = header; badFormat[6] = 0
    #expect(throws: OpenDError.malformedFrame) { try OpenDFrame.bodyLength(header: badFormat) }
    #expect(throws: OpenDError.malformedFrame) { try OpenDFrame.bodyLength(header: Data()) }
}

@Test func missingQuoteFieldsRemainUnknown() throws {
    let quote = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"basic":{"security":{"market":11,"code":"TEST"}},"optionExData":{"openInterest":0}}"#.utf8))
    #expect(quote.basic.curPrice == nil)
    #expect(quote.optionExData?.contractSize == nil)
    #expect(quote.optionExData?.contractMultiplier == nil)
    #expect(quote.optionExData?.openInterest == 0)
    #expect(!quote.missingOptionFields.contains("openInterest"))
    #expect(quote.missingOptionFields.contains("contractMultiplier"))
}

@Test func directionSettingsAreIndependentAndValidated() throws {
    var stock = try WatchStock(market: .hk, code: "700")
    #expect(stock.code == "00700")
    stock.csp.enabled = true
    #expect(stock.csp.validationMessage(for: .csp) != nil)
    #expect(stock.cc.enabled == false)
    stock.cc.enabled = true
    #expect(stock.cc.validationMessage(for: .cc) != nil)
    stock.cc.minStrike = "380"
    #expect(stock.cc.validationMessage(for: .cc) == nil)
    stock.csp.maxStrike = "200"; stock.csp.minStrike = "250"
    #expect(stock.csp.validationMessage(for: .csp) != nil)
    stock.csp.minStrike = "100"; stock.csp.minDTE = "1.5"
    #expect(stock.csp.validationMessage(for: .csp) != nil)
    stock.csp.minDTE = "15"; stock.csp.maxDTE = "10"
    #expect(stock.csp.validationMessage(for: .csp) != nil)
    stock.csp.maxDTE = "30"; stock.csp.maxAbsoluteDelta = "nan"
    #expect(stock.csp.validationMessage(for: .csp) != nil)
    stock.csp.maxAbsoluteDelta = "0.35"
    #expect(stock.csp.validationMessage(for: .csp) == nil)
    #expect(throws: ConfigurationError.self) { try WatchStock(market: .us, code: "AAPL;rm") }
}

@Test func strategyCanEnableRequiresPositiveRequiredStrike() {
    var csp = StrategySettings()
    #expect(!csp.canEnable(for: .csp))
    csp.minStrike = "100"
    #expect(!csp.canEnable(for: .csp))
    for invalid in ["", "   ", "0", "-10", "abc", "nan", "inf"] {
        csp.maxStrike = invalid
        #expect(!csp.canEnable(for: .csp))
    }
    csp.maxStrike = " 130.5 "
    #expect(csp.canEnable(for: .csp))

    var cc = StrategySettings()
    #expect(!cc.canEnable(for: .cc))
    cc.maxStrike = "200"
    #expect(!cc.canEnable(for: .cc))
    for invalid in ["", "   ", "0", "-5", "xyz"] {
        cc.minStrike = invalid
        #expect(!cc.canEnable(for: .cc))
    }
    cc.minStrike = "190"
    #expect(cc.canEnable(for: .cc))
}

@Test func configurationRoundTripAndCorruptionPreservation() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = ConfigurationFile(url: folder.appendingPathComponent("settings.json"))
    #expect(try file.load() == AppConfiguration())
    var configuration = AppConfiguration()
    configuration.port = 22222
    configuration.stocks = [try WatchStock(market: .us, code: "aapl")]
    configuration.stocks[0].cc.maxStrike = "222.25"
    try file.save(configuration)
    #expect(try file.load() == configuration)
    let corrupt = Data("broken config".utf8)
    try corrupt.write(to: file.url)
    #expect(throws: DecodingError.self) { try file.load() }
    #expect(try Data(contentsOf: file.url) == corrupt)
    configuration.schemaVersion = 2
    try JSONEncoder().encode(configuration).write(to: file.url)
    #expect(throws: ConfigurationError.self) { try file.load() }
    configuration.schemaVersion = 1
    configuration.stocks.append(configuration.stocks[0])
    try JSONEncoder().encode(configuration).write(to: file.url)
    #expect(throws: ConfigurationError.self) { try file.load() }
}

@Test func appearanceAndPluginsBackwardsCompatibilityAndValidation() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = ConfigurationFile(url: folder.appendingPathComponent("settings.json"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    // Legacy JSON without appearance or plugins must decode cleanly with safe defaults.
    let legacyJSON = """
    {
      "port": 12345,
      "preferences": {
        "closeReminderShown": false,
        "connectionNotifications": false,
        "recommendationNotifications": true,
        "refreshMinutes": 30
      },
      "schemaVersion": 1,
      "stocks": []
    }
    """
    try Data(legacyJSON.utf8).write(to: file.url)
    let legacy = try file.load()
    #expect(legacy.preferences?.appearance == .system)
    #expect(legacy.preferences?.keepInMenuBarOnClose == true)
    #expect(legacy.effectivePlugins.futuOpenD.enabled == true)
    #expect(legacy.effectivePlugins.futuOpenD.port == 12345)

    // Explicit appearance and plugin settings survive round-trip.
    var updated = AppConfiguration()
    updated.port = 22222
    updated.plugins = BrokerPluginsConfiguration(futuOpenD: FutuOpenDPluginConfig(enabled: false, port: 22222))
    var prefs = Preferences()
    prefs.appearance = .dark
    updated.preferences = prefs
    try file.save(updated)
    let reloaded = try file.load()
    #expect(reloaded.preferences?.appearance == .dark)
    #expect(reloaded.effectivePlugins.futuOpenD == FutuOpenDPluginConfig(enabled: false, port: 22222))

    // Invalid plugin port is rejected.
    var badPluginPort = updated
    badPluginPort.plugins = BrokerPluginsConfiguration(futuOpenD: FutuOpenDPluginConfig(enabled: true, port: 0))
    #expect(throws: ConfigurationError.self) { try file.validate(badPluginPort) }

    // Catalog exposes bundled Futu plugin only (no placeholder plugin).
    #expect(BrokerPluginDescriptor.catalog.map(\.id) == [.futuOpenD])
    #expect(BrokerPluginDescriptor.catalog[0].available && BrokerPluginDescriptor.catalog[0].bundled)
}

@Test func marketFilterDefaultsAndSparseStockOverridesResolveCleanly() throws {
    var defaults = MarketFilterDefaults()
    defaults.maxAbsoluteDelta = 0.35
    defaults.maxSpread = 0.40
    defaults.minAnnualYield = 0.10
    defaults.minNetPremiumCNY = 50
    defaults.minIVRV = 1.08
    defaults.minIVMinusRV = 0.04

    // Inherit everything when stock has no overrides.
    var plain = StrategySettings()
    plain.enabled = true
    plain.maxStrike = "400"
    let inherited = try EffectivePolicy(settings: plain, strategy: .csp, market: .hk, spot: 420, defaults: defaults)
    #expect(inherited.maxDelta == 0.35)
    #expect(inherited.advanced.minIVRV == 1.08)
    #expect(inherited.advanced.minIVMinusRV == 0.04)
    #expect(inherited.minDTE == 7 && inherited.maxDTE == 90)
    #expect(plain.overrideCount == 0)

    // Sparse overrides replace only specified fields.
    var custom = plain
    var ov = AdvancedOverrides()
    ov.minIVRV = 1.0
    ov.minIVMinusRV = 0.0
    custom.overrides = ov
    #expect(custom.overrideCount == 2)
    let resolved = try EffectivePolicy(settings: custom, strategy: .csp, market: .hk, spot: 420, defaults: defaults)
    #expect(resolved.maxDelta == 0.35)
    #expect(resolved.advanced.maxSpread == 0.40)
    #expect(resolved.advanced.minIVRV == 1.0)
    #expect(resolved.advanced.minIVMinusRV == 0.0)

    custom.clearOverrides()
    #expect(custom.overrideCount == 0 && custom.maxStrike == "400" && custom.enabled)
}

@Test func openDInstallerValidatesOfficialURLVersionAndLocalBundle() throws {
    let official = URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!
    try OpenDInstaller.validateOfficialDownloadURL(official)
    #expect(OpenDInstaller.parseVersion(from: official) == "10.12.7208")
    #expect(OpenDInstaller.isNewer(remote: "10.12.7208", than: "10.11.7108"))
    #expect(!OpenDInstaller.isNewer(remote: "10.11.7108", than: "10.11.7108"))
    #expect(!OpenDInstaller.isNewer(remote: "10.10.9999", than: "10.11.7108"))
    #expect(OpenDInstaller.isNewer(remote: "10.12.7208", than: nil))

    #expect(throws: (any Error).self) {
        try OpenDInstaller.validateOfficialDownloadURL(URL(string: "http://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
    }
    #expect(throws: (any Error).self) {
        try OpenDInstaller.validateOfficialDownloadURL(URL(string: "https://evil.example.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
    }
    #expect(throws: (any Error).self) {
        try OpenDInstaller.validateOfficialDownloadURL(URL(string: "https://softwaredownload.futunn.com/Futu_OpenD.exe")!)
    }

    // Inspect temporary synthetic Futu_OpenD.app bundle with valid in-bundle executable.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let execURL = macOS.appendingPathComponent("Futu_OpenD")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
    let plist: [String: Any] = [
        "CFBundleIdentifier": "cn.futu.FutuOpenDGUI",
        "CFBundleExecutable": "Futu_OpenD",
        "CFBundleShortVersionString": "10.11.7108"
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))

    let detected = OpenDInstallation.detect(searchPaths: [app.path])
    #expect(detected?.version == "10.11.7108")
    #expect(detected?.bundleIdentifier == "cn.futu.FutuOpenDGUI")
    #expect(detected?.executableName == "Futu_OpenD")
    #expect(detected?.product == .futu)
    #expect(detected?.variant == .gui)
    #expect(detected?.path == app.path)

    // Unrelated macOS app bundles (e.g. Safari.app with a real executable) must be rejected by identity rules.
    let safariApp = dir.appendingPathComponent("Safari.app", isDirectory: true)
    let safariContents = safariApp.appendingPathComponent("Contents", isDirectory: true)
    let safariMacOS = safariContents.appendingPathComponent("MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: safariMacOS, withIntermediateDirectories: true)
    let safariExec = safariMacOS.appendingPathComponent("Safari")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: safariExec)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: safariExec.path)
    let safariPlist: [String: Any] = [
        "CFBundleIdentifier": "com.apple.Safari",
        "CFBundleExecutable": "Safari",
        "CFBundleShortVersionString": "18.0"
    ]
    let safariData = try PropertyListSerialization.data(fromPropertyList: safariPlist, format: .xml, options: 0)
    try safariData.write(to: safariContents.appendingPathComponent("Info.plist"))
    #expect(OpenDInstallation.inspect(appPath: safariApp.path) == nil)
    #expect(OpenDInstaller.isOfficialHostURL(URL(string: "https://softwaredownload.futunn.com/pkg.dmg")!))
    #expect(!OpenDInstaller.isOfficialHostURL(URL(string: "https://evil.example.com/pkg.dmg")!))
}

@Test func accountCoverageCSPMatchesOMCashShortPutAndCrossCurrencyFXRules() {
    // Native USD cash 25,000 minus 10,000 existing short put collateral = 15,000 free USD.
    let cash = AccountCashSnapshot(
        cashByCurrency: ["USD": 25_000, "HKD": 78_000],
        shortPutSecuredByCurrency: ["USD": 10_000, "HKD": 0]
    )
    let snapshot = AccountCoverageSnapshot(
        market: .us,
        accountLabel: "美股/港股 · 保证金账户 (***1234)",
        cash: cash,
        stockPositions: [:],
        observedAt: Date()
    )
    let fullFX: [Market: Double] = [.us: 7.2, .hk: 0.92]

    // Required 15,000 USD (strike 150 * 100) -> covered purely by native USD free cash.
    let nativeOK = AccountCoverageEngine.evaluateCSP(strike: 150, multiplier: 100, market: .us, snapshot: snapshot, fxToCNY: fullFX)
    #expect(nativeOK.accepted && nativeOK.maxNewContracts == 1)

    // Required 22,000 USD -> native 15,000 + cross-currency HKD 78,000 * (0.92/7.2) ≈ 9,966.67 -> total ~24,966.67 >= 22,000 -> covered!
    let crossOK = AccountCoverageEngine.evaluateCSP(strike: 220, multiplier: 100, market: .us, snapshot: snapshot, fxToCNY: fullFX)
    #expect(crossOK.accepted && crossOK.maxNewContracts == 1)

    // Required 30,000 USD -> exceeds combined free cash -> rejected with clear reason (capacity rejection, not data unavailable).
    let tooHigh = AccountCoverageEngine.evaluateCSP(strike: 300, multiplier: 100, market: .us, snapshot: snapshot, fxToCNY: fullFX)
    #expect(!tooHigh.accepted && tooHigh.maxNewContracts == 0 && !tooHigh.isDataUnavailable)
    #expect(tooHigh.reason.contains("可用现金不足"))

    // Missing FX rate for cross-currency -> fail closed with isDataUnavailable = true when native cash alone is insufficient.
    let missingHKFX: [Market: Double] = [.us: 7.2]
    let crossMissingFX = AccountCoverageEngine.evaluateCSP(strike: 220, multiplier: 100, market: .us, snapshot: snapshot, fxToCNY: missingHKFX)
    #expect(!crossMissingFX.accepted && crossMissingFX.isDataUnavailable)
    #expect(crossMissingFX.reason.contains("缺少有效汇率"))

    // Unavailable account snapshot -> fail closed with isDataUnavailable = true.
    let unavailable = AccountCoverageSnapshot(market: .us, accountLabel: "", unavailableReason: "未登录实盘账户")
    let failClosed = AccountCoverageEngine.evaluateCSP(strike: 10, multiplier: 100, market: .us, snapshot: unavailable, fxToCNY: fullFX)
    #expect(!failClosed.accepted && failClosed.isDataUnavailable)
    #expect(failClosed.reason.contains("未登录实盘账户"))

    let nilSnapshot = AccountCoverageEngine.evaluateCSP(strike: 10, multiplier: 100, market: .us, snapshot: nil, fxToCNY: fullFX)
    #expect(!nilSnapshot.accepted && nilSnapshot.isDataUnavailable)
}

@Test func accountCoverageCCMatchesOMEligibleSharesMinusShortCallRules() {
    let snapshot = AccountCoverageSnapshot(
        market: .hk,
        accountLabel: "港股 · 现金账户 (***5678)",
        cash: AccountCashSnapshot(),
        stockPositions: [
            "HK.00700": AccountStockPosition(stockID: "HK.00700", sharesTotal: 300, sharesCanSell: 200, shortCallLockedShares: 100, averageCost: 350),
            "HK.03690": AccountStockPosition(stockID: "HK.03690", sharesTotal: 500, sharesCanSell: nil, shortCallLockedShares: 0, averageCost: 70),
            "HK.09992": AccountStockPosition(stockID: "HK.09992", sharesTotal: 200, sharesCanSell: 200, shortCallLockedShares: 300, averageCost: 120),
            "HK.09988": AccountStockPosition(stockID: "HK.09988", sharesTotal: 300, sharesCanSell: 300, shortCallLockedShares: 0, averageCost: nil)
        ],
        observedAt: Date()
    )

    // 00700: eligible = min(300, 200) = 200; minus 100 locked = 100 available -> covers 1 lot of 100, rejects 200.
    let ccOK = AccountCoverageEngine.evaluateCC(stockID: "HK.00700", multiplier: 100, snapshot: snapshot)
    #expect(ccOK.accepted && ccOK.maxNewContracts == 1 && !ccOK.isDataUnavailable)
    let ccTooMany = AccountCoverageEngine.evaluateCC(stockID: "HK.00700", multiplier: 200, snapshot: snapshot)
    #expect(!ccTooMany.accepted && !ccTooMany.isDataUnavailable)

    // 03690: missing canSellQty -> fail closed.
    let missingCanSell = AccountCoverageEngine.evaluateCC(stockID: "HK.03690", multiplier: 100, snapshot: snapshot)
    #expect(!missingCanSell.accepted && missingCanSell.isDataUnavailable)

    // 09992: shortCallLockedShares > eligible -> fail closed.
    let invalidLocked = AccountCoverageEngine.evaluateCC(stockID: "HK.09992", multiplier: 100, snapshot: snapshot)
    #expect(!invalidLocked.accepted && invalidLocked.isDataUnavailable)

    // 09988: missing OpenD averageCostPrice -> fail closed (never falls back to diluted cost).
    let missingCost = AccountCoverageEngine.evaluateCC(stockID: "HK.09988", multiplier: 100, snapshot: snapshot)
    #expect(!missingCost.accepted && missingCost.isDataUnavailable && missingCost.reason.contains("平均成本价"))

    // Unheld stock -> ordinary capacity rejection (not data unavailable).
    let unheld = AccountCoverageEngine.evaluateCC(stockID: "HK.00883", multiplier: 1000, snapshot: snapshot)
    #expect(!unheld.accepted && !unheld.isDataUnavailable)
}

@Test func effectivePolicyCCMinStrikeDiffersWithAndWithoutPositionCostFloor() throws {
    var cc = StrategySettings()
    cc.enabled = true
    cc.minStrike = "110"

    // Without real position coverage check: min = max(configured 110, spot 100) = 110.
    let simPolicy = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 100)
    #expect(simPolicy.minStrike == 110)
    #expect(abs(simPolicy.maxStrike - 132) < 1e-9)

    // With real position coverage check (averageCost = 120, 1.02x = 122.4 > configured 110 and spot 100).
    let costFloorPolicy = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 100, averageCost: 120)
    #expect(abs(costFloorPolicy.minStrike - 122.4) < 1e-9)
    #expect(abs(costFloorPolicy.maxStrike - 122.4 * 1.20) < 1e-9)

    // Configured minStrike above both averageCost*1.02 and spot wins.
    cc.minStrike = "130"
    let configuredWins = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 100, averageCost: 120)
    #expect(configuredWins.minStrike == 130)

    // Live spot above both configured minStrike and averageCost*1.02 wins.
    let spotWins = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 140, averageCost: 120)
    #expect(spotWins.minStrike == 140)

    // Configured minStrike below averageCost*1.02 still enforces averageCost*1.02 when holding position.
    cc.minStrike = "90"
    let lowConfiguredWithCost = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 100, averageCost: 120)
    #expect(abs(lowConfiguredWithCost.minStrike - 122.4) < 1e-9)

    // Enabled CC without minStrike fails validation.
    cc.minStrike = ""
    #expect(cc.validationMessage(for: .cc) != nil)
    #expect(throws: Error.self) {
        _ = try EffectivePolicy(settings: cc, strategy: .cc, market: .us, spot: 100, averageCost: 120)
    }
}

@Test func realAccountListExcludesSimulateAndMasksAccountIDs() throws {
    let payload = """
    {
      "accList": [
        {"trdEnv": 0, "accID": "111122223333", "trdMarketAuthList": [1, 2], "accType": 2, "accStatus": 0},
        {"trdEnv": 1, "accID": "998877665544", "trdMarketAuthList": [1, 2], "accType": 2, "accStatus": 0, "securityFirm": 1, "uniCardNum": "1001888877771234"},
        {"trdEnv": 1, "accID": 12345678, "trdMarketAuthList": [2], "accType": 1, "accStatus": 0, "securityFirm": 2},
        {"trdEnv": 1, "accID": "555566667777", "trdMarketAuthList": [1, 2], "accType": 2, "accStatus": 1, "securityFirm": 1}
      ]
    }
    """
    let reply = try JSONDecoder().decode(TrdGetAccListReply.self, from: Data(payload.utf8))
    let accounts = OpenDClient.extractRealAccounts(from: reply, assetsByAccID: [998877665544: false, 12345678: true])
    // Excludes simulate (trdEnv == 0) AND disabled (accStatus == 1); sorts funded account first.
    #expect(accounts.count == 2)
    #expect(accounts[0].accID == 12345678)
    #expect(accounts[0].markets == [.us])
    #expect(accounts[0].hasAssets == true)
    #expect(accounts[0].maskedLabel.contains("富途美国"))
    #expect(accounts[0].maskedLabel.contains("***5678"))
    #expect(accounts[0].maskedLabel.contains("有资产"))

    #expect(accounts[1].accID == 998877665544)
    #expect(accounts[1].markets == [.us, .hk])
    #expect(accounts[1].hasAssets == false)
    #expect(accounts[1].maskedLabel.contains("富途香港"))
    #expect(accounts[1].maskedLabel.contains("***1234"))
    #expect(!accounts[1].maskedLabel.contains("10018888"))
    #expect(accounts[1].maskedLabel.contains("无资产"))
}

@Test func checkAccountCoverageDefaultsOffAndRoundTrips() throws {
    let defaultConfig = FutuOpenDPluginConfig()
    #expect(defaultConfig.checkAccountCoverage == false)
    #expect(defaultConfig.coverageAccountID == nil)

    // Legacy JSON without checkAccountCoverage must decode with default false.
    let legacyJSON = #"{"enabled":true,"port":11111}"#
    let decodedLegacy = try JSONDecoder().decode(FutuOpenDPluginConfig.self, from: Data(legacyJSON.utf8))
    #expect(decodedLegacy.checkAccountCoverage == false)
    #expect(decodedLegacy.coverageAccountID == nil)

    var enabled = FutuOpenDPluginConfig()
    enabled.checkAccountCoverage = true
    enabled.coverageAccountID = "998877665544"
    let encoded = try JSONEncoder().encode(enabled)
    let roundTripped = try JSONDecoder().decode(FutuOpenDPluginConfig.self, from: encoded)
    #expect(roundTripped.checkAccountCoverage == true)
    #expect(roundTripped.coverageAccountID == "998877665544")
}

@Test func deltaDefaultsUse035OnlyWhenNoExplicitValueWasSaved() throws {
    #expect(MarketFilterDefaults().maxAbsoluteDelta == 0.35)
    let decoder = JSONDecoder()
    #expect(try decoder.decode(MarketFilterDefaults.self, from: Data("{}".utf8)).maxAbsoluteDelta == 0.35)
    for value in [0.40, 0.27] {
        let saved = Data("{\"maxAbsoluteDelta\":\(value)}".utf8)
        let defaults = try decoder.decode(MarketFilterDefaults.self, from: saved)
        #expect(defaults.maxAbsoluteDelta == value)
        #expect(try decoder.decode(MarketFilterDefaults.self, from: JSONEncoder().encode(defaults)).maxAbsoluteDelta == value)
    }
    for market in Market.allCases {
        #expect(AppConfiguration().effectiveMarketDefaults(for: market).maxAbsoluteDelta == 0.35)
    }
}

@Test func strategySettingsValidationAndOverrideCountTrimWhitespace() {
    var s = StrategySettings()
    s.enabled = true
    s.minStrike = "  90  "
    s.maxStrike = "  120  "
    s.minDTE = "  7  "
    s.maxDTE = "  60  "
    s.maxAbsoluteDelta = "   "
    #expect(s.validationMessage(for: .csp) == nil)
    #expect(s.overrideCount == 0)

    s.maxAbsoluteDelta = " 0.30 "
    #expect(s.validationMessage(for: .csp) == nil)
    #expect(s.overrideCount == 1)

    s.maxAbsoluteDelta = " 1.5 "
    #expect(s.validationMessage(for: .csp) != nil)
}
