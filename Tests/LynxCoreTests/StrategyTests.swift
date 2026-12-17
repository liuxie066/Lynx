import Foundation
import Testing
@testable import LynxCore

struct Golden: Decodable {
    let strategy: Strategy; let market: Market; let shares: Int
    let spot, strike, bid, ask, tick, fee, net, holding, annual, distance, limit: Double
    let breakEvenPrice, maxLossPerContract: Double?
}
func evidence(strategy: Strategy = .csp, id: String = "us.TEST1", shares: Int? = 50) -> OptionEvidence {
    OptionEvidence(id: id, stockID: "us.TEST", strategy: strategy, expiry: "2026-12-08", dte: 14,
                   spot: 100, strike: strategy == .csp ? 95 : 105, multiplier: shares, bid: 2.01, ask: 2.12,
                   tick: 0.05, openInterest: 0, delta: strategy == .csp ? -0.3 : 0.3, iv: 0.4, rv: 0.2,
                   cnyRate: 7, earningsBlocked: false, receivedAt: Date())
}
func policy(strategy: Strategy = .csp, market: Market = .us) throws -> EffectivePolicy {
    var settings = StrategySettings(); settings.enabled = true
    settings.maxStrike = strategy == .csp ? "100" : ""
    settings.minStrike = strategy == .cc ? "100" : ""
    return try EffectivePolicy(settings: settings, strategy: strategy, market: market, spot: 100)
}
@Test func fixedInputsMatchOMGoldenMetrics() throws {
    let rows = try JSONDecoder().decode([Golden].self, from: Data(contentsOf: Bundle.module.url(forResource: "om-metrics", withExtension: "json")!))
    for row in rows {
        var e = evidence(strategy: row.strategy, shares: row.shares)
        e.bid = row.bid; e.ask = row.ask; e.tick = row.tick; e.cnyRate = row.market == .us ? 7 : 0.9
        let result = StrategyEngine.evaluate(e, policy: try policy(strategy: row.strategy, market: row.market), market: row.market, now: Date())
        let c = try #require(result.candidate)
        #expect(c.cspRiskMetrics?.breakEvenPrice == row.breakEvenPrice)
        #expect(c.cspRiskMetrics?.maxLossPerContract == row.maxLossPerContract)
        #expect(abs(c.fee - row.fee) < 1e-6)
        #expect(abs(c.netPremium - row.net) < 1e-6)
        #expect(abs(c.sellLimit - row.limit) < 1e-9)
        #expect(abs(c.holdingYield - row.holding) < 1e-10)
        #expect(abs(c.annualYield - row.annual) < 1e-10)
        #expect(abs(c.distance - row.distance) < 1e-10)
        #expect(c.collateral == row.strike * Double(row.shares) || row.strategy == .cc)
    }
}
@Test func unknownMultiplierRVAndEarningsNeverBecomeZeroOrRecommendation() throws {
    let p = try policy()
    var e = evidence(shares: nil)
    #expect(StrategyEngine.evaluate(e, policy: p, market: .us, now: Date()).incomplete)
    e = evidence(); e.rv = nil
    #expect(StrategyEngine.evaluate(e, policy: p, market: .us, now: Date()).candidate == nil)
    e = evidence(); e.earningsBlocked = nil
    #expect(StrategyEngine.evaluate(e, policy: p, market: .us, now: Date()).incomplete)
    e = evidence(); e.earningsBlocked = true
    let blocked = StrategyEngine.evaluate(e, policy: p, market: .us, now: Date())
    #expect(blocked.candidate == nil && !blocked.incomplete)
    e = evidence(); e.bid = 0
    #expect(!StrategyEngine.evaluate(e, policy: p, market: .us, now: Date()).incomplete)
    e = evidence(); e.delta = 0.3
    #expect(StrategyEngine.evaluate(e, policy: p, market: .us, now: Date()).incomplete)
}
func rankedCandidate(_ id: String, yield: Double, distance: Double, strike: Double = 100, oi: Int? = 0, strategy: Strategy = .csp) throws -> Candidate {
    var e = evidence(strategy: strategy, id: id); e.strike = strike; e.openInterest = oi; e.stockID = id
    return Candidate(evidence: e, policy: try policy(strategy: strategy), sellLimit: 2, fee: 3, netPremium: 97,
                     holdingYield: yield, annualYield: yield, distance: distance, collateral: 5000, spread: 0.1)
}
@Test func returnBandsAnchorAtMaximumAndBoundaryIsInclusive() throws {
    let a = try rankedCandidate("a", yield: 0.020, distance: 0.01)
    let b = try rankedCandidate("b", yield: 0.018, distance: 0.02)
    let c = try rankedCandidate("c", yield: 0.0165, distance: 0.99)
    #expect(StrategyEngine.rank([c, a, b]).map(\.id) == ["b", "a", "c"])
}
@Test func crossStockCCUsesPercentageAndKnownOIBeatsUnknown() throws {
    let a = try rankedCandidate("a", yield: 0.02, distance: 0.01, strike: 500, strategy: .cc)
    let b = try rankedCandidate("b", yield: 0.02, distance: 0.08, strike: 100, strategy: .cc)
    #expect(StrategyEngine.rank([a,b]).first?.id == "a")
    #expect(StrategyEngine.rank([a,b], acrossStocks: true).first?.id == "b")
    let unknown = try rankedCandidate("a", yield: 0.02, distance: 0.1, oi: nil)
    let zero = try rankedCandidate("z", yield: 0.02, distance: 0.1, oi: 0)
    #expect(StrategyEngine.rank([unknown,zero]).first?.id == "z")
}
@Test func rvRequiresEveryCompletedSessionAndExcludesToday() {
    let sessions = (1...31).map { String(format: "2026-10-%02d", $0) }
    var closes = Dictionary(uniqueKeysWithValues: sessions.map { ($0, 100 + Double(Int($0.suffix(2))!) * (Int($0.suffix(2))! % 2 == 0 ? 0.4 : 0.1)) })
    let rv = StrategyEngine.realizedVolatility(closes: closes, sessions: sessions, today: "2026-10-25", expiry: "2026-10-30")
    #expect(rv != nil)
    closes["2026-10-25"] = 100000
    #expect(StrategyEngine.realizedVolatility(closes: closes, sessions: sessions, today: "2026-10-25", expiry: "2026-10-30") == rv)
    closes.removeValue(forKey: "2026-10-20")
    #expect(StrategyEngine.realizedVolatility(closes: closes, sessions: sessions, today: "2026-10-25", expiry: "2026-10-30") == nil)
}
@Test func marketDatesRespectDSTAndHKPadding() throws {
    #expect(MarketDate.distance(from: "2026-03-07", to: "2026-03-09", market: .us) == 2)
    #expect(try WatchStock(market: .hk, code: "700").code == "00700")
    #expect(try policy(market: .us).maxDTE == 60)
    #expect(try policy(market: .hk).maxDTE == 90)
}
@Test func notificationsIgnorePricesAndIncompleteResultsAndResetOnConfigurationChange() throws {
    let stock = try WatchStock(market: .us, code: "TEST")
    var row = StockResult(stock: stock, strategy: .csp)
    row.candidates = [try rankedCandidate("a", yield: 0.02, distance: 0.1)]
    var result = MarketResult(market: .us, startedAt: Date(), completedAt: Date(), stocks: [row])
    var record = MarketRecord()
    #expect(record.accept(result).isEmpty)
    result.stocks[0].candidates = [try rankedCandidate("a", yield: 0.03, distance: 0.2)]
    #expect(record.accept(result).isEmpty)
    result.stocks[0].incomplete = true; result.stocks[0].candidates = []
    #expect(record.accept(result).isEmpty)
    #expect(record.baseline["CSP"] == ["a"])
    result.stocks[0].incomplete = false
    #expect(record.accept(result) == [.csp])
    record.invalidate()
    #expect(record.accept(result).isEmpty)
}
@Test func fxRejectsWrongPairMissingTimeAndStaleSessions() throws {
    let now = try #require(MarketDate.formatter(.hk, format: "yyyyMMddHHmmss").date(from: "20261124160000"))
    let fresh = "v_whUSDCNY=\"x~x~USDCNY~7.2~x~20261124150000\";"
    #expect(ExchangeRates.parse(fresh, now: now)[.us] == 7.2)
    #expect(ExchangeRates.parse(fresh.replacingOccurrences(of: "20261124150000", with: "20261120150000"), now: now).isEmpty)
    #expect(ExchangeRates.parse(fresh.replacingOccurrences(of: "~USDCNY~", with: "~EURCNY~"), now: now).isEmpty)
}
@Test func hkOfficialFutureCalendarRequiresProviderAgreement() {
    let calendar = HKCalendar.schedule2027()
    #expect(calendar["2027-02-08"] == nil)
    #expect(calendar["2027-02-05"] == 1)
    #expect(calendar["2027-01-04"] == 0)
    #expect(HKCalendar.agrees(provider: [:], schedule: calendar))
    #expect(!HKCalendar.agrees(provider: ["2027-02-08":0], schedule: calendar))
    #expect(!HKCalendar.agrees(provider: ["2027-02-05":0], schedule: calendar))
}
@Test func scanCompletionRechecksQuoteAndSpotFreshness() throws {
    var row = StockResult(stock: try WatchStock(market: .us, code: "TEST"), strategy: .csp)
    row.candidates = [try rankedCandidate("a", yield: 0.02, distance: 0.1)]
    var result = MarketResult(market: .us, startedAt: Date(), completedAt: Date(), stocks: [row])
    result.finish(at: Date().addingTimeInterval(301))
    #expect(!result.complete)
    #expect(result.stocks[0].candidates.isEmpty)
    #expect(!result.stocks[0].reasons.isEmpty)
}

@Test(arguments: Strategy.allCases)
func defaultDeltaBoundaryIsInclusiveAndRejects036And040(strategy: Strategy) throws {
    for market in Market.allCases {
        let p = try policy(strategy: strategy, market: market)
        #expect(p.maxDelta == 0.35)
        for absoluteDelta in [0.35, 0.36, 0.40] {
            var e = evidence(strategy: strategy)
            e.delta = strategy == .csp ? -absoluteDelta : absoluteDelta
            let result = StrategyEngine.evaluate(e, policy: p, market: market, now: Date())
            #expect(!result.incomplete)
            if absoluteDelta == 0.35 {
                #expect(result.candidate != nil)
                #expect(result.reasons.isEmpty)
            } else {
                #expect(result.candidate == nil)
                #expect(result.reasons == ["绝对 Delta 超过 0.35"])
            }
        }
    }
}

@Test(arguments: Strategy.allCases)
func saved040DeltaConfigurationStillAllows040(strategy: Strategy) throws {
    let saved = Data(#"{"schemaVersion":1,"port":11111,"stocks":[],"marketDefaults":{"us":{"maxAbsoluteDelta":0.40}}}"#.utf8)
    let configuration = try JSONDecoder().decode(AppConfiguration.self, from: saved)
    let defaults = configuration.effectiveMarketDefaults(for: .us)
    #expect(defaults.maxAbsoluteDelta == 0.40)
    var settings = StrategySettings()
    settings.enabled = true
    settings.maxStrike = strategy == .csp ? "100" : ""
    settings.minStrike = strategy == .cc ? "100" : ""
    let p = try EffectivePolicy(settings: settings, strategy: strategy, market: .us, spot: 100, defaults: defaults)
    #expect(p.maxDelta == 0.40)
    var e = evidence(strategy: strategy)
    e.delta = strategy == .csp ? -0.40 : 0.40
    let result = StrategyEngine.evaluate(e, policy: p, market: .us, now: Date())
    #expect(result.candidate != nil)
    #expect(result.reasons.isEmpty && !result.incomplete)
}

private let zeroQuotePairs: [(Double, Double)] = [(0, 2), (0, 0)]

// Explicit timestamps keep these classification tests independent of wall-clock freshness.
private func zeroQuoteEvidence(strategy: Strategy, bid: Double?, ask: Double?, now: Date) -> OptionEvidence {
    var e = evidence(strategy: strategy)
    e.bid = bid; e.ask = ask
    e.receivedAt = now
    e.spotObservedAt = now
    return e
}

@Test(arguments: Strategy.allCases)
func zeroQuotesWithMissingMetricsRemainOrdinaryExclusions(strategy: Strategy) throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let p = try policy(strategy: strategy)
    let missingMetrics: [(String, (inout OptionEvidence) -> Void)] = [
        ("IV", { $0.iv = nil }),
        ("RV", { $0.rv = nil }),
        ("FX", { $0.cnyRate = nil }),
        ("Delta", { $0.delta = nil }),
        ("earnings", { $0.earningsBlocked = nil }),
        ("all", { $0.iv = nil; $0.rv = nil; $0.cnyRate = nil; $0.delta = nil; $0.earningsBlocked = nil })
    ]
    for (bid, ask) in zeroQuotePairs {
        for (metric, remove) in missingMetrics {
            var e = zeroQuoteEvidence(strategy: strategy, bid: bid, ask: ask, now: now)
            remove(&e)
            let result = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
            #expect(result.candidate == nil, "\(strategy) \(bid)/\(ask): \(metric)")
            #expect(!result.incomplete, "\(strategy) \(bid)/\(ask): \(metric)")
            #expect(!result.reasons.isEmpty)
        }
    }
}

@Test(arguments: Strategy.allCases)
func zeroQuotesCannotHideBaseEvidenceGaps(strategy: Strategy) throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let p = try policy(strategy: strategy)
    let gaps: [(String, (inout OptionEvidence) -> Void)] = [
        ("identity", { $0.unavailable = ["合约身份字段不一致"] }),
        ("receipt stale", { $0.receivedAt = now.addingTimeInterval(-301) }),
        ("receipt future", { $0.receivedAt = now.addingTimeInterval(1) }),
        ("spot time missing", { $0.spotObservedAt = nil }),
        ("spot time stale", { $0.spotObservedAt = now.addingTimeInterval(-301) }),
        ("spot time future", { $0.spotObservedAt = now.addingTimeInterval(1) }),
        ("tick missing", { $0.tick = nil }),
        ("tick zero", { $0.tick = 0 }),
        ("tick negative", { $0.tick = -0.01 }),
        ("tick nonfinite", { $0.tick = .infinity }),
        ("multiplier missing", { $0.multiplier = nil }),
        ("multiplier zero", { $0.multiplier = 0 }),
        ("multiplier negative", { $0.multiplier = -1 }),
        ("spot zero", { $0.spot = 0 }),
        ("spot negative", { $0.spot = -1 }),
        ("spot nonfinite", { $0.spot = .nan }),
        ("strike zero", { $0.strike = 0 }),
        ("strike nonfinite", { $0.strike = .infinity }),
        ("dte zero", { $0.dte = 0 })
    ]
    for (bid, ask) in zeroQuotePairs {
        for (name, introduce) in gaps {
            var e = zeroQuoteEvidence(strategy: strategy, bid: bid, ask: ask, now: now)
            introduce(&e)
            let result = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
            #expect(result.candidate == nil, "\(strategy) \(bid)/\(ask): \(name)")
            #expect(result.incomplete, "\(strategy) \(bid)/\(ask): \(name)")
            #expect(!result.reasons.isEmpty)
        }
    }
}

@Test(arguments: Strategy.allCases)
func malformedQuotesRemainIncomplete(strategy: Strategy) throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let p = try policy(strategy: strategy)
    let abnormal: [(Double?, Double?)] = [
        (nil, 0), (0, nil), (nil, 2), (2, nil), (1, 0),
        (-1, 0), (0, -1), (-1, 2), (2, -1),
        (.nan, 0), (0, .nan), (.infinity, 0), (0, .infinity),
        (.nan, 2), (2, .infinity), (2, 1)
    ]
    for (bid, ask) in abnormal {
        let e = zeroQuoteEvidence(strategy: strategy, bid: bid, ask: ask, now: now)
        let result = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
        #expect(result.candidate == nil)
        #expect(result.incomplete)
        #expect(!result.reasons.isEmpty)
    }
}

@Test(arguments: Strategy.allCases)
func zeroQuoteExclusionsAdvanceNotificationBaselineButEvidenceGapsDoNot(strategy: Strategy) throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let p = try policy(strategy: strategy)
    let stock = try WatchStock(market: .us, code: "TEST")
    for (bid, ask) in zeroQuotePairs {
        var seed = StockResult(stock: stock, strategy: strategy)
        var seedEvidence = zeroQuoteEvidence(strategy: strategy, bid: 2.01, ask: 2.12, now: now)
        seedEvidence.id = "previous"
        seed.candidates = [Candidate(evidence: seedEvidence, policy: p, sellLimit: 2, fee: 3,
                                     netPremium: 97, holdingYield: 0.02, annualYield: 0.02,
                                     distance: 0.1, collateral: 5000, spread: 0.1)]
        var record = MarketRecord()
        let seeded = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [seed])
        #expect(record.accept(seeded).isEmpty)
        #expect(record.baseline[strategy.rawValue] == ["previous"])

        var e = zeroQuoteEvidence(strategy: strategy, bid: bid, ask: ask, now: now)
        e.iv = nil; e.rv = nil; e.delta = nil; e.cnyRate = nil; e.earningsBlocked = nil
        e.unavailable = ["合约身份字段不一致"]
        let missing = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
        var row = StockResult(stock: stock, strategy: strategy)
        row.incomplete = missing.incomplete; row.reasons = missing.reasons
        let incomplete = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [row])
        #expect(!incomplete.complete)
        #expect(record.accept(incomplete).isEmpty)
        #expect(record.baseline[strategy.rawValue] == ["previous"])

        e.unavailable = []
        let excluded = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
        row.incomplete = excluded.incomplete; row.reasons = excluded.reasons
        let complete = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [row])
        #expect(complete.complete)
        #expect(record.accept(complete) == [strategy])
        #expect(record.baseline[strategy.rawValue] == [])
        #expect(record.lastSuccess == now)
        #expect(record.accept(complete).isEmpty)
    }
}

@Test(arguments: Strategy.allCases)
func zeroQuoteClassificationPreservesValidFreshnessBoundaries(strategy: Strategy) throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let p = try policy(strategy: strategy)
    for (bid, ask) in zeroQuotePairs {
        for age in [TimeInterval(0), TimeInterval(300)] {
            var e = zeroQuoteEvidence(strategy: strategy, bid: bid, ask: ask, now: now)
            e.receivedAt = now.addingTimeInterval(-age)
            e.spotObservedAt = now.addingTimeInterval(-age)
            let result = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
            #expect(result.candidate == nil)
            #expect(!result.incomplete)
            #expect(result.reasons == [ask == 0 ? "当前没有有效买卖报价" : "当前没有有效买价"])
        }
    }
}

@Test func midpointSellLimitUsesExactDecimalWithoutBinaryFloatTickInflation() throws {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    var settings = StrategySettings()
    settings.enabled = true
    settings.maxStrike = "100"
    var overrides = AdvancedOverrides()
    overrides.maxSpread = 0.9
    overrides.minAnnualYield = 0.01
    overrides.minNetPremiumCNY = 1
    settings.overrides = overrides
    let p = try EffectivePolicy(settings: settings, strategy: .csp, market: .us, spot: 100)
    let cases: [(bid: Double, ask: Double, tick: Double, expectedLimit: Double)] = [
        (2.10, 2.20, 0.05, 2.15),
        (0.20, 0.40, 0.01, 0.30),
        (0.10, 0.20, 0.05, 0.15),
        (2.10, 2.15, 0.05, 2.15)
    ]
    for item in cases {
        let e = OptionEvidence(
            id: "us.AAPL261218P00095000",
            stockID: "us.AAPL",
            strategy: .csp,
            expiry: "2026-12-18",
            dte: 14,
            spot: 100,
            strike: 95,
            multiplier: 100,
            bid: item.bid,
            ask: item.ask,
            tick: item.tick,
            openInterest: 500,
            delta: -0.20,
            iv: 0.35,
            rv: 0.20,
            cnyRate: 7.2,
            earningsBlocked: false,
            receivedAt: now,
            spotObservedAt: now
        )
        let eval = StrategyEngine.evaluate(e, policy: p, market: .us, now: now)
        let candidate = try #require(eval.candidate)
        #expect(candidate.sellLimit == item.expectedLimit)
    }
}
