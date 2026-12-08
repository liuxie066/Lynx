import Foundation
import Testing
@testable import LynxCore
@testable import LynxApp

private func makeLogDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
    comps.year = year; comps.month = month; comps.day = day
    comps.hour = hour; comps.minute = minute; comps.second = second
    return comps.date!
}

@Test func marketRecordResetsStaleChangesOnNewCompleteScan() throws {
    let stock = try WatchStock(market: .us, code: "AAPL")
    let c1 = try rankedCandidate("US.AAPL261218P190000", yield: 0.20, distance: 0.05)
    let c2 = try rankedCandidate("US.AAPL270115P195000", yield: 0.22, distance: 0.05)
    var record = MarketRecord()

    let now = Date()
    var row1 = StockResult(stock: stock, strategy: .csp)
    row1.candidates = [c1]
    let first = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [row1])
    _ = record.accept(first)
    #expect(record.changes[c1.id] == "新增")

    // Incomplete scan must preserve prior valid change labels.
    var incompleteRow = StockResult(stock: stock, strategy: .csp)
    incompleteRow.incomplete = true
    incompleteRow.reasons = ["快照缺失"]
    _ = record.accept(MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [incompleteRow]))
    #expect(record.changes[c1.id] == "新增")

    // Next complete scan drops expired contract IDs from changes.
    var row2 = StockResult(stock: stock, strategy: .csp)
    row2.candidates = [c2]
    let second = MarketResult(market: .us, startedAt: now, completedAt: now, stocks: [row2])
    _ = record.accept(second)
    #expect(record.changes[c1.id] == nil)
    #expect(record.changes[c2.id] == "新增")
    #expect(record.changes.count == 1)
}

@Test func qfqHistoryCachePrunesRemovedStocksWithoutTouchingCorruptFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let cacheURL = folder.appendingPathComponent("qfq-history-cache.json")
    let aapl = try WatchStock(market: .us, code: "AAPL")
    let tencent = try WatchStock(market: .hk, code: "00700")
    let cache = QFQHistoryCache(url: cacheURL)
    let usSessions = ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-07"]
    let hkSessions = ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-07"]
    _ = try cache.closes(stock: aapl, today: "2026-12-08", sessions: usSessions, expiries: [], calendarEnd: "2026-12-31") { _, _ in
        ["2026-12-01": 200, "2026-12-02": 201, "2026-12-03": 202, "2026-12-04": 203, "2026-12-07": 204]
    }
    _ = try cache.closes(stock: tencent, today: "2026-12-08", sessions: hkSessions, expiries: [], calendarEnd: "2026-12-31") { _, _ in
        ["2026-12-01": 400, "2026-12-02": 401, "2026-12-03": 402, "2026-12-04": 403, "2026-12-07": 404]
    }
    cache.flush()

    // Prune keeping only AAPL removes 00700.
    BrokerScanner.pruneHistoryCache(at: cacheURL, keeping: [aapl.id])
    let afterPrune = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL)) as? [String: Any]
    let stocksMap = afterPrune?["stocks"] as? [String: Any]
    #expect(stocksMap?[aapl.id] != nil)
    #expect(stocksMap?[tencent.id] == nil)

    // Prune keeping empty removes the cache file altogether.
    BrokerScanner.pruneHistoryCache(at: cacheURL, keeping: [])
    #expect(!FileManager.default.fileExists(atPath: cacheURL.path))

    // Corrupt file must not be touched by prune.
    let corrupt = Data("corrupt-qfq".utf8)
    try corrupt.write(to: cacheURL)
    BrokerScanner.pruneHistoryCache(at: cacheURL, keeping: [aapl.id])
    #expect(try Data(contentsOf: cacheURL) == corrupt)
}

@Test @MainActor func appStoreRemoveStockPrunesQFQHistoryCache() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.insertStock(WatchStock(market: .us, code: "AAPL"))
    try store.insertStock(WatchStock(market: .hk, code: "00700"))

    let cache = QFQHistoryCache(url: store.historyCacheURL)
    let sessions = ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-07"]
    _ = try cache.closes(stock: try WatchStock(market: .us, code: "AAPL"), today: "2026-12-08", sessions: sessions, expiries: [], calendarEnd: "2026-12-31") { _, _ in
        ["2026-12-01": 200, "2026-12-02": 201, "2026-12-03": 202, "2026-12-04": 203, "2026-12-07": 204]
    }
    _ = try cache.closes(stock: try WatchStock(market: .hk, code: "00700"), today: "2026-12-08", sessions: sessions, expiries: [], calendarEnd: "2026-12-31") { _, _ in
        ["2026-12-01": 400, "2026-12-02": 401, "2026-12-03": 402, "2026-12-04": 403, "2026-12-07": 404]
    }
    cache.flush()

    store.removeStock("hk.00700")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.historyCacheURL)) as? [String: Any]
    let stocksMap = json?["stocks"] as? [String: Any]
    #expect(stocksMap?["us.AAPL"] != nil)
    #expect(stocksMap?["hk.00700"] == nil)
}

@Test func scanLogPolicyDefaultsTo30DaysRetention() {
    let policy = ScanLogPolicy()
    #expect(policy.retentionDays == 30)
    #expect(policy.maxFileBytes == 2 * 1024 * 1024)
    #expect(policy.maxTotalBytes == 20 * 1024 * 1024)
}

@Test func scanLoggerRotatesBySizeAndPrunesByAgeAndTotalBytes() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Unrelated file in logs directory must never be removed.
    let unrelated = folder.appendingPathComponent("notes.txt")
    try Data("keep".utf8).write(to: unrelated)

    let tz = TimeZone(secondsFromGMT: 8 * 3600)!
    let policy = ScanLogPolicy(maxFileBytes: 1024, retentionDays: 7, maxTotalBytes: 2500)
    let logger = ScanLogger(directory: folder, policy: policy, timeZone: tz)

    // Write an old log entry 10 days ago.
    logger.log(level: .info, event: "scan.start", market: .us, message: "old-day", now: makeLogDate(2026, 11, 20, 9, 0, 0))
    // Write a recent log entry 3 days ago.
    logger.log(level: .warn, event: "scan.finish", market: .hk, message: "within-window", now: makeLogDate(2026, 11, 27, 9, 0, 0))

    // Now on 2026-11-30, write enough entries to force multiple rotations and trigger total-size pruning.
    let payload = String(repeating: "x", count: 220)
    for i in 0..<25 {
        logger.log(
            level: i % 2 == 0 ? .info : .error,
            event: i % 2 == 0 ? "scan.finish" : "connection.heartbeat",
            market: i % 2 == 0 ? .us : nil,
            message: "msg-\(i)-\(payload)",
            now: makeLogDate(2026, 11, 30, 10, 0, i)
        )
    }

    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(names.contains("notes.txt"))
    #expect(!names.contains("scan-2026-11-20.jsonl"))

    let stats = logger.stats()
    #expect(stats.fileCount >= 2)
    #expect(stats.totalBytes <= Int64(policy.maxTotalBytes))

    // Verify filtering and chronological order across rotated + active files.
    let recentErrors = logger.recent(limit: 5, level: .error, eventPrefix: "connection.")
    #expect(!recentErrors.isEmpty)
    #expect(recentErrors.allSatisfy { $0.level == .error && $0.event == "connection.heartbeat" })
    #expect(recentErrors.last?.message.hasPrefix("msg-23-") == true)

    let usOnly = logger.recent(limit: 3, market: .us)
    #expect(usOnly.count == 3)
    #expect(usOnly.map { $0.message.prefix(6) }.map(String.init) == ["msg-20", "msg-22", "msg-24"])
}

@Test @MainActor func appStoreLogsRefreshAndExposesLogsThroughAgentBridge() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }

    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var setting = StrategySettings(); setting.enabled = true; setting.maxStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .csp).wrappedValue = setting

    store.scan = { _, market, stocks in
        var row = StockResult(stock: stocks[0], strategy: .csp)
        row.incomplete = true
        row.reasons = ["缺少历史日线"]
        let now = Date()
        return .result(MarketResult(market: market, startedAt: now, completedAt: now, stocks: [row]))
    }
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }

    // Agent list includes logs
    let listData = await store.agentHandle(try JSONEncoder().encode(AgentRequest(command: "list")))
    let listObj = try JSONSerialization.jsonObject(with: listData) as? [String: Any]
    let commands = (listObj?["data"] as? [String: Any])?["commands"] as? [String] ?? []
    #expect(commands.contains("logs"))

    // Agent logs returns scan.start and warn scan.finish
    let logsReq = AgentRequest(command: "logs", arguments: ["level": "warn", "market": "us", "limit": "10"])
    let logsData = await store.agentHandle(try JSONEncoder().encode(logsReq))
    let logsObj = try JSONSerialization.jsonObject(with: logsData) as? [String: Any]
    #expect(logsObj?["ok"] as? Bool == true)
    let data = logsObj?["data"] as? [String: Any]
    let entries = data?["entries"] as? [[String: Any]] ?? []
    #expect(entries.count == 1)
    #expect(entries[0]["event"] as? String == "scan.finish")
    #expect(entries[0]["level"] as? String == "warn")
    #expect((entries[0]["details"] as? [String: String])?["incompleteReasons"]?.contains("缺少历史日线") == true)
}
