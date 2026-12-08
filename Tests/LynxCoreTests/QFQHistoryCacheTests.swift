import Foundation
import Testing
@testable import LynxCore

private struct QFQFixtureFile: Codable {
    var schemaVersion = 1
    var provider = "opend"
    var adjustment = "qfq"
    var stocks: [String: QFQHistoryBucket]
}

private struct HistoryFixture {
    let today = "2026-12-01"
    let stock: WatchStock
    let sessions: [String]
    let rows: [String: Double]
    init(market: Market = .us, code: String = "AAPL") throws {
        stock = try WatchStock(market: market, code: code)
        sessions = (-400...150).map { MarketDate.adding($0, to: "2026-12-01", market: market)! }
        rows = Dictionary(uniqueKeysWithValues: sessions.enumerated().filter { $0.element < "2026-12-01" }.map { ($0.element, 100 + Double($0.offset % 13)) })
    }
    var first: String { MarketDate.adding(-400, to: today, market: stock.market)! }
    var overlap: String { Array(sessions.filter { $0 < today }.suffix(5)).first! }
    var expiry: String { MarketDate.adding(10, to: today, market: stock.market)! }
    func slice(begin: String, end: String, source: [String: Double]? = nil) -> [String: Double] {
        (source ?? rows).filter { $0.key >= begin && $0.key < end }
    }
    func load(_ cache: QFQHistoryCache, today: String? = nil, expiries: [String]? = nil, calendarEnd: String? = nil, sessions: [String]? = nil,
              fetch: (String, String) throws -> [String: Double]) throws -> [String: Double] {
        try cache.closes(stock: stock, today: today ?? self.today, sessions: sessions ?? self.sessions, expiries: expiries ?? [expiry], calendarEnd: calendarEnd ?? expiry, fetch: fetch)
    }
}

private func qfqTemporaryURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Lynx-QFQ-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("history.json")
}
private func writeQFQ(_ file: QFQFixtureFile, to url: URL) throws {
    try JSONEncoder().encode(file).write(to: url)
}
private func readQFQ(_ url: URL) throws -> QFQFixtureFile {
    try JSONDecoder().decode(QFQFixtureFile.self, from: Data(contentsOf: url))
}
private func bucket(_ fixture: HistoryFixture) -> QFQHistoryBucket {
    QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: fixture.today, closes: fixture.rows)
}

@Suite(.serialized)
struct QFQHistoryCacheTests {
@Test func coldAndHotHistoryUseFullThenFiveDateOverlapEvenSameDay() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let cache = QFQHistoryCache(url: url)
    var ranges: [(String, String)] = []
    let cold = try fixture.load(cache) { begin, end in
        ranges.append((begin, end)); return fixture.slice(begin: begin, end: end)
    }
    #expect(ranges.count == 1)
    #expect(ranges[0].0 == fixture.first && ranges[0].1 == fixture.today)
    #expect(cold == fixture.rows)
    let hot = try fixture.load(cache) { begin, end in
        ranges.append((begin, end)); return fixture.slice(begin: begin, end: end)
    }
    #expect(ranges.count == 2)
    #expect(ranges[1].0 == fixture.overlap && ranges[1].1 == fixture.today)
    #expect(hot == cold)
}

@Test func persistedHistoryRevalidatesOverlapAcrossDays() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: url)
    let tomorrow = MarketDate.adding(1, to: fixture.today, market: fixture.stock.market)!
    var updated = fixture.rows; updated[fixture.today] = 115
    var ranges: [(String, String)] = []
    let cache = QFQHistoryCache(url: url)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
    let actual = try fixture.load(cache, today: tomorrow) { begin, end in
        ranges.append((begin, end)); return fixture.slice(begin: begin, end: end, source: updated)
    }
    #expect(ranges.count == 1)
    #expect(ranges.first?.0 == fixture.overlap && ranges.first?.1 == tomorrow)
    #expect(actual[fixture.today] == 115)
    let newH = MarketDate.adding(-400, to: tomorrow, market: fixture.stock.market)!
    #expect(actual.count == fixture.rows.count)
    #expect(actual[fixture.first] == nil)
    #expect(cache.dirtyUpserts[fixture.stock.id]?.coveredFrom == newH)
    #expect(cache.dirtyUpserts[fixture.stock.id]?.completedBefore == tomorrow)
    cache.flush()
    let saved = try #require(try readQFQ(url).stocks[fixture.stock.id])
    #expect(try qfqFileIdentity(url).modified != Date(timeIntervalSince1970: 1))
    #expect(saved.coveredFrom == newH && saved.completedBefore == tomorrow)
    #expect(saved.rowsHash == QFQHistoryBucket.hash(coveredFrom: newH, completedBefore: tomorrow, closes: actual))
}

@Test func overlapRevisionAboveToleranceReloadsWholeHistory() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: url)
    var revised = fixture.rows
    revised[fixture.overlap] = revised[fixture.overlap]! * 0.5
    revised[fixture.first] = revised[fixture.first]! * 0.5
    var ranges: [String] = []
    let cache = QFQHistoryCache(url: url)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
    let actual = try fixture.load(cache) { begin, end in
        ranges.append(begin); return fixture.slice(begin: begin, end: end, source: revised)
    }
    #expect(ranges == [fixture.overlap, fixture.first])
    #expect(actual == revised)
    #expect(cache.dirtyUpserts.index(forKey: fixture.stock.id) != nil)
    cache.flush()
    #expect(try qfqFileIdentity(url).modified != Date(timeIntervalSince1970: 1))
    #expect(try readQFQ(url).stocks[fixture.stock.id]?.closes == revised)
}

@Test func exactAbsoluteToleranceDoesNotReloadWholeHistory() throws {
    let fixture = try HistoryFixture()
    var large = fixture.rows
    for date in fixture.sessions where date < fixture.today { large[date] = 0.000000000001 }
    let old = QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: fixture.today, closes: large)
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: old]), to: url)
    var ranges: [String] = []
    _ = try fixture.load(QFQHistoryCache(url: url)) { begin, end in
        ranges.append(begin)
        return fixture.slice(begin: begin, end: end, source: large).mapValues { $0 + 0.000000000001 }
    }
    #expect(ranges == [fixture.overlap])
}

@Test func missingOverlapReloadFailureNeverFallsBackToOldCloses() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: url)
    let cache = QFQHistoryCache(url: url)
    var ranges: [String] = []
    do {
        _ = try fixture.load(cache) { begin, end in
            ranges.append(begin)
            if ranges.count == 1 { return fixture.slice(begin: begin, end: end).filter { $0.key != fixture.overlap } }
            throw OpenDError.timeout
        }
        Issue.record("A failed revision reload must propagate")
    } catch let error as OpenDError { #expect(error == .timeout) }
    #expect(ranges == [fixture.overlap, fixture.first])
    #expect(cache.dirtyRemovals.contains(fixture.stock.id))
    #expect(cache.dirtyUpserts.index(forKey: fixture.stock.id) == nil)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
    cache.flush()
    #expect(try qfqFileIdentity(url).modified != Date(timeIntervalSince1970: 1))
    #expect(try readQFQ(url).stocks.index(forKey: fixture.stock.id) == nil)
}

@Test func cacheHashIncludesRangeAndIgnoresDictionaryInsertionOrder() throws {
    // Golden bytes independently encoded with Python struct.pack(">d", value) and hashlib.sha256.
    #expect(QFQHistoryBucket.hash(coveredFrom: "2026-01-01", completedBefore: "2026-01-04", closes: ["2026-01-02": 1.0, "2026-01-03": 2.5]) == "0138b60e3d47b26dc8c2ae9c6e5fe5cd7754e168be1db582d5ae1782876982ff")
    let fixture = try HistoryFixture()
    let forward = fixture.rows.sorted { $0.key < $1.key }
    let reverse = Dictionary(uniqueKeysWithValues: forward.reversed().map { ($0.key, $0.value) })
    let hash = QFQHistoryBucket.hash(coveredFrom: fixture.first, completedBefore: fixture.today, closes: fixture.rows)
    #expect(hash == QFQHistoryBucket.hash(coveredFrom: fixture.first, completedBefore: fixture.today, closes: reverse))
    #expect(hash != QFQHistoryBucket.hash(coveredFrom: fixture.overlap, completedBefore: fixture.today, closes: fixture.rows))
}

@Test func readIsLazyAndCorruptTopOrBucketFallsBackToColdFetch() throws {
    let fixture = try HistoryFixture()
    for corruption in ["schemaVersion", "provider", "adjustment", "rowsHash", "coveredFrom", "price", "date", "future"] {
        let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cache = QFQHistoryCache(url: url)
        let data = try JSONEncoder().encode(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        if corruption == "schemaVersion" { object["schemaVersion"] = 999 }
        else if corruption == "provider" { object["provider"] = "other" }
        else if corruption == "adjustment" { object["adjustment"] = "none" }
        else {
            var stocks = try #require(object["stocks"] as? [String: [String: Any]])
            var entry = try #require(stocks[fixture.stock.id])
            if corruption == "rowsHash" { entry["rowsHash"] = "bad-hash" }
            else if corruption == "coveredFrom" { entry["coveredFrom"] = "2026-99-99" }
            else {
                var closes = try #require(entry["closes"] as? [String: Double])
                if corruption == "price" { closes[fixture.overlap] = 0 }
                else if corruption == "date" { closes["not-a-date"] = 123 }
                else { closes[fixture.today] = 123 }
                entry["closes"] = closes
            }
            if corruption != "rowsHash", let coveredFrom = entry["coveredFrom"] as? String,
               let completedBefore = entry["completedBefore"] as? String, let closes = entry["closes"] as? [String: Double] {
                entry["rowsHash"] = QFQHistoryBucket.hash(coveredFrom: coveredFrom, completedBefore: completedBefore, closes: closes)
            }
            stocks[fixture.stock.id] = entry; object["stocks"] = stocks
        }
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        var ranges: [String] = []
        let actual = try fixture.load(cache) { begin, end in
            ranges.append(begin); return fixture.slice(begin: begin, end: end)
        }
        #expect(ranges == [fixture.first])
        #expect(actual == fixture.rows)
    }
}

@Test func mergeOnWritePreservesOtherStocksAndMarkets() throws {
    let us = try HistoryFixture()
    let hk = try HistoryFixture(market: .hk, code: "00700")
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let first = QFQHistoryCache(url: url), second = QFQHistoryCache(url: url)
    _ = try us.load(first) { us.slice(begin: $0, end: $1) }
    _ = try hk.load(second) { hk.slice(begin: $0, end: $1) }
    first.flush(); second.flush()
    let saved = try readQFQ(url)
    #expect(saved.stocks[us.stock.id]?.closes == us.rows)
    #expect(saved.stocks[hk.stock.id]?.closes == hk.rows)
}

@Test func cacheWriteFailureDoesNotDiscardFreshHistory() throws {
    let fixture = try HistoryFixture()
    let directory = try qfqTemporaryURL().deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: directory) }
    let blocker = directory.appendingPathComponent("file")
    try Data("not a directory".utf8).write(to: blocker)
    let cache = QFQHistoryCache(url: blocker.appendingPathComponent("history.json"))
    let actual = try fixture.load(cache) { fixture.slice(begin: $0, end: $1) }
    cache.flush()
    #expect(actual == fixture.rows)
}
@Test func futureCalendarRVHoleMovesOverlapStartEarlierForBothMarkets() throws {
    for market in [Market.us, .hk] {
        let fixture = try HistoryFixture(market: market, code: market == .us ? "AAPL" : "00700")
        let hole = MarketDate.adding(-30, to: fixture.today, market: market)!
        let truncated = fixture.rows.filter { $0.key != hole }
        let old = QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: fixture.today, closes: truncated)
        let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: old]), to: url)
        let official = market == .us ? USCalendar.schedule2027() : HKCalendar.schedule2027()
        let sessions = fixture.sessions.filter { $0 <= "2026-12-31" } + official.keys.filter { $0 <= "2027-02-19" }
        var starts: [String] = []
        let actual = try fixture.load(QFQHistoryCache(url: url), expiries: ["2027-01-15", "2027-02-19"], calendarEnd: "2027-02-19", sessions: sessions) { begin, end in
            starts.append(begin); return fixture.slice(begin: begin, end: end)
        }
        #expect(starts == [hole])
        #expect(actual[hole] == fixture.rows[hole])
        #expect(StrategyEngine.realizedVolatility(closes: actual, sessions: sessions, today: fixture.today, expiry: "2027-02-19") != nil)
    }
}

@Test func nilURLAlwaysFetchesColdAndNeverAccumulatesDirtyState() throws {
    let fixture = try HistoryFixture()
    let cache = QFQHistoryCache(url: nil)
    var starts: [String] = []
    for _ in 0..<2 {
        _ = try fixture.load(cache) { begin, end in
            starts.append(begin); return fixture.slice(begin: begin, end: end)
        }
    }
    #expect(starts == [fixture.first, fixture.first])
    #expect(cache.dirtyUpserts.isEmpty && cache.dirtyRemovals.isEmpty)
}

@Test func insufficientOverlapOrLateCoveredFromForcesColdFetch() throws {
    let fixture = try HistoryFixture()
    let lateBegin = MarketDate.adding(-100, to: fixture.today, market: fixture.stock.market)!
    let fourDates = Set(fixture.rows.keys.sorted().suffix(4))
    let cases = [
        QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: fixture.today, closes: fixture.rows.filter { fourDates.contains($0.key) }),
        QFQHistoryBucket(coveredFrom: lateBegin, completedBefore: fixture.today, closes: fixture.rows.filter { $0.key >= lateBegin })
    ]
    for old in cases {
        let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: old]), to: url)
        let cache = QFQHistoryCache(url: url)
        var starts: [String] = []
        let actual = try fixture.load(cache) { begin, end in
            starts.append(begin); return fixture.slice(begin: begin, end: end)
        }
        #expect(starts == [fixture.first])
        #expect(actual == fixture.rows)
        #expect(cache.dirtyUpserts[fixture.stock.id]?.coveredFrom == fixture.first)
    }
}

@Test func separateDataDirectoriesNeverShareSameStockHistory() throws {
    let fixture = try HistoryFixture()
    let firstURL = try qfqTemporaryURL(), secondURL = try qfqTemporaryURL()
    defer {
        try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
    }
    let otherRows = fixture.rows.mapValues { $0 + 1_000 }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: firstURL)
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: fixture.today, closes: otherRows)]), to: secondURL)
    let first = QFQHistoryCache(url: firstURL), second = QFQHistoryCache(url: secondURL)
    var firstStarts: [String] = [], secondStarts: [String] = []
    let firstResult = try fixture.load(first) { begin, end in
        firstStarts.append(begin); return fixture.slice(begin: begin, end: end)
    }
    let secondResult = try fixture.load(second) { begin, end in
        secondStarts.append(begin); return fixture.slice(begin: begin, end: end, source: otherRows)
    }
    #expect(firstStarts == [fixture.overlap] && secondStarts == [fixture.overlap])
    #expect(firstResult == fixture.rows && secondResult == otherRows)
    first.flush()
    #expect(try readQFQ(secondURL).stocks[fixture.stock.id]?.closes == otherRows)
    second.flush()
    #expect(try readQFQ(firstURL).stocks[fixture.stock.id]?.closes == fixture.rows)
}

@Test func validSiblingBucketSurvivesMalformedAndInvalidBuckets() throws {
    let bad = try HistoryFixture()
    let good = try HistoryFixture(market: .hk, code: "00700")
    for malformed in [true, false] {
        let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let data = try JSONEncoder().encode(QFQFixtureFile(stocks: [bad.stock.id: bucket(bad), good.stock.id: bucket(good)]))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var stocks = try #require(object["stocks"] as? [String: Any])
        if malformed { stocks[bad.stock.id] = "not a bucket" }
        else {
            var invalid = try #require(stocks[bad.stock.id] as? [String: Any])
            invalid["rowsHash"] = "corrupt"
            stocks[bad.stock.id] = invalid
        }
        object["stocks"] = stocks
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let cache = QFQHistoryCache(url: url)
        var starts: [String] = []
        let actual = try good.load(cache) { begin, end in
            starts.append(begin); return good.slice(begin: begin, end: end)
        }
        #expect(starts == [good.overlap])
        #expect(actual == good.rows)
        // Force a real update before checking that rewrite drops the corrupt sibling.
        // An unchanged good bucket alone intentionally leaves the file untouched.
        let other = try HistoryFixture(code: "MSFT")
        _ = try other.load(cache) { other.slice(begin: $0, end: $1) }
        cache.flush()
        let saved = try readQFQ(url)
        #expect(saved.stocks[good.stock.id]?.closes == good.rows)
        #expect(saved.stocks.index(forKey: bad.stock.id) == nil)
    }
}

@Test func validCoveredFromTamperingWithoutHashRecomputeForcesColdFetch() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var tampered = bucket(fixture)
    // This earlier bound is a valid date and still contains every cached row.
    tampered.coveredFrom = MarketDate.adding(-1, to: fixture.first, market: fixture.stock.market)!
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: tampered]), to: url)
    var starts: [String] = []
    _ = try fixture.load(QFQHistoryCache(url: url)) { begin, end in
        starts.append(begin); return fixture.slice(begin: begin, end: end)
    }
    #expect(starts == [fixture.first])
}

@Test func futureCompletedBeforeWithValidHashForcesColdFetch() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let tomorrow = MarketDate.adding(1, to: fixture.today, market: fixture.stock.market)!
    let future = QFQHistoryBucket(coveredFrom: fixture.first, completedBefore: tomorrow, closes: fixture.rows)
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: future]), to: url)
    var starts: [String] = []
    _ = try fixture.load(QFQHistoryCache(url: url)) { begin, end in
        starts.append(begin); return fixture.slice(begin: begin, end: end)
    }
    #expect(starts == [fixture.first])
}

@Test func corruptedWholeJSONForcesColdFetch() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try Data("{ broken JSON".utf8).write(to: url)
    var starts: [String] = []
    let actual = try fixture.load(QFQHistoryCache(url: url)) { begin, end in
        starts.append(begin); return fixture.slice(begin: begin, end: end)
    }
    #expect(starts == [fixture.first])
    #expect(actual == fixture.rows)
}

@Test func incompleteColdRebuildNeverRestoresMissingRowsFromOldPrefix() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: url)
    let hole = MarketDate.adding(-10, to: fixture.today, market: .us)!
    var rebuilt = fixture.rows.mapValues { $0 * 0.5 }
    rebuilt[hole] = nil
    var starts: [String] = []
    let cache = QFQHistoryCache(url: url)
    let actual = try fixture.load(cache) { begin, end in
        starts.append(begin)
        return fixture.slice(begin: begin, end: end, source: rebuilt)
    }
    #expect(starts == [fixture.overlap, fixture.first])
    #expect(actual == rebuilt)
    #expect(actual[hole] == nil)
    #expect(StrategyEngine.realizedVolatility(closes: actual, sessions: fixture.sessions, today: fixture.today, expiry: fixture.expiry) == nil)
    cache.flush()
    #expect(try readQFQ(url).stocks[fixture.stock.id]?.closes[hole] == nil)
}

@Test func unchangedSameDayOverlapDoesNotRewriteTrustedSnapshot() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writeQFQ(QFQFixtureFile(stocks: [fixture.stock.id: bucket(fixture)]), to: url)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
    let before = try qfqFileIdentity(url)
    let cache = QFQHistoryCache(url: url)
    var starts: [String] = []
    let actual = try fixture.load(cache) { begin, end in
        starts.append(begin); return fixture.slice(begin: begin, end: end)
    }
    #expect(starts == [fixture.overlap])
    #expect(actual == fixture.rows)
    #expect(cache.dirtyUpserts.isEmpty && cache.dirtyRemovals.isEmpty)
    cache.flush()
    let after = try qfqFileIdentity(url)
    #expect(after.inode == before.inode)
    #expect(after.modified == before.modified)
}

@Test func unchangedOverlapPreservesPendingColdUpsertUntilFlush() throws {
    let fixture = try HistoryFixture()
    let url = try qfqTemporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let cache = QFQHistoryCache(url: url)
    var starts: [String] = []
    for _ in 0..<2 {
        let actual = try fixture.load(cache) { begin, end in
            starts.append(begin); return fixture.slice(begin: begin, end: end)
        }
        #expect(actual == fixture.rows)
        #expect(cache.dirtyUpserts.index(forKey: fixture.stock.id) != nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(starts == [fixture.first, fixture.overlap])
    cache.flush()
    #expect(try readQFQ(url).stocks[fixture.stock.id]?.closes == fixture.rows)
    #expect(cache.dirtyUpserts.isEmpty && cache.dirtyRemovals.isEmpty)
}

}

private func qfqFileIdentity(_ url: URL) throws -> (inode: UInt64, modified: Date) {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let inode = try #require(attributes[.systemFileNumber] as? NSNumber)
    let modified = try #require(attributes[.modificationDate] as? Date)
    return (inode.uint64Value, modified)
}
