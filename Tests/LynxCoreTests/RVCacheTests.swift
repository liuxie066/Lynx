import Foundation
import Testing
@testable import LynxCore

private func rvFixture() -> (sessions: [String], closes: [String: Double]) {
    let sessions = (0..<100).map { MarketDate.adding($0, to: "2026-01-01", market: .us)! }
    let closes = Dictionary(uniqueKeysWithValues: sessions.enumerated().map { index, day in
        (day, 100 + Double(index) * (index.isMultiple(of: 2) ? 0.4 : 0.1))
    })
    return (sessions, closes)
}

@Test func rvCacheReusesEffectiveWindowAndSeparatesLongWindows() {
    let fixture = rvFixture()
    let today = fixture.sessions[50]
    var cache = StrategyEngine.RVWindowCache(closes: fixture.closes, sessions: fixture.sessions.reversed() + fixture.sessions, today: today)
    let short = cache.value(expiry: fixture.sessions[55])
    #expect(short != nil)
    #expect(cache.value(expiry: fixture.sessions[60]) == short)
    #expect(cache.windows.count == 1)
    #expect(cache.windows.index(forKey: 20) != nil)
    let long = cache.value(expiry: fixture.sessions[75])
    #expect(long != nil)
    #expect(cache.windows.count == 2)
    #expect(cache.windows.index(forKey: 26) != nil)
    #expect(cache.ordered == fixture.sessions)
    #expect(short == StrategyEngine.realizedVolatility(closes: fixture.closes, sessions: fixture.sessions, today: today, expiry: fixture.sessions[55]))
}

@Test func rvCacheRetainsComputedNilForMissingAndZeroVarianceWindows() {
    let fixture = rvFixture()
    for closes in [fixture.closes.filter { $0.key != fixture.sessions[45] }, fixture.closes.mapValues { _ in 100.0 }] {
        var cache = StrategyEngine.RVWindowCache(closes: closes, sessions: fixture.sessions, today: fixture.sessions[50])
        #expect(cache.value(expiry: fixture.sessions[55]) == nil)
        let index = cache.windows.index(forKey: 20)
        #expect(index != nil)
        #expect(cache.value(expiry: fixture.sessions[60]) == nil)
        #expect(cache.windows.count == 1)
    }
}

@Test func rvCacheExcludesTodayAndRejectsInsufficientOrInvalidHistory() {
    let fixture = rvFixture()
    let today = fixture.sessions[50]
    var reference = StrategyEngine.RVWindowCache(closes: fixture.closes, sessions: fixture.sessions, today: today)
    let expected = reference.value(expiry: fixture.sessions[55])
    var changed = fixture.closes
    changed[today] = 1_000_000
    var cache = StrategyEngine.RVWindowCache(closes: changed, sessions: fixture.sessions, today: today)
    #expect(cache.value(expiry: fixture.sessions[55]) == expected)
    #expect(cache.value(expiry: fixture.sessions[49]) == nil)
    for invalid in [0.0, -1.0, Double.nan, Double.infinity] {
        changed[fixture.sessions[45]] = invalid
        var invalidCache = StrategyEngine.RVWindowCache(closes: changed, sessions: fixture.sessions, today: today)
        #expect(invalidCache.value(expiry: fixture.sessions[55]) == nil)
    }
    var insufficient = StrategyEngine.RVWindowCache(closes: fixture.closes, sessions: fixture.sessions, today: fixture.sessions[10])
    #expect(insufficient.value(expiry: fixture.sessions[15]) == nil)
    #expect(insufficient.windows.index(forKey: 20) != nil)
}

@Test func marketRecordUsesFirstPreviousRankForDuplicateIDs() throws {
    let stock = try WatchStock(market: .us, code: "TEST")
    var row = StockResult(stock: stock, strategy: .csp)
    row.candidates = [try rankedCandidate("a", yield: 0.02, distance: 0.1)]
    let result = MarketResult(market: .us, startedAt: Date(), completedAt: Date(), stocks: [row])
    var record = MarketRecord()
    record.previousRanking = [Strategy.csp.rawValue: ["b", "a", "a"]]
    #expect(record.accept(result).isEmpty)
    #expect(record.changes["a"] == "上升 1 位")
    #expect(record.baseline[Strategy.csp.rawValue] == ["a"])
}
