import Foundation

public enum Market: String, Codable, CaseIterable, Sendable, Identifiable {
    case us, hk
    public var id: Self { self }
    public var title: String { self == .us ? "美股" : "港股" }
    public var currency: String { self == .us ? "USD" : "HKD" }
    public var openDCode: Int { self == .us ? 11 : 1 }
    public var trdMarketCode: Int { self == .us ? 2 : 1 }
    public var defaultMinDTE: Int { 7 }
    public var defaultMaxDTE: Int { self == .us ? 60 : 90 }
}

public enum Strategy: String, CaseIterable, Identifiable, Sendable, Codable {
    case csp = "CSP", cc = "CC"
    public var id: Self { self }
    public var title: String { self == .csp ? "现金担保卖出看跌" : "备兑卖出看涨" }
    public var requiredStrikeLabel: String { self == .csp ? "最高行权价" : "最低行权价" }
}

// Text preserves incomplete edits. No unverified OM defaults are supplied.
public struct StrategySettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var minStrike = ""
    public var maxStrike = ""
    public var minDTE = ""
    public var maxDTE = ""
    public var maxAbsoluteDelta = ""
    public var advanced: AdvancedSettings?
    public var overrides: AdvancedOverrides?
    public init() {}

    public var overrideCount: Int {
        (!maxAbsoluteDelta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0) + (overrides?.count ?? 0)
    }

    public var overriddenLabels: [String] {
        var labels: [String] = []
        if !maxAbsoluteDelta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { labels.append("Delta") }
        if overrides?.maxSpread != nil { labels.append("价差") }
        if overrides?.minAnnualYield != nil { labels.append("年化") }
        if overrides?.minNetPremiumCNY != nil { labels.append("权利金") }
        if overrides?.minIVRV != nil { labels.append("IV/RV") }
        if overrides?.minIVMinusRV != nil { labels.append("IV−RV") }
        return labels
    }

    public mutating func clearOverrides() {
        maxAbsoluteDelta = ""
        overrides = nil
        advanced = nil
    }

    public func canEnable(for strategy: Strategy) -> Bool {
        let raw = (strategy == .csp ? maxStrike : minStrike)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, value > 0 else { return false }
        return true
    }

    public func validationMessage(for strategy: Strategy) -> String? {
        let minS = minStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxS = maxStrike.trimmingCharacters(in: .whitespacesAndNewlines)
        let minD = minDTE.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxD = maxDTE.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxDeltaText = maxAbsoluteDelta.trimmingCharacters(in: .whitespacesAndNewlines)
        for (name, text) in [("最低行权价", minS), ("最高行权价", maxS)] where !text.isEmpty {
            guard let value = Double(text), value.isFinite, value > 0 else { return "\(name)必须大于 0" }
        }
        for (name, text) in [("最短 DTE", minD), ("最长 DTE", maxD)] where !text.isEmpty {
            guard let value = Int(text), (1...365).contains(value) else { return "\(name)必须为 1–365 的整数" }
        }
        if let low = Double(minS), let high = Double(maxS), low > high { return "最低行权价不能高于最高行权价" }
        if let low = Int(minD), let high = Int(maxD), low > high { return "最短 DTE 不能大于最长 DTE" }
        if !maxDeltaText.isEmpty {
            guard let value = Double(maxDeltaText), value.isFinite, (0...1).contains(value) else { return "绝对 Delta 必须在 0 到 1 之间" }
        }
        if let error = advanced?.validationMessage { return error }
        if let error = overrides?.validationMessage { return error }
        if enabled && strategy == .csp && maxS.isEmpty { return "待设置：填写最高行权价作为接货上限" }
        if enabled && strategy == .cc && minS.isEmpty { return "待设置：填写最低行权价作为卖出下限" }
        return nil
    }
}

public struct WatchStock: Codable, Equatable, Identifiable, Sendable {
    public let market: Market
    public let code: String
    public var csp = StrategySettings()
    public var cc = StrategySettings()
    public var name: String?
    public var id: String { "\(market.rawValue).\(code)" }
    public init(market: Market, code: String) throws {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let pattern = market == .us ? "^[A-Z][A-Z0-9.-]{0,14}$" : "^[0-9]{1,5}$"
        guard value.range(of: pattern, options: .regularExpression) != nil else {
            throw ConfigurationError.invalidSymbol
        }
        self.market = market
        self.code = market == .hk ? String(repeating: "0", count: 5 - value.count) + value : value
    }
    public subscript(strategy: Strategy) -> StrategySettings {
        get { strategy == .csp ? csp : cc }
        set { if strategy == .csp { csp = newValue } else { cc = newValue } }
    }
}

public enum BrokerPluginID: String, Codable, CaseIterable, Sendable, Identifiable {
    case futuOpenD = "futu_opend"
    public var id: Self { self }
}

public struct FutuOpenDPluginConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var port: UInt16
    public var customAppPath: String?
    public var checkAccountCoverage: Bool
    public var coverageAccountID: String?
    public init(
        enabled: Bool = true,
        port: UInt16 = 11111,
        customAppPath: String? = nil,
        checkAccountCoverage: Bool = false,
        coverageAccountID: String? = nil
    ) {
        self.enabled = enabled
        self.port = port
        self.customAppPath = customAppPath
        self.checkAccountCoverage = checkAccountCoverage
        self.coverageAccountID = coverageAccountID
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        port = try container.decodeIfPresent(UInt16.self, forKey: .port) ?? 11111
        customAppPath = try container.decodeIfPresent(String.self, forKey: .customAppPath)
        checkAccountCoverage = try container.decodeIfPresent(Bool.self, forKey: .checkAccountCoverage) ?? false
        coverageAccountID = try container.decodeIfPresent(String.self, forKey: .coverageAccountID)
    }
}

public struct BrokerPluginsConfiguration: Codable, Equatable, Sendable {
    public var futuOpenD: FutuOpenDPluginConfig
    public var dayuFilings: DayuFilingsPluginConfig?
    public var effectiveDayuFilings: DayuFilingsPluginConfig { dayuFilings ?? .init() }
    public init(futuOpenD: FutuOpenDPluginConfig = FutuOpenDPluginConfig(), dayuFilings: DayuFilingsPluginConfig? = nil) {
        self.dayuFilings = dayuFilings
        self.futuOpenD = futuOpenD
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        futuOpenD = try container.decodeIfPresent(FutuOpenDPluginConfig.self, forKey: .futuOpenD) ?? FutuOpenDPluginConfig()
        dayuFilings = try container.decodeIfPresent(DayuFilingsPluginConfig.self, forKey: .dayuFilings)
    }
}

public struct BrokerPluginDescriptor: Equatable, Sendable, Identifiable {
    public let id: BrokerPluginID
    public let name: String
    public let subtitle: String
    public let bundled: Bool
    public let available: Bool
    public static let catalog: [BrokerPluginDescriptor] = [
        BrokerPluginDescriptor(
            id: .futuOpenD,
            name: "富途 / moomoo",
            subtitle: "美股、港股行情与期权链",
            bundled: true,
            available: true
        )
    ]
}

public struct AppConfiguration: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var port: UInt16 = 11111
    public var stocks: [WatchStock] = []
    public var preferences: Preferences?
    public var plugins: BrokerPluginsConfiguration?
    public var marketDefaults: [String: MarketFilterDefaults]?
    public init() {}
    public var effectivePlugins: BrokerPluginsConfiguration {
        if var configured = plugins {
            if configured.futuOpenD.port == 0 { configured.futuOpenD.port = port }
            return configured
        }
        return BrokerPluginsConfiguration(futuOpenD: FutuOpenDPluginConfig(enabled: true, port: port))
    }
    public func effectiveMarketDefaults(for market: Market) -> MarketFilterDefaults {
        marketDefaults?[market.rawValue] ?? MarketFilterDefaults()
    }
    public mutating func setMarketDefaults(_ defaults: MarketFilterDefaults, for market: Market) {
        var map = marketDefaults ?? [:]
        map[market.rawValue] = defaults
        marketDefaults = map
    }
}

public enum ConfigurationError: LocalizedError {
    case invalidSymbol, unsupportedVersion, invalidPort, invalidStockList
    public var errorDescription: String? {
        switch self {
        case .invalidSymbol: return "请输入股票代码（美股如 AAPL，港股如 00700）。名称识别尚未接入。"
        case .unsupportedVersion: return "配置版本不受支持，原文件已保留。"
        case .invalidPort: return "端口必须为 1–65535。"
        case .invalidStockList: return "关注列表包含无效或重复代码，原文件已保留。"
        }
    }
}

public struct ConfigurationFile: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> AppConfiguration {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppConfiguration() }
        let value = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
        try validate(value)
        return value
    }
    public func save(_ value: AppConfiguration) throws {
        try validate(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
    public func validate(_ value: AppConfiguration) throws {
        guard value.schemaVersion == 1 else { throw ConfigurationError.unsupportedVersion }
        if let preferences = value.preferences { try preferences.validate() }
        if let path = value.plugins?.dayuFilings?.workspacePath { _ = try DayuFilingsPath.canonicalize(path) }
        guard value.port > 0 else { throw ConfigurationError.invalidPort }
        if let plugins = value.plugins, plugins.futuOpenD.port == 0 { throw ConfigurationError.invalidPort }
        if let defaultsMap = value.marketDefaults {
            for (key, defaults) in defaultsMap {
                guard Market(rawValue: key) != nil else { throw AnalysisError.message("未知市场通用配置：\(key)") }
                if let error = defaults.validationMessage { throw AnalysisError.message(error) }
            }
        }
        var ids = Set<String>()
        for stock in value.stocks {
            guard let canonical = try? WatchStock(market: stock.market, code: stock.code),
                  canonical.code == stock.code, ids.insert(stock.id).inserted else { throw ConfigurationError.invalidStockList }
        }
    }
}
