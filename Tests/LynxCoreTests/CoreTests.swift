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
    #expect(stock.cc.validationMessage(for: .cc) == nil) // No cost is required.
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

    // Inspect temporary synthetic Futu_OpenD.app bundle.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleIdentifier": "cn.futu.FutuOpenDGUI",
        "CFBundleShortVersionString": "10.11.7108"
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))

    let detected = OpenDInstallation.detect(searchPaths: [app.path])
    #expect(detected?.version == "10.11.7108")
    #expect(detected?.bundleIdentifier == "cn.futu.FutuOpenDGUI")
    #expect(detected?.path == app.path)
}
