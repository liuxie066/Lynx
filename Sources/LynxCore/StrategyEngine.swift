import Foundation

public struct AdvancedSettings: Codable, Equatable, Sendable {
    public var minAnnualYield = 0.10
    public var minNetPremiumCNY = 50.0
    public var maxSpread = 0.40
    public var minIVRV = 1.10
    public var minIVMinusRV = 0.05
    public init() {}
    public var validationMessage: String? {
        let values = [minAnnualYield, minNetPremiumCNY, maxSpread, minIVRV, minIVMinusRV]
        return values.allSatisfy { $0.isFinite && $0 >= 0 } && maxSpread <= 2 ? nil : "高级参数必须为有效非负数；价差比例不能超过 2"
    }
}

public struct MarketFilterDefaults: Codable, Equatable, Sendable {
    public var maxAbsoluteDelta = 0.35
    public var maxSpread = 0.40
    public var minAnnualYield = 0.10
    public var minNetPremiumCNY = 50.0
    public var minIVRV = 1.10
    public var minIVMinusRV = 0.05
    public init() {}
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maxAbsoluteDelta = try container.decodeIfPresent(Double.self, forKey: .maxAbsoluteDelta) ?? 0.35
        maxSpread = try container.decodeIfPresent(Double.self, forKey: .maxSpread) ?? 0.40
        minAnnualYield = try container.decodeIfPresent(Double.self, forKey: .minAnnualYield) ?? 0.10
        minNetPremiumCNY = try container.decodeIfPresent(Double.self, forKey: .minNetPremiumCNY) ?? 50.0
        minIVRV = try container.decodeIfPresent(Double.self, forKey: .minIVRV) ?? 1.10
        minIVMinusRV = try container.decodeIfPresent(Double.self, forKey: .minIVMinusRV) ?? 0.05
    }
    public var advancedDefaults: AdvancedSettings {
        var value = AdvancedSettings()
        value.minAnnualYield = minAnnualYield
        value.minNetPremiumCNY = minNetPremiumCNY
        value.maxSpread = maxSpread
        value.minIVRV = minIVRV
        value.minIVMinusRV = minIVMinusRV
        return value
    }
    public var validationMessage: String? {
        guard maxAbsoluteDelta.isFinite, (0...1).contains(maxAbsoluteDelta) else {
            return "通用配置的最大绝对 Delta 必须在 0 到 1 之间"
        }
        return advancedDefaults.validationMessage
    }
}

public struct AdvancedOverrides: Codable, Equatable, Sendable {
    public var minAnnualYield: Double?
    public var minNetPremiumCNY: Double?
    public var maxSpread: Double?
    public var minIVRV: Double?
    public var minIVMinusRV: Double?
    public init() {}
    public var isEmpty: Bool {
        minAnnualYield == nil && minNetPremiumCNY == nil && maxSpread == nil && minIVRV == nil && minIVMinusRV == nil
    }
    public var count: Int {
        [minAnnualYield, minNetPremiumCNY, maxSpread, minIVRV, minIVMinusRV].compactMap { $0 }.count
    }
    public var validationMessage: String? {
        for value in [minAnnualYield, minNetPremiumCNY, maxSpread, minIVRV, minIVMinusRV].compactMap({ $0 }) {
            guard value.isFinite, value >= 0 else { return "覆盖参数必须为有效非负数" }
        }
        if let spread = maxSpread, spread > 2 { return "价差比例不能超过 2" }
        return nil
    }
    public func applying(to base: AdvancedSettings) -> AdvancedSettings {
        var resolved = base
        if let v = minAnnualYield { resolved.minAnnualYield = v }
        if let v = minNetPremiumCNY { resolved.minNetPremiumCNY = v }
        if let v = maxSpread { resolved.maxSpread = v }
        if let v = minIVRV { resolved.minIVRV = v }
        if let v = minIVMinusRV { resolved.minIVMinusRV = v }
        return resolved
    }
}

public enum AppearanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case light, dark, system
    public var id: Self { self }
    public var title: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .system: return "跟随系统"
        }
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var refreshMinutes = 0
    public var recommendationNotifications = false
    public var connectionNotifications = false
    public var onboardingCompleted: Bool? = nil
    public var keepInMenuBarOnClose = true
    public var closeReminderShown = false
    public var appearance: AppearanceMode = .system
    public var autoInstallUpdatesOnIdle = false
    public var autoUpdateWindow: AutoUpdateWindow = .anytime
    public init() {}
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refreshMinutes = try container.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 0
        recommendationNotifications = try container.decodeIfPresent(Bool.self, forKey: .recommendationNotifications) ?? false
        connectionNotifications = try container.decodeIfPresent(Bool.self, forKey: .connectionNotifications) ?? false
        onboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .onboardingCompleted)
        keepInMenuBarOnClose = try container.decodeIfPresent(Bool.self, forKey: .keepInMenuBarOnClose) ?? true
        closeReminderShown = try container.decodeIfPresent(Bool.self, forKey: .closeReminderShown) ?? false
        appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        autoInstallUpdatesOnIdle = try container.decodeIfPresent(Bool.self, forKey: .autoInstallUpdatesOnIdle) ?? false
        autoUpdateWindow = try container.decodeIfPresent(AutoUpdateWindow.self, forKey: .autoUpdateWindow) ?? .anytime
    }
    public var isAutoUpdateCustomized: Bool {
        autoInstallUpdatesOnIdle != false || autoUpdateWindow != .anytime
    }
    public mutating func resetAutoUpdatePreferences() {
        autoInstallUpdatesOnIdle = false
        autoUpdateWindow = .anytime
    }
    public func validate() throws {
        guard [0, 10, 30, 60].contains(refreshMinutes) else { throw AnalysisError.message("刷新间隔仅支持关闭、10、30、60 分钟") }
    }
}

public enum AnalysisError: LocalizedError, Sendable {
    case message(String)
    public var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
}

public struct EffectivePolicy: Codable, Equatable, Sendable {
    public let minStrike: Double
    public let maxStrike: Double
    public let minDTE: Int
    public let maxDTE: Int
    public let maxDelta: Double
    public let advanced: AdvancedSettings
    public init(
        settings: StrategySettings,
        strategy: Strategy,
        market: Market,
        spot: Double,
        defaults: MarketFilterDefaults = MarketFilterDefaults(),
        averageCost: Double? = nil,
        minStrikeCostMultiplier: Double = 1.02
    ) throws {
        if let error = defaults.validationMessage { throw AnalysisError.message(error) }
        if let error = settings.validationMessage(for: strategy) { throw AnalysisError.message(error) }
        guard spot.isFinite, spot > 0 else { throw AnalysisError.message("标的现价不可用") }
        guard minStrikeCostMultiplier.isFinite, minStrikeCostMultiplier > 0 else {
            throw AnalysisError.message("成本底线倍数无效")
        }
        if strategy == .csp {
            maxStrike = min(Double(settings.maxStrike) ?? spot, spot)
            minStrike = max(Double(settings.minStrike) ?? 0, maxStrike * 0.80)
        } else {
            let configuredMin = Double(settings.minStrike)
            let costFloor: Double? = averageCost.flatMap { value in
                value.isFinite && value > 0 ? value * minStrikeCostMultiplier : nil
            }
            let saleFloor = [configuredMin, costFloor].compactMap { $0 }.max()
            minStrike = max(saleFloor ?? spot, spot)
            maxStrike = min(Double(settings.maxStrike) ?? .greatestFiniteMagnitude, minStrike * 1.20)
        }
        minDTE = Int(settings.minDTE) ?? market.defaultMinDTE
        maxDTE = Int(settings.maxDTE) ?? market.defaultMaxDTE
        maxDelta = Double(settings.maxAbsoluteDelta) ?? defaults.maxAbsoluteDelta
        let baseAdvanced = settings.advanced ?? defaults.advancedDefaults
        advanced = settings.overrides?.applying(to: baseAdvanced) ?? baseAdvanced
        guard maxDTE >= minDTE, minDTE > 0, maxDTE <= 365 else { throw AnalysisError.message("DTE 需在 1–365 天内，且下限不超过上限") }
    }
}

public struct OptionEvidence: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var stockID: String
    public var strategy: Strategy
    public var expiry: String
    public var dte: Int
    public var spot: Double
    public var strike: Double
    public var multiplier: Int?
    public var bid: Double?
    public var ask: Double?
    public var tick: Double?
    public var openInterest: Int?
    public var delta: Double?
    public var iv: Double?
    public var rv: Double?
    public var cnyRate: Double?
    public var earningsBlocked: Bool?
    public var spotObservedAt: Date?
    public var receivedAt: Date
    public var unavailable: [String]
    public init(id: String, stockID: String, strategy: Strategy, expiry: String, dte: Int, spot: Double, strike: Double,
                multiplier: Int?, bid: Double?, ask: Double?, tick: Double?, openInterest: Int?, delta: Double?,
                iv: Double?, rv: Double?, cnyRate: Double?, earningsBlocked: Bool?, receivedAt: Date, spotObservedAt: Date? = nil, unavailable: [String] = []) {
        self.id = id; self.stockID = stockID; self.strategy = strategy; self.expiry = expiry; self.dte = dte
        self.spot = spot; self.strike = strike; self.multiplier = multiplier; self.bid = bid; self.ask = ask
        self.tick = tick; self.openInterest = openInterest; self.delta = delta; self.iv = iv; self.rv = rv
        self.spotObservedAt = spotObservedAt ?? receivedAt
        self.cnyRate = cnyRate; self.earningsBlocked = earningsBlocked; self.receivedAt = receivedAt; self.unavailable = unavailable
    }
}

/// Display-only CSP estimates; the premium already includes estimated opening sell fees.
public struct CSPRiskMetrics: Equatable, Sendable {
    public let breakEvenPrice: Double
    public let maxLossPerContract: Double
    public let sharesPerContract: Int
    public static let assumption = "按实际合约股数及扣除估算卖出费用后的净权利金计算，未重复扣费；理论最大亏损假设到期标的跌至 0，不含后续平仓、指派或卖股费用，以实际账户收费为准。"

    public init?(strategy: Strategy, strike: Double, netPremium: Double, collateral: Double?, shares: Int?) {
        guard strategy == .csp, let shares, shares > 0, let collateral,
              strike.isFinite, strike > 0, netPremium.isFinite, netPremium > 0,
              collateral.isFinite, collateral > netPremium else { return nil }
        let price = StrategyEngine.rounded(strike - netPremium / Double(shares))
        let loss = StrategyEngine.rounded(collateral - netPremium)
        guard price.isFinite, price > 0, loss.isFinite, loss > 0 else { return nil }
        breakEvenPrice = price; maxLossPerContract = loss; sharesPerContract = shares
    }
}

public struct Candidate: Codable, Equatable, Sendable, Identifiable {
    public let evidence: OptionEvidence
    public let policy: EffectivePolicy
    public let sellLimit: Double
    public let fee: Double
    public let netPremium: Double
    public let holdingYield: Double
    public let annualYield: Double
    public let distance: Double
    public let collateral: Double
    public let spread: Double
    public var coverageSummary: String? = nil
    public var coverageMaxContracts: Int? = nil
    public var cspRiskMetrics: CSPRiskMetrics? {
        CSPRiskMetrics(strategy: evidence.strategy, strike: evidence.strike, netPremium: netPremium,
                       collateral: collateral, shares: evidence.multiplier)
    }
    public var id: String { evidence.id }
    public var explanation: String {
        let direction = evidence.strategy == .csp ? "接货净折价" : "行权价高于现价的比例"
        return "持有期收益率按 0.2 个百分点分档，以档首最高值为锚。档内优先\(evidence.strategy == .csp ? "接货净折价" : "行权价（跨标的用上行比例）")，再比较价差、已知 OI、净权利金和稳定代码。\(direction)：\(String(format: "%.2f%%", distance * 100))。限价按买卖中间价向上对齐最小价位；手续费为估算，以实际账户收费为准。"
    }
}

public struct Evaluation: Sendable {
    public let candidate: Candidate?
    public let reasons: [String]
    public let incomplete: Bool
}

public struct AccountCashSnapshot: Codable, Equatable, Sendable {
    public var cashByCurrency: [String: Double]
    public var shortPutSecuredByCurrency: [String: Double]
    public init(cashByCurrency: [String: Double] = [:], shortPutSecuredByCurrency: [String: Double] = [:]) {
        self.cashByCurrency = cashByCurrency
        self.shortPutSecuredByCurrency = shortPutSecuredByCurrency
    }
}

public struct AccountStockPosition: Codable, Equatable, Sendable {
    public var stockID: String
    public var sharesTotal: Int
    public var sharesCanSell: Int?
    public var shortCallLockedShares: Int
    public var averageCost: Double?
    public init(
        stockID: String,
        sharesTotal: Int,
        sharesCanSell: Int?,
        shortCallLockedShares: Int = 0,
        averageCost: Double? = nil
    ) {
        self.stockID = stockID
        self.sharesTotal = sharesTotal
        self.sharesCanSell = sharesCanSell
        self.shortCallLockedShares = shortCallLockedShares
        self.averageCost = averageCost
    }
}

public struct AccountCoverageSnapshot: Codable, Equatable, Sendable {
    public var market: Market
    public var accountLabel: String
    public var cash: AccountCashSnapshot
    public var stockPositions: [String: AccountStockPosition]
    public var observedAt: Date
    public var unavailableReason: String?
    public init(
        market: Market,
        accountLabel: String,
        cash: AccountCashSnapshot = AccountCashSnapshot(),
        stockPositions: [String: AccountStockPosition] = [:],
        observedAt: Date = Date(),
        unavailableReason: String? = nil
    ) {
        self.market = market
        self.accountLabel = accountLabel
        self.cash = cash
        self.stockPositions = stockPositions
        self.observedAt = observedAt
        self.unavailableReason = unavailableReason
    }
}

public struct CoverageEvaluation: Equatable, Sendable {
    public let accepted: Bool
    public let reason: String
    public let maxNewContracts: Int
    public let isDataUnavailable: Bool
    public init(accepted: Bool, reason: String, maxNewContracts: Int, isDataUnavailable: Bool = false) {
        self.accepted = accepted
        self.reason = reason
        self.maxNewContracts = maxNewContracts
        self.isDataUnavailable = isDataUnavailable
    }
}

// OM-aligned account cash (CSP) & underlying share (CC) coverage gate.
public enum AccountCoverageEngine {
    private static func normalizeCurrency(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return (upper == "RMB" || upper == "CNH") ? "CNY" : upper
    }

    private static func cnyRate(for currency: String, fxToCNY: [Market: Double]) -> Double? {
        switch normalizeCurrency(currency) {
        case "CNY": return 1.0
        case "USD":
            guard let r = fxToCNY[.us], r.isFinite, r > 0 else { return nil }
            return r
        case "HKD":
            guard let r = fxToCNY[.hk], r.isFinite, r > 0 else { return nil }
            return r
        default: return nil
        }
    }

    public static func evaluateCSP(
        strike: Double,
        multiplier: Int,
        market: Market,
        snapshot: AccountCoverageSnapshot?,
        fxToCNY: [Market: Double]
    ) -> CoverageEvaluation {
        guard strike.isFinite, strike > 0, multiplier > 0 else {
            return CoverageEvaluation(accepted: false, reason: "担保现金参数无效，无法校验资金覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        guard let snapshot else {
            return CoverageEvaluation(accepted: false, reason: "账户资金数据不可用，无法校验 CSP 资金覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        if let reason = snapshot.unavailableReason, !reason.isEmpty {
            return CoverageEvaluation(accepted: false, reason: "账户资金数据不可用：\(reason)", maxNewContracts: 0, isDataUnavailable: true)
        }
        let native = normalizeCurrency(market.currency)
        var cash: [String: Double] = [:]
        for (rawCcy, amount) in snapshot.cash.cashByCurrency {
            guard amount.isFinite else {
                return CoverageEvaluation(accepted: false, reason: "账户分币种现金数据无效", maxNewContracts: 0, isDataUnavailable: true)
            }
            let ccy = normalizeCurrency(rawCcy)
            if !ccy.isEmpty { cash[ccy, default: 0] += amount }
        }
        guard !cash.isEmpty else {
            return CoverageEvaluation(accepted: false, reason: "账户分币种现金缺失，无法校验 CSP 资金覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        var secured: [String: Double] = [:]
        for (rawCcy, amount) in snapshot.cash.shortPutSecuredByCurrency {
            guard amount.isFinite, amount >= 0 else {
                return CoverageEvaluation(accepted: false, reason: "已有卖出看跌占用现金数据无效", maxNewContracts: 0, isDataUnavailable: true)
            }
            let ccy = normalizeCurrency(rawCcy)
            if !ccy.isEmpty { secured[ccy, default: 0] += amount }
        }

        let required = strike * Double(multiplier)
        var totalNative = (cash[native] ?? 0) - (secured[native] ?? 0)
        var usableComponents = (cash[native] != nil || secured[native] != nil) ? 1 : 0
        var skippedPositive: [String] = []
        let nativeToCNY = cnyRate(for: native, fxToCNY: fxToCNY)

        for currency in Set(cash.keys).union(secured.keys).sorted() where currency != native {
            let net = (cash[currency] ?? 0) - (secured[currency] ?? 0)
            if net == 0 { continue }
            guard let fromCNY = cnyRate(for: currency, fxToCNY: fxToCNY), let toCNY = nativeToCNY, toCNY > 0 else {
                if net < 0 {
                    return CoverageEvaluation(accepted: false, reason: "跨币种已占用现金（\(currency)）缺少有效汇率，无法确认可用现金", maxNewContracts: 0, isDataUnavailable: true)
                }
                skippedPositive.append(currency)
                continue
            }
            let converted = net * (fromCNY / toCNY)
            usableComponents += 1
            totalNative += converted
        }

        if usableComponents == 0 {
            let missing = skippedPositive.isEmpty ? "" : "（缺少 \(skippedPositive.joined(separator: "/")) 汇率）"
            return CoverageEvaluation(accepted: false, reason: "账户可用现金无法折算为 \(native)\(missing)", maxNewContracts: 0, isDataUnavailable: true)
        }
        if !skippedPositive.isEmpty && totalNative < required {
            return CoverageEvaluation(accepted: false, reason: "\(native) 现金不足且外币（\(skippedPositive.joined(separator: "/"))）缺少有效汇率", maxNewContracts: 0, isDataUnavailable: true)
        }
        let freeNative = max(0, totalNative)
        let reqText = required.formatted(.number.precision(.fractionLength(0...2)))
        let freeText = freeNative.formatted(.number.precision(.fractionLength(0...2)))
        if freeNative >= required {
            let contracts = Int(floor(freeNative / required))
            return CoverageEvaluation(
                accepted: true,
                reason: "资金可覆盖 \(contracts) 手（扣除已有 Short Put 后可用 \(native) \(freeText)，需 \(native) \(reqText)）",
                maxNewContracts: contracts
            )
        }
        return CoverageEvaluation(
            accepted: false,
            reason: "账户可用现金不足覆盖 1 手 CSP（需 \(native) \(reqText)，扣除已有 Short Put 后可用 \(native) \(freeText)）",
            maxNewContracts: 0
        )
    }

    public static func evaluateCC(
        stockID: String,
        multiplier: Int,
        snapshot: AccountCoverageSnapshot?
    ) -> CoverageEvaluation {
        guard multiplier > 0 else {
            return CoverageEvaluation(accepted: false, reason: "合约乘数无效，无法校验持仓覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        guard let snapshot else {
            return CoverageEvaluation(accepted: false, reason: "账户持仓数据不可用，无法校验 CC 持仓覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        if let reason = snapshot.unavailableReason, !reason.isEmpty {
            return CoverageEvaluation(accepted: false, reason: "账户持仓数据不可用：\(reason)", maxNewContracts: 0, isDataUnavailable: true)
        }
        guard let pos = snapshot.stockPositions[stockID], pos.sharesTotal > 0 else {
            return CoverageEvaluation(accepted: false, reason: "未持有该标的正股，无法覆盖 CC", maxNewContracts: 0)
        }
        guard let canSell = pos.sharesCanSell, canSell >= 0 else {
            return CoverageEvaluation(accepted: false, reason: "正股可卖股数缺失，无法确认 CC 持仓覆盖", maxNewContracts: 0, isDataUnavailable: true)
        }
        guard let avgCost = pos.averageCost, avgCost.isFinite, avgCost > 0 else {
            return CoverageEvaluation(accepted: false, reason: "正股平均成本价缺失，无法确认 CC 成本底线", maxNewContracts: 0, isDataUnavailable: true)
        }
        let eligible = min(pos.sharesTotal, canSell)
        let locked = max(0, pos.shortCallLockedShares)
        if locked > eligible {
            return CoverageEvaluation(accepted: false, reason: "已有 Short Call 占用股数（\(locked)）超过可用正股（\(eligible)）", maxNewContracts: 0, isDataUnavailable: true)
        }
        let available = eligible - locked
        let contracts = available / multiplier
        if contracts >= 1 {
            return CoverageEvaluation(
                accepted: true,
                reason: "正股可覆盖 \(contracts) 手（扣除已有 Short Call 后可用 \(available) 股，需 \(multiplier) 股）",
                maxNewContracts: contracts
            )
        }
        return CoverageEvaluation(
            accepted: false,
            reason: "正股可用持仓不足覆盖 1 手 CC（需 \(multiplier) 股，扣除已有 Short Call 后剩余 \(available) 股）",
            maxNewContracts: 0
        )
    }
}

public enum StrategyEngine {
    public static let feeVersion = "futu_option_sell_fee.v1"
    public static func rounded(_ value: Double, digits: Int = 6) -> Double {
        let factor = pow(10, Double(digits)); return (value * factor).rounded(.toNearestOrEven) / factor
    }
    public static func fee(market: Market, premium: Double, shares: Int) -> Double {
        if market == .hk { return rounded(max(premium * Double(shares) * 0.002, 3) + 15 + (premium == 0.01 ? 0 : 3)) }
        return rounded(max(premium > 0.1 ? 0.65 : 0.15, 1.99) + 0.60 + 0.013 + 0.02 + 0.18 + 0.0003
                       + max(premium * Double(shares) * 0.0000206, 0.01) + 0.01)
    }
    public static func evaluate(_ e: OptionEvidence, policy p: EffectivePolicy, market: Market, now: Date) -> Evaluation {
        var gaps = e.unavailable
        func positive(_ value: Double?) -> Bool { value.map { $0.isFinite && $0 > 0 } ?? false }
        if !positive(e.tick) { gaps.append("最小价位缺失") }
        if (e.multiplier ?? 0) <= 0 { gaps.append("真实合约股数缺失或冲突") }
        if !e.spot.isFinite || e.spot <= 0 || !e.strike.isFinite || e.strike <= 0 || e.dte <= 0 { gaps.append("现价、行权价或期限无效") }
        if let date = e.spotObservedAt, (0...300).contains(now.timeIntervalSince(date)) {} else { gaps.append("标的现价时间缺失或过期") }
        if !(0...300).contains(now.timeIntervalSince(e.receivedAt)) { gaps.append("行情接收时间已过期") }
        // A verified fresh zero bid proves the contract cannot be sold, without requiring metrics.
        // Missing identity, contract size, tick or timestamps must never use this exception.
        if gaps.isEmpty, e.bid == 0, let ask = e.ask, ask.isFinite, ask >= 0 {
            return Evaluation(candidate: nil, reasons: [ask == 0 ? "当前没有有效买卖报价" : "当前没有有效买价"], incomplete: false)
        }
        if !positive(e.bid) || !positive(e.ask) || (e.ask ?? 0) < (e.bid ?? 0) { gaps.append("买卖报价缺失、为零或倒挂") }
        if !positive(e.iv) || !positive(e.rv) { gaps.append("IV 或期限匹配 RV 不可用") }
        if !positive(e.cnyRate) { gaps.append("CNY 汇率不可用") }
        if e.earningsBlocked == nil { gaps.append("财报日历覆盖不足") }
        if let delta = e.delta, delta.isFinite, abs(delta) <= 1,
           (e.strategy == .csp ? delta <= 0 : delta >= 0) {} else { gaps.append("Delta 缺失或符号无效") }
        guard gaps.isEmpty, let bid = e.bid, let ask = e.ask, let tick = e.tick, let shares = e.multiplier,
              let iv = e.iv, let rv = e.rv, let fx = e.cnyRate, let delta = e.delta else {
            return Evaluation(candidate: nil, reasons: gaps, incomplete: true)
        }
        guard let bidDec = Decimal(string: String(bid)),
              let askDec = Decimal(string: String(ask)),
              let tickDec = Decimal(string: String(tick)),
              tickDec > 0 else {
            return Evaluation(candidate: nil, reasons: ["报价或最小价位无效"], incomplete: true)
        }
        let midDec = (bidDec + askDec) / Decimal(2)
        var units = midDec / tickDec
        var ceiling = Decimal()
        NSDecimalRound(&ceiling, &units, 0, .up)
        let limit = NSDecimalNumber(decimal: ceiling * tickDec).doubleValue
        let mid = NSDecimalNumber(decimal: midDec).doubleValue
        let fees = fee(market: market, premium: limit, shares: shares)
        let net = rounded(limit * Double(shares) - fees)
        let collateral = rounded((e.strategy == .csp ? e.strike : e.spot) * Double(shares))
        let basis = e.strategy == .csp ? collateral - net : collateral
        guard net > 0, basis > 0 else { return Evaluation(candidate: nil, reasons: ["扣费后权利金或收益率基数不为正"], incomplete: false) }
        let holding = rounded(net / basis, digits: 10)
        let annual = rounded(net / basis * 365 / Double(e.dte), digits: 10)
        let spread = rounded((ask - bid) / mid, digits: 10)
        let distance = rounded(e.strategy == .csp ? (e.spot - (e.strike - net / Double(shares))) / e.spot : (e.strike - e.spot) / e.spot, digits: 10)
        var reasons: [String] = []
        if !(p.minDTE...p.maxDTE).contains(e.dte) { reasons.append("DTE 超出 \(p.minDTE)–\(p.maxDTE) 天") }
        if e.strike < p.minStrike || e.strike > p.maxStrike { reasons.append("行权价超出有效区间 \(p.minStrike)–\(p.maxStrike)") }
        if annual < p.advanced.minAnnualYield { reasons.append("年化收益率低于 \(p.advanced.minAnnualYield * 100)%") }
        if rounded(net * fx) < p.advanced.minNetPremiumCNY { reasons.append("每手净权利金低于 \(p.advanced.minNetPremiumCNY) CNY") }
        if spread > p.advanced.maxSpread { reasons.append("买卖价差过大") }
        if abs(delta) > p.maxDelta { reasons.append("绝对 Delta 超过 \(p.maxDelta)") }
        if rounded(iv / rv) < p.advanced.minIVRV { reasons.append("IV/RV 低于 \(p.advanced.minIVRV)") }
        if rounded(iv - rv) < p.advanced.minIVMinusRV { reasons.append("IV−RV 低于 \(p.advanced.minIVMinusRV)") }
        if e.earningsBlocked == true { reasons.append("到期前六天内有尚未公布的财报事件") }
        let candidate = Candidate(evidence: e, policy: p, sellLimit: limit, fee: fees, netPremium: net,
                                  holdingYield: holding, annualYield: annual, distance: distance, collateral: collateral, spread: spread)
        return Evaluation(candidate: reasons.isEmpty ? candidate : nil, reasons: reasons, incomplete: false)
    }
    public static func rank(_ candidates: [Candidate], acrossStocks: Bool = false) -> [Candidate] {
        var remaining = candidates.sorted { $0.holdingYield == $1.holdingYield ? $0.id < $1.id : $0.holdingYield > $1.holdingYield }
        var output: [Candidate] = []
        while let anchor = remaining.first?.holdingYield {
            let count = remaining.prefix { $0.holdingYield >= rounded(anchor - 0.002, digits: 10) }.count
            output += remaining.prefix(count).sorted { a, b in
                let firstA = a.evidence.strategy == .cc && !acrossStocks ? a.evidence.strike : a.distance
                let firstB = b.evidence.strategy == .cc && !acrossStocks ? b.evidence.strike : b.distance
                if firstA != firstB { return firstA > firstB }
                if a.spread != b.spread { return a.spread < b.spread }
                let oiA = a.evidence.openInterest, oiB = b.evidence.openInterest
                if (oiA != nil) != (oiB != nil) { return oiA != nil }
                if let oiA, let oiB, oiA != oiB { return oiA > oiB }
                if a.netPremium != b.netPremium { return a.netPremium > b.netPremium }
                if acrossStocks, a.evidence.stockID != b.evidence.stockID { return a.evidence.stockID < b.evidence.stockID }
                return a.id < b.id
            }
            remaining.removeFirst(count)
        }
        return output
    }
    public static func realizedVolatility(closes: [String: Double], sessions: [String], today: String, expiry: String) -> Double? {
        var cache = RVWindowCache(closes: closes, sessions: sessions, today: today)
        return cache.value(expiry: expiry)
    }

    // One cache belongs to one stock's immutable history and trading calendar in one scan.
    struct RVWindowCache {
        let closes: [String: Double]
        let ordered: [String]
        let today: String
        private(set) var windows: [Int: Double?] = [:]

        init(closes: [String: Double], sessions: [String], today: String) {
            self.closes = closes
            self.ordered = Array(Set(sessions)).sorted()
            self.today = today
        }

        mutating func value(expiry: String) -> Double? {
            let remaining = ordered.filter { $0 >= today && $0 <= expiry }.count
            guard remaining > 0 else { return nil }
            let count = max(20, remaining)
            if let index = windows.index(forKey: count) { return windows[index].value }
            let result = calculate(count: count)
            windows.updateValue(result, forKey: count)
            return result
        }

        private func calculate(count: Int) -> Double? {
            let required = ordered.filter { $0 < today }.suffix(count + 1)
            guard required.count == count + 1 else { return nil }
            let values = required.compactMap { closes[$0] }.filter { $0.isFinite && $0 > 0 }
            guard values.count == required.count else { return nil }
            let returns = zip(values, values.dropFirst()).map { log($1 / $0) }
            let mean = returns.reduce(0, +) / Double(count)
            let variance = returns.reduce(0) { $0 + pow($1 - mean, 2) } / Double(count - 1)
            let result = StrategyEngine.rounded(sqrt(variance * 252))
            return result > 0 ? result : nil
        }
    }
}
