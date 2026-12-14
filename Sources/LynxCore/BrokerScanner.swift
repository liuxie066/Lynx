import Foundation
import Darwin
import CryptoKit

public struct BrokerScanner: Sendable {
    public let port: UInt16
    private let historyCacheURL: URL?
    public init(port: UInt16, historyCacheURL: URL? = nil) { self.port = port; self.historyCacheURL = historyCacheURL }
    public static func pruneHistoryCache(at url: URL, keeping stockIDs: Set<String>) {
        QFQHistoryCache.prune(url: url, keeping: stockIDs)
    }
    public func scan(
        market: Market,
        stocks: [WatchStock],
        defaults: MarketFilterDefaults = MarketFilterDefaults(),
        checkAccountCoverage: Bool = false,
        preferredAccID: UInt64? = nil,
        retainedStockIDs: Set<String>? = nil
    ) async throws -> ScanOutcome {
        try await scan(market: market, stocks: stocks, defaults: defaults,
                       checkAccountCoverage: checkAccountCoverage, preferredAccID: preferredAccID,
                       retainedStockIDs: retainedStockIDs,
                       fetchRates: { try await ExchangeRates.fetch() })
    }
    // One detached task owns the session for this scan, including the asynchronous FX wait.
    func scan(market: Market, stocks: [WatchStock], defaults: MarketFilterDefaults = MarketFilterDefaults(),
              checkAccountCoverage: Bool = false, preferredAccID: UInt64? = nil,
              retainedStockIDs: Set<String>? = nil,
              fetchRates: @escaping @Sendable () async throws -> [Market: Double]) async throws -> ScanOutcome {
        let task = Task.detached {
            let broker = BrokerSession(port: port, historyCacheURL: historyCacheURL)
            guard try broker.marketOpen(market) else { return ScanOutcome.closed("休市 · 保留历史结果") }
            let rates = (try? await fetchRates()) ?? [:]
            try Task.checkCancellation()
            return try broker.scan(market: market, stocks: stocks, fxToCNY: rates, defaults: defaults,
                                   checkAccountCoverage: checkAccountCoverage, preferredAccID: preferredAccID,
                                   retainedStockIDs: retainedStockIDs)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    public func resolve(market: Market, query: String) async throws -> WatchStock {
        try await worker { try BrokerSession(port: port).resolve(market: market, query: query) }
    }
    private func worker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(operation: operation)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

private struct MarketStateReply: Decodable {
    struct Item: Decodable { let security: QuoteSecurity; let marketState: Int }
    let marketInfoList: [Item]?
}
private struct CalendarRequest: Encodable { let market: Int; let beginTime: String; let endTime: String }
struct CalendarReply: Decodable {
    struct Day: Decodable { let time: String; let tradeDateType: Int? }
    let tradeDateList: [Day]?
}
private struct HistoryRequest: Encodable {
    let rehabType = 1; let klType = 2; let security: QuoteSecurity; let beginTime: String; let endTime: String
    let maxAckKLNum = 1000; let nextReqKey: String?
}
private struct HistoryReply: Decodable {
    struct Bar: Decodable { let time: String; let isBlank: Bool; let closePrice: Double? }
    let security: QuoteSecurity; let klList: [Bar]?; let nextReqKey: String?
}
private struct EarningsRequest: Encodable { let market: Int; let beginDate: String; let endDate: String }
struct EarningsReply: Decodable {
    struct Item: Decodable { let security: QuoteSecurity; let earningsDate: String? }
    let itemList: [Item]?
}
private struct StaticRequest: Encodable { let market: Int?; let secType: Int?; let securityList: [QuoteSecurity]? }
private struct StaticReply: Decodable { let staticInfoList: [ChainReply.StaticInfo]? }

// Cache corruption and file access failures are performance misses, never market evidence.
struct QFQHistoryBucket: Codable, Sendable {
    var coveredFrom: String
    var completedBefore: String
    var closes: [String: Double]
    var rowsHash: String

    init(coveredFrom: String, completedBefore: String, closes: [String: Double]) {
        self.coveredFrom = coveredFrom; self.completedBefore = completedBefore; self.closes = closes
        rowsHash = Self.hash(coveredFrom: coveredFrom, completedBefore: completedBefore, closes: closes)
    }
    static func hash(coveredFrom: String, completedBefore: String, closes: [String: Double]) -> String {
        var bytes = Data((coveredFrom + "\0" + completedBefore + "\0").utf8)
        for day in closes.keys.sorted() {
            bytes.append(contentsOf: (day + "=").utf8)
            var bits = closes[day]!.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
            bytes.append(10)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func isDay(_ value: String, formatter: DateFormatter) -> Bool {
        guard value.utf8.count == 10 else { return false }
        guard let parsed = formatter.date(from: value) else { return false }
        return formatter.string(from: parsed) == value
    }
    func valid(today: String, formatter: DateFormatter) -> Bool {
        guard Self.isDay(coveredFrom, formatter: formatter), Self.isDay(completedBefore, formatter: formatter),
              coveredFrom <= completedBefore, completedBefore <= today,
              rowsHash == Self.hash(coveredFrom: coveredFrom, completedBefore: completedBefore, closes: closes) else { return false }
        return closes.allSatisfy { day, close in
            Self.isDay(day, formatter: formatter) && day >= coveredFrom && day < completedBefore && close.isFinite && close > 0
        }
    }
}

private struct QFQHistorySnapshot: Codable {
    var schemaVersion = 1
    var provider = "opend"
    var adjustment = "qfq"
    var stocks: [String: QFQHistoryBucket] = [:]
    init() {}
    private enum CodingKeys: String, CodingKey { case schemaVersion, provider, adjustment, stocks }
    private struct StockKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        provider = try c.decode(String.self, forKey: .provider)
        adjustment = try c.decode(String.self, forKey: .adjustment)
        let values = try c.nestedContainer(keyedBy: StockKey.self, forKey: .stocks)
        for key in values.allKeys {
            if let bucket = try? values.decode(QFQHistoryBucket.self, forKey: key) { stocks[key.stringValue] = bucket }
        }
    }
}

final class QFQHistoryCache {
    private static let writeLock = NSLock()
    private let url: URL?
    private var loaded = false
    private var buckets: [String: QFQHistoryBucket] = [:]
    private(set) var dirtyUpserts: [String: QFQHistoryBucket] = [:]
    private(set) var dirtyRemovals = Set<String>()
    init(url: URL?) { self.url = url }

    private static func stock(for id: String) -> WatchStock? {
        let parts = id.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, let market = Market(rawValue: String(parts[0])),
              let stock = try? WatchStock(market: market, code: String(parts[1])), stock.id == id else { return nil }
        return stock
    }
    private static func read(_ url: URL) -> QFQHistorySnapshot? {
        guard let data = try? Data(contentsOf: url), let snapshot = try? JSONDecoder().decode(QFQHistorySnapshot.self, from: data),
              snapshot.schemaVersion == 1, snapshot.provider == "opend", snapshot.adjustment == "qfq" else { return nil }
        return snapshot
    }
    func closes(stock: WatchStock, today: String, sessions: [String], expiries: [String], calendarEnd: String,
                fetch: (String, String) throws -> [String: Double]) throws -> [String: Double] {
        let h = MarketDate.adding(-400, to: today, market: stock.market)!
        let ordered = Array(Set(sessions)).sorted(), days = Set(ordered)
        let formatter = MarketDate.formatter(stock.market)
        if !loaded {
            if let url { buckets = Self.read(url)?.stocks ?? [:] }
            loaded = true
        }
        let old = buckets[stock.id].flatMap { bucket -> QFQHistoryBucket? in
            guard bucket.valid(today: today, formatter: formatter),
                  bucket.closes.keys.filter({ $0 >= h }).allSatisfy({ days.contains($0) }) else { return nil }
            return bucket
        }
        let hadPendingUpsert = dirtyUpserts[stock.id] != nil
        let cachedDates = (old?.closes.keys.filter { $0 >= h && $0 < today } ?? []).sorted()
        var begin = h
        if let old, old.coveredFrom <= h, cachedDates.count >= 5 {
            begin = max(h, cachedDates[cachedDates.count - 5])
            let prior = ordered.filter { $0 < today }
            for expiry in expiries where expiry <= calendarEnd {
                let remaining = ordered.filter { $0 >= today && $0 <= expiry }.count
                guard remaining > 0 else { continue }
                let required = prior.suffix(max(20, remaining) + 1)
                for day in required where day >= h && day < begin && old.closes[day] == nil { begin = day }
            }
        }
        // Each fetch returns a complete, verified pagination; no intermediate rows escape on error.
        var fresh = try fetch(begin, today)
        try Task.checkCancellation()
        func checked(_ rows: [String: Double], begin: String) throws -> [String: Double] {
            guard rows.allSatisfy({ day, value in
                QFQHistoryBucket.isDay(day, formatter: formatter) && day >= begin && day < today && days.contains(day) && value.isFinite && value > 0
            }) else { throw AnalysisError.message("历史日线返回无效") }
            return rows
        }
        fresh = try checked(fresh, begin: begin)
        var covered = h
        var result = fresh
        if begin > h, let old {
            let revised = old.closes.contains { day, value in
                guard day >= begin && day < today else { return false }
                return fresh[day].map { abs($0 - value) > 1e-12 } ?? true
            }
            if revised {
                buckets[stock.id] = nil
                dirtyUpserts[stock.id] = nil
                if url != nil { dirtyRemovals.insert(stock.id) }
                // Exactly one cold repair, built exclusively from the new full response.
                result = try checked(fetch(h, today), begin: h)
                try Task.checkCancellation()
            } else {
                result = old.closes.filter { $0.key >= h && $0.key < begin }
                result.merge(fresh) { _, new in new }
                covered = max(old.coveredFrom, h)
            }
        }
        try Task.checkCancellation()
        let bucket = QFQHistoryBucket(coveredFrom: covered, completedBefore: today, closes: result)
        if url != nil {
            buckets[stock.id] = bucket
            // Online five-day verification is mandatory; unchanged trusted rows need no disk write.
            let unchanged = old?.coveredFrom == bucket.coveredFrom && old?.completedBefore == bucket.completedBefore && old?.rowsHash == bucket.rowsHash
            if !unchanged || hadPendingUpsert { dirtyUpserts[stock.id] = bucket }
            dirtyRemovals.remove(stock.id)
        }
        return result
    }
    static func prune(url: URL, keeping retainedStockIDs: Set<String>, now: Date = Date()) {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        guard var latest = Self.read(url) else { return }
        let formatters = [Market.us: MarketDate.formatter(.us), Market.hk: MarketDate.formatter(.hk)]
        let today = formatters.mapValues { $0.string(from: now) }
        let filtered = latest.stocks.filter { id, bucket in
            guard retainedStockIDs.contains(id), let stock = Self.stock(for: id) else { return false }
            return bucket.valid(today: today[stock.market]!, formatter: formatters[stock.market]!)
        }
        guard filtered.count != latest.stocks.count else { return }
        if filtered.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        latest.stocks = filtered
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(latest).write(to: url, options: .atomic)
        } catch { /* A cache prune must never become an application storage or market-data fault. */ }
    }
    func flush(keeping retainedStockIDs: Set<String>? = nil) {
        guard let url else { return }
        if dirtyUpserts.isEmpty && dirtyRemovals.isEmpty {
            if let retainedStockIDs { Self.prune(url: url, keeping: retainedStockIDs) }
            return
        }
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        var latest: QFQHistorySnapshot
        if let disk = Self.read(url) { latest = disk }
        else {
            guard !dirtyUpserts.isEmpty else { return }
            latest = QFQHistorySnapshot()
        }
        // Formatters stay local to this synchronous flush and are reused across every bucket/row.
        let formatters = [Market.us: MarketDate.formatter(.us), Market.hk: MarketDate.formatter(.hk)]
        let now = Date()
        let today = formatters.mapValues { $0.string(from: now) }
        // Do not carry corrupt or removed-stock buckets into a rewritten snapshot.
        latest.stocks = latest.stocks.filter { id, bucket in
            if let retainedStockIDs, !retainedStockIDs.contains(id) { return false }
            guard let stock = Self.stock(for: id) else { return false }
            return bucket.valid(today: today[stock.market]!, formatter: formatters[stock.market]!)
        }
        for id in dirtyRemovals { latest.stocks[id] = nil }
        latest.stocks.merge(dirtyUpserts) { _, new in new }
        if let retainedStockIDs {
            latest.stocks = latest.stocks.filter { retainedStockIDs.contains($0.key) }
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(latest).write(to: url, options: .atomic)
            dirtyUpserts = [:]; dirtyRemovals = []
        } catch { /* A cache write must never become an application storage or market-data fault. */ }
    }
}

final class BrokerSession {
    private var session: OpenDSession?
    private let port: UInt16
    private(set) var loginUserID: UInt64 = 0
    private var initialLoginUserID: UInt64?
    private let clock = ContinuousClock()
    var calls: [UInt32: ContinuousClock.Instant] = [:]
    var lastKeepAlive = ContinuousClock.now
    var connectionFailure: String?
    var connectionFailureError: OpenDError?
    var fatalConnectionError: String?
    private struct RangeKey: Hashable { let market: Int; let begin: String; let end: String }
    private var earningsCache: [RangeKey: [EarningsReply.Item]] = [:]
    private var calendarCache: [RangeKey: [CalendarReply.Day]] = [:]

    private let historyCache: QFQHistoryCache
    init(port: UInt16, historyCacheURL: URL? = nil) { self.port = port; historyCache = QFQHistoryCache(url: historyCacheURL) }

    private func connect(deadline: ContinuousClock.Instant) throws -> OpenDSession {
        if let session { return session }
        let fresh = try OpenDSession(port: port, timeout: clock.now.duration(to: deadline))
        let handshake: HandshakeReply = try fresh.request(.initialize, HandshakeRequest())
        guard handshake.serverVer > 0 else { throw OpenDError.invalidResponse }
        let user = handshake.loginUserID?.rawValue ?? 0
        if let initialLoginUserID, initialLoginUserID != 0, user != initialLoginUserID {
            throw OpenDError.invalidResponse
        }
        if initialLoginUserID == nil { initialLoginUserID = user }
        loginUserID = user
        session = fresh
        lastKeepAlive = clock.now
        return fresh
    }
    static func mayReplay(_ proto: QuoteProtocol) -> Bool {
        switch proto {
        case .marketState, .staticInfo, .snapshot, .expiration, .chain, .calendar, .history, .earnings: return true
        default: return false
        }
    }
    static func recoverable(_ error: OpenDError) -> Bool {
        switch error {
        case .closed, .timeout: return true
        case .transport(let code): return [EPIPE, ECONNRESET, ECONNABORTED].contains(code)
        default: return false
        }
    }
    private func discard(for error: OpenDError) -> Bool {
        switch error {
        case .rejected: return false
        default: session?.close(); session = nil; return true
        }
    }
    func request<I: Encodable, O: Decodable>(_ proto: QuoteProtocol, _ input: I) throws -> O {
        if let fatalConnectionError { throw AnalysisError.message(fatalConnectionError) }
        let deadline = clock.now.advanced(by: .seconds(20))
        for attempt in 0...1 {
            var established = session != nil
            do {
                try Task.checkCancellation()
                let interval: Duration = proto == .chain || proto == .earnings ? .milliseconds(3100) : .milliseconds(1100)
                if let last = calls[proto.rawValue] {
                    let ready = last.advanced(by: interval)
                    while clock.now < ready {
                        try Task.checkCancellation()
                        guard clock.now < deadline else { throw OpenDError.timeout }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
                if attempt > 0, clock.now.duration(to: deadline) < .seconds(3) { throw OpenDError.timeout }
                calls[proto.rawValue] = clock.now
                let attemptEnd = min(deadline, clock.now.advanced(by: .seconds(attempt == 0 ? 12 : 20)))
                let active = try connect(deadline: attemptEnd)
                established = true
                active.resetDeadline(timeout: clock.now.duration(to: attemptEnd))
                if lastKeepAlive.duration(to: clock.now) >= .seconds(8) {
                    let _: EmptyReply = try active.request(.keepAlive, KeepAliveRequest(time: String(Int(Date().timeIntervalSince1970))))
                    lastKeepAlive = clock.now
                }
                return try active.request(proto, input)
            } catch is CancellationError {
                session?.close(); session = nil
                throw CancellationError()
            } catch let error as OpenDError {
                let discarded = discard(for: error)
                if attempt == 0, established, Self.mayReplay(proto), Self.recoverable(error),
                   clock.now.duration(to: deadline) >= .seconds(3) { continue }
                if discarded {
                    connectionFailure = error.localizedDescription
                    connectionFailureError = error
                    fatalConnectionError = error.localizedDescription
                }
                throw error
            }
        }
        throw OpenDError.timeout
    }

    static func checkEarningsWindow(
        items: [EarningsReply.Item]?,
        owner: QuoteSecurity,
        market: Market,
        begin: String,
        expiry: String
    ) throws -> Bool {
        let matching = (items ?? []).filter { $0.security == owner }
        let dayFormatter = MarketDate.formatter(market)
        var normalizedDates: [String] = []
        for item in matching {
            guard let rawDate = item.earningsDate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  rawDate.count >= 10 else {
                throw AnalysisError.message("财报日期缺失或格式无效")
            }
            let day = String(rawDate.prefix(10))
            guard QFQHistoryBucket.isDay(day, formatter: dayFormatter) else {
                throw AnalysisError.message("财报日期格式无效")
            }
            normalizedDates.append(day)
        }
        return normalizedDates.contains { $0 >= begin && $0 <= expiry }
    }

    func earningsItems(market: Int, begin: String, end: String) throws -> [EarningsReply.Item]? {
        let key = RangeKey(market: market, begin: begin, end: end)
        if let cached = earningsCache[key] { return cached }
        let reply: EarningsReply = try request(.earnings, EarningsRequest(market: market, beginDate: begin, endDate: end))
        if let items = reply.itemList { earningsCache[key] = items }
        return reply.itemList
    }
    func calendarDays(market: Int, begin: String, end: String, verified2027: Bool = false) throws -> [CalendarReply.Day] {
        let key = RangeKey(market: market, begin: begin, end: end)
        if let cached = calendarCache[key] { return cached }
        let reply: CalendarReply = try request(.calendar, CalendarRequest(market: market, beginTime: begin, endTime: end))
        let days = reply.tradeDateList ?? []
        if days.isEmpty {
            // OpenD publishes future trading dates only through the current calendar year.
            // An empty 2027 probe has no conflict with the reviewed static 2027 schedule,
            // so allow it without caching the empty reply as shared evidence.
            if verified2027 { return [] }
            throw AnalysisError.message("交易日历缺失或类型未知")
        }
        var observed: [String: Int] = [:]
        var shareable = true
        for day in days {
            let date = String(day.time.prefix(10))
            guard let type = day.tradeDateType, [0,1,2].contains(type) else { throw AnalysisError.message("交易日历缺失或类型未知") }
            if date < begin || date > end || observed[date] != nil || MarketDate.distance(from: date, to: date, market: market == 2 ? .us : .hk) == nil {
                if verified2027 { throw AnalysisError.message("未来交易日历格式冲突") }
                shareable = false
            }
            observed[date] = type
        }
        let overlaps2027 = begin <= "2027-12-31" && end >= "2027-01-01"
        let schedule = market == 2 ? USCalendar.schedule2027() : HKCalendar.schedule2027()
        let observed2027 = observed.filter { $0.key.hasPrefix("2027-") }
        let agrees = !overlaps2027 || (market == 2
            ? USCalendar.agrees(provider: observed2027, schedule: schedule)
            : HKCalendar.agrees(provider: observed2027, schedule: schedule))
        if verified2027 && !agrees { throw AnalysisError.message("OpenD 与已核验的证券交易日历冲突") }
        // Only share validated range replies; keep the original consumption of other replies.
        if shareable && agrees { calendarCache[key] = days }
        return days
    }
    // Static schedules extend only the reviewed 2026→2027 RV window, never market state or FX.
    func rvCalendar(market: Market, today: String, last: String) throws -> (sessions: [String], end: String) {
        let first = MarketDate.adding(-400, to: today, market: market)!
        var end = min(last, String(today.prefix(4)) + "-12-31")
        let marketCode = market == .us ? 2 : 1
        var sessions = try calendarDays(market: marketCode, begin: first, end: end).map { String($0.time.prefix(10)) }
        if today.hasPrefix("2026-"), last > "2026-12-31" {
            let futureEnd = min(last, "2027-12-31")
            do {
                _ = try calendarDays(market: marketCode, begin: "2027-01-01", end: futureEnd, verified2027: true)
                let official = market == .us ? USCalendar.schedule2027() : HKCalendar.schedule2027()
                sessions += official.keys.filter { $0 <= futureEnd }
                end = futureEnd
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if fatalConnectionError != nil { throw error }
                // Non-fatal 2027 calendar conflict or provider rejection: keep 2026 sessions
                // and cap coverage at 2026-12-31 so 2026 expiries remain computable while
                // 2027 expiries fail closed (expiry > calendarEnd).
            }
        }
        return (sessions, end)
    }
    func marketOpen(_ market: Market) throws -> Bool {
        let security = QuoteSecurity(market: market.openDCode, code: market == .us ? "AAPL" : "00700")
        let reply: MarketStateReply = try request(.marketState, SnapshotRequest(securityList: [security]))
        guard let state = reply.marketInfoList?.first(where: { $0.security == security })?.marketState, state >= 0 else {
            throw AnalysisError.message("市场开休市状态不可用")
        }
        // QotMarketState_None (0) is OpenD's normal no-trading/closed state (e.g. US outside trading hours).
        return state == 3 || state == 5
    }
    func resolve(market: Market, query: String) throws -> WatchStock {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AnalysisError.message("股票名称或代码不能为空") }
        if let stock = try? WatchStock(market: market, code: trimmed) {
            do {
                let reply: StaticReply = try request(.staticInfo, StaticRequest(market: nil, secType: nil, securityList: [QuoteSecurity(market: market.openDCode, code: stock.code)]))
                if let item = reply.staticInfoList?.first(where: { $0.basic.security.code == stock.code }), [3, 4].contains(item.basic.secType ?? 0) {
                    var result = stock; result.name = item.basic.name; return result
                }
            } catch OpenDError.rejected { /* Could be a name, continue with the market directory. */ }
        }
        let stockReply: StaticReply = try request(.staticInfo, StaticRequest(market: market.openDCode, secType: 3, securityList: nil))
        let etfReply: StaticReply? = try? request(.staticInfo, StaticRequest(market: market.openDCode, secType: 4, securityList: nil))
        var seenCodes = Set<String>()
        let all = ((stockReply.staticInfoList ?? []) + (etfReply?.staticInfoList ?? [])).filter {
            seenCodes.insert($0.basic.security.code).inserted
        }
        let exact = all.filter { $0.basic.name?.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        let matches = exact.isEmpty ? all.filter { $0.basic.name?.localizedCaseInsensitiveContains(trimmed) == true } : exact
        guard matches.count == 1, let item = matches.first else {
            let choices = matches.prefix(8).map { "\($0.basic.security.code) \($0.basic.name ?? "")" }.joined(separator: "、")
            throw AnalysisError.message(matches.isEmpty ? "未识别该名称，请输入股票代码" : "名称有多个匹配，请选择代码：\(choices)")
        }
        var stock = try WatchStock(market: market, code: item.basic.security.code); stock.name = item.basic.name; return stock
    }
    func scan(
        market: Market,
        stocks: [WatchStock],
        fxToCNY: [Market: Double],
        defaults: MarketFilterDefaults,
        checkAccountCoverage: Bool,
        preferredAccID: UInt64?,
        retainedStockIDs: Set<String>? = nil,
        now: Date = Date()
    ) throws -> ScanOutcome {
        defer { flushHistoryCache(keeping: retainedStockIDs) }
        let start = now, today = MarketDate.day(start, market: market)
        guard try marketOpen(market) else { return .closed("休市 · 保留历史结果") }
        let coverage: AccountCoverageSnapshot? = checkAccountCoverage
            ? fetchAccountCoverage(market: market, preferredAccID: preferredAccID)
            : nil
        var results: [StockResult] = []
        for stock in stocks where stock.market == market {
            try Task.checkCancellation()
            let enabled = Strategy.allCases.filter { stock[$0].enabled }
            guard !enabled.isEmpty else { continue }
            if let fatalConnectionError {
                results += enabled.map { direction in
                    var result = StockResult(stock: stock, strategy: direction)
                    result.incomplete = true; result.reasons = [fatalConnectionError]; return result
                }
                continue
            }
            do {
                var stockResults = try scanStock(stock, enabled: enabled, today: today, fx: fxToCNY[market], defaults: defaults, coverage: coverage)
                if checkAccountCoverage {
                    applyAccountCoverage(to: &stockResults, market: market, coverage: coverage, fxToCNY: fxToCNY)
                }
                results += stockResults
            }
            catch is CancellationError { throw CancellationError() }
            catch {
                results += enabled.map { direction in
                    var result = StockResult(stock: stock, strategy: direction)
                    result.incomplete = true; result.reasons = [error.localizedDescription]; return result
                }
            }
        }
        var result = MarketResult(market: market, startedAt: start, completedAt: Date(), stocks: results)
        result.connectionFailure = connectionFailure
        result.connectionFailureError = connectionFailureError
        result.finish(at: Date())
        return .result(result)
    }

    private func applyAccountCoverage(
        to stockResults: inout [StockResult],
        market: Market,
        coverage: AccountCoverageSnapshot?,
        fxToCNY: [Market: Double]
    ) {
        let coverageUnavailableReason: String? = if let reason = coverage?.unavailableReason, !reason.isEmpty {
            "账户覆盖校验不可用：\(reason)"
        } else if coverage == nil {
            "账户覆盖校验数据不可用"
        } else {
            nil
        }
        for index in stockResults.indices {
            let strategy = stockResults[index].strategy
            var kept: [Candidate] = []
            var rejectedReasons: [String] = []
            if let coverageUnavailableReason {
                stockResults[index].incomplete = true
                if stockResults[index].candidates.isEmpty {
                    rejectedReasons.append(coverageUnavailableReason)
                }
            }
            for candidate in stockResults[index].candidates {
                let contractCode = StockResult.normalizeReasonSubject(candidate.id)
                guard let multiplier = candidate.evidence.multiplier, multiplier > 0 else {
                    stockResults[index].incomplete = true
                    rejectedReasons.append("\(contractCode)：合约乘数未知，无法校验账户覆盖")
                    continue
                }
                let eval: CoverageEvaluation
                if strategy == .csp {
                    eval = AccountCoverageEngine.evaluateCSP(
                        strike: candidate.evidence.strike,
                        multiplier: multiplier,
                        market: market,
                        snapshot: coverage,
                        fxToCNY: fxToCNY
                    )
                } else {
                    eval = AccountCoverageEngine.evaluateCC(
                        stockID: candidate.evidence.stockID,
                        multiplier: multiplier,
                        snapshot: coverage
                    )
                }
                if eval.accepted {
                    var accepted = candidate
                    accepted.coverageSummary = eval.reason
                    accepted.coverageMaxContracts = eval.maxNewContracts
                    kept.append(accepted)
                } else {
                    if eval.isDataUnavailable || coverage == nil || coverage?.unavailableReason != nil {
                        stockResults[index].incomplete = true
                    }
                    rejectedReasons.append("\(contractCode)：\(eval.reason)")
                }
            }
            stockResults[index].candidates = kept
            if !rejectedReasons.isEmpty {
                stockResults[index].reasons.append(contentsOf: rejectedReasons)
                stockResults[index].reasons = StockResult.consolidateReasons(stockResults[index].reasons)
            }
        }
    }

    private func fetchAccountCoverage(market: Market, preferredAccID: UInt64?) -> AccountCoverageSnapshot {
        do {
            let accReply: TrdGetAccListReply = try request(
                .trdGetAccList,
                TrdGetAccListRequest(userID: loginUserID)
            )
            let eligible = OpenDClient.extractRealAccounts(from: accReply).filter { $0.markets.contains(market) }
            let chosen: OpenDAccountSummary
            if let preferredAccID, let matched = eligible.first(where: { $0.accID == preferredAccID }) {
                chosen = matched
            } else if eligible.count == 1, let only = eligible.first {
                chosen = only
            } else if eligible.isEmpty {
                return AccountCoverageSnapshot(market: market, accountLabel: "未找到实盘账户", unavailableReason: "未找到支持\(market.title)的实盘证券账户")
            } else {
                return AccountCoverageSnapshot(market: market, accountLabel: "多个实盘账户", unavailableReason: "检测到多个\(market.title)实盘账户，请在数据源页指定校验账户")
            }

            let header = TrdHeaderPayload(trdEnv: 1, accID: chosen.accID, trdMarket: market.trdMarketCode)
            let currencyCode = market == .us ? 2 : 1 // Currency_USD = 2, Currency_HKD = 1
            let fundsReply: TrdGetFundsReply = try request(
                .trdGetFunds,
                TrdGetFundsRequest(header: header, refreshCache: true, currency: currencyCode)
            )
            var cashByCurrency: [String: Double] = [:]
            if let items = fundsReply.funds?.cashInfoList, !items.isEmpty {
                for item in items {
                    guard let ccy = currencyLabel(item.currency), let amount = item.cash, amount.isFinite else { continue }
                    cashByCurrency[ccy, default: 0] += amount
                }
            } else if let ccy = currencyLabel(fundsReply.funds?.currency ?? currencyCode),
                      let amount = fundsReply.funds?.cash, amount.isFinite {
                cashByCurrency[ccy] = amount
            }

            let posReply: TrdGetPositionListReply = try request(
                .trdGetPositionList,
                TrdGetPositionListRequest(header: header, refreshCache: true)
            )

            var stockPositions: [String: AccountStockPosition] = [:]
            var shortOptionPositions: [(security: QuoteSecurity, qty: Int, currency: String)] = []
            for pos in posReply.positionList ?? [] {
                guard let posMarket = marketFromSecMarket(pos.secMarket, fallback: market) else { continue }
                let rawQty = pos.qty
                if pos.positionSide == 1 || (rawQty ?? 0) < 0 {
                    // Fail closed if a short position has missing/invalid quantity rather than treating it as 0.
                    guard let qty = rawQty, qty.isFinite, abs(qty) > 0, abs(qty).rounded() == abs(qty) else {
                        return AccountCoverageSnapshot(
                            market: market,
                            accountLabel: chosen.maskedLabel,
                            unavailableReason: "已有空头持仓 \(pos.code) 数量缺失或无效，无法准确扣减占用"
                        )
                    }
                    let count = Int(abs(qty))
                    shortOptionPositions.append((
                        security: QuoteSecurity(market: posMarket.openDCode, code: pos.code),
                        qty: count,
                        currency: currencyLabel(pos.currency) ?? posMarket.currency
                    ))
                } else if let qty = rawQty, qty.isFinite, qty > 0, let stock = try? WatchStock(market: posMarket, code: pos.code) {
                    let canSell = pos.canSellQty.map { Int($0.rounded(.towardZero)) }
                    let averageCost = pos.averageCostPrice.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                    stockPositions[stock.id] = AccountStockPosition(
                        stockID: stock.id,
                        sharesTotal: Int(qty.rounded(.towardZero)),
                        sharesCanSell: canSell,
                        shortCallLockedShares: 0,
                        averageCost: averageCost
                    )
                }
            }

            var shortPutSecuredByCurrency: [String: Double] = [:]
            if !shortOptionPositions.isEmpty {
                let securities = shortOptionPositions.map(\.security)
                let snapReply: SnapshotReply = try request(.snapshot, SnapshotRequest(securityList: securities))
                let snapMap = Dictionary((snapReply.snapshotList ?? []).map { ($0.basic.security, $0) }, uniquingKeysWith: { first, _ in first })
                let staticReply: StaticReply = try request(.staticInfo, StaticRequest(market: nil, secType: nil, securityList: securities))
                let staticMap = Dictionary((staticReply.staticInfoList ?? []).map { ($0.basic.security, $0) }, uniquingKeysWith: { first, _ in first })

                for shortPos in shortOptionPositions {
                    let snap = snapMap[shortPos.security]
                    let stat = staticMap[shortPos.security]
                    let snapOpt = snap?.optionExData
                    let statOpt = stat?.optionExData
                    if snapOpt == nil && statOpt == nil {
                        // Only skip as non-option if static info positively identifies a non-option security (secType != 8).
                        if let secType = stat?.basic.secType, secType != 0, secType != 8 {
                            continue
                        }
                        return AccountCoverageSnapshot(
                            market: market,
                            accountLabel: chosen.maskedLabel,
                            unavailableReason: "已有空头持仓 \(shortPos.security.code) 期权元数据缺失，无法确认占用"
                        )
                    }
                    let optType = snapOpt?.type ?? statOpt?.type
                    guard optType == 1 || optType == 2 else {
                        return AccountCoverageSnapshot(
                            market: market,
                            accountLabel: chosen.maskedLabel,
                            unavailableReason: "已有空头期权 \(shortPos.security.code) 合约类型未知，无法准确扣减占用"
                        )
                    }
                    let multCandidates: [Double] = [
                        snapOpt?.contractMultiplier,
                        snapOpt?.contractSizeFloat,
                        snapOpt?.contractSize.map(Double.init),
                        stat?.basic.lotSize.map(Double.init)
                    ].compactMap { $0 }
                    guard let firstMult = multCandidates.first,
                          firstMult.isFinite, firstMult > 0, firstMult < Double(Int.max), firstMult.rounded() == firstMult,
                          multCandidates.allSatisfy({ $0 == firstMult }) else {
                        return AccountCoverageSnapshot(
                            market: market,
                            accountLabel: chosen.maskedLabel,
                            unavailableReason: "已有空头期权 \(shortPos.security.code) 合约乘数未知或冲突，无法准确扣减占用"
                        )
                    }
                    let multiplier = Int(firstMult)
                    if optType == 2 {
                        guard let strike = snapOpt?.strikePrice ?? statOpt?.strikePrice, strike.isFinite, strike > 0 else {
                            return AccountCoverageSnapshot(
                                market: market,
                                accountLabel: chosen.maskedLabel,
                                unavailableReason: "已有 Short Put \(shortPos.security.code) 行权价缺失，无法扣减占用现金"
                            )
                        }
                        shortPutSecuredByCurrency[shortPos.currency, default: 0] += strike * Double(multiplier) * Double(shortPos.qty)
                    } else if optType == 1 {
                        guard let owner = snapOpt?.owner ?? statOpt?.owner,
                              let ownerMarket: Market = owner.market == Market.us.openDCode ? .us : (owner.market == Market.hk.openDCode ? .hk : nil),
                              let ownerStock = try? WatchStock(market: ownerMarket, code: owner.code) else {
                            return AccountCoverageSnapshot(
                                market: market,
                                accountLabel: chosen.maskedLabel,
                                unavailableReason: "已有 Short Call \(shortPos.security.code) 正股归属缺失，无法扣减锁定股数"
                            )
                        }
                        var entry = stockPositions[ownerStock.id] ?? AccountStockPosition(stockID: ownerStock.id, sharesTotal: 0, sharesCanSell: 0, shortCallLockedShares: 0)
                        entry.shortCallLockedShares += shortPos.qty * multiplier
                        stockPositions[ownerStock.id] = entry
                    }
                }
            }

            return AccountCoverageSnapshot(
                market: market,
                accountLabel: chosen.maskedLabel,
                cash: AccountCashSnapshot(cashByCurrency: cashByCurrency, shortPutSecuredByCurrency: shortPutSecuredByCurrency),
                stockPositions: stockPositions,
                observedAt: Date(),
                unavailableReason: nil
            )
        } catch {
            return AccountCoverageSnapshot(
                market: market,
                accountLabel: "读取失败",
                unavailableReason: error.localizedDescription
            )
        }
    }

    private func currencyLabel(_ code: Int?) -> String? {
        switch code {
        case 1: return "HKD"
        case 2: return "USD"
        case 3: return "CNY"
        default: return nil
        }
    }

    private func marketFromSecMarket(_ secMarket: Int?, fallback: Market) -> Market? {
        switch secMarket {
        case 1: return .hk
        case 2: return .us
        case nil, 0: return fallback
        default: return nil
        }
    }
    func flushHistoryCache(keeping retainedStockIDs: Set<String>? = nil) { historyCache.flush(keeping: retainedStockIDs) }

    func historyCloses(stock: WatchStock, today: String, sessions: [String], expiries: [String], calendarEnd: String) throws -> [String: Double] {
        let owner = QuoteSecurity(market: stock.market.openDCode, code: stock.code)
        let days = Set(sessions)
        let formatter = MarketDate.formatter(stock.market)
        return try historyCache.closes(stock: stock, today: today, sessions: sessions, expiries: expiries, calendarEnd: calendarEnd) { begin, end in
            var closes: [String: Double] = [:], key: String?, seenKeys = Set<String>()
            for page in 0..<20 {
                let reply: HistoryReply = try self.request(.history, HistoryRequest(security: owner, beginTime: begin, endTime: end, nextReqKey: key))
                guard reply.security == owner else {
                    self.session?.close(); self.session = nil
                    self.connectionFailure = OpenDError.invalidResponse.localizedDescription
                    self.connectionFailureError = .invalidResponse
                    self.fatalConnectionError = self.connectionFailure
                    throw OpenDError.invalidResponse
                }
                for bar in reply.klList ?? [] where !bar.isBlank {
                    let day = String(bar.time.prefix(10))
                    guard day >= begin, day < end, days.contains(day), QFQHistoryBucket.isDay(day, formatter: formatter),
                          let close = bar.closePrice, close.isFinite, close > 0 else { continue }
                    if let prior = closes[day], abs(prior - close) > 1e-12 { throw AnalysisError.message("历史日线同日收盘冲突") }
                    if closes[day] == nil { closes[day] = close }
                }
                key = reply.nextReqKey?.isEmpty == false ? reply.nextReqKey : nil
                guard let next = key else { return closes }
                guard seenKeys.insert(next).inserted else { throw AnalysisError.message("历史日线分页未推进") }
                if page == 19 { throw AnalysisError.message("历史日线分页超过 20 页") }
            }
            throw AnalysisError.message("历史日线分页超过 20 页")
        }
    }

    func scanStock(
        _ stock: WatchStock,
        enabled: [Strategy],
        today: String,
        fx: Double?,
        defaults: MarketFilterDefaults,
        coverage: AccountCoverageSnapshot? = nil
    ) throws -> [StockResult] {
        let owner = QuoteSecurity(market: stock.market.openDCode, code: stock.code)
        var results = enabled.map { StockResult(stock: stock, strategy: $0) }
        for i in results.indices {
            if let error = stock[results[i].strategy].validationMessage(for: results[i].strategy) { results[i].reasons = [error] }
        }
        guard results.contains(where: { $0.reasons.isEmpty }) else { return results }
        let spotReply: SnapshotReply = try request(.snapshot, SnapshotRequest(securityList: [owner]))
        guard let spotQuote = spotReply.snapshotList?.first(where: { $0.basic.security == owner }),
              let spot = spotQuote.basic.curPrice, spot > 0, spotQuote.basic.secStatus == 1, spotQuote.basic.isSuspend == false,
              let observed = spotQuote.basic.updateTime.flatMap({ MarketDate.formatter(stock.market, format: "yyyy-MM-dd HH:mm:ss").date(from: $0) }),
              (0...300).contains(Date().timeIntervalSince(observed)) else { throw AnalysisError.message("标的现价缺失、过期、停牌或状态未知") }
        let expiries: ExpiryReply = try request(.expiration, OwnerRequest(owner: owner))
        let dates = Array(Set((expiries.dateList ?? []).compactMap(\.strikeTime))).sorted()
        var policies: [Strategy: EffectivePolicy] = [:]
        for i in results.indices where results[i].reasons.isEmpty {
            let strategy = results[i].strategy
            var averageCost: Double?
            if strategy == .cc, let coverage, coverage.unavailableReason == nil,
               let position = coverage.stockPositions[stock.id], position.sharesTotal > 0 {
                guard let cost = position.averageCost, cost.isFinite, cost > 0 else {
                    results[i].incomplete = true
                    results[i].reasons = ["正股平均成本价缺失，无法确认 CC 成本底线"]
                    continue
                }
                averageCost = cost
            }
            do {
                policies[strategy] = try EffectivePolicy(
                    settings: stock[strategy],
                    strategy: strategy,
                    market: stock.market,
                    spot: spot,
                    defaults: defaults,
                    averageCost: averageCost
                )
            }
            catch { results[i].reasons = [error.localizedDescription] }
        }
        guard !policies.isEmpty else { return results }
        let selected = dates.filter { expiry in
            guard let dte = MarketDate.distance(from: today, to: expiry, market: stock.market) else { return false }
            return policies.values.contains { ($0.minDTE...$0.maxDTE).contains(dte) }
        }
        guard let last = selected.last else {
            for i in results.indices where results[i].reasons.isEmpty { results[i].reasons = ["配置期限内没有期权到期日"] }; return results
        }
        var calendarEnd = min(last, String(today.prefix(4)) + "-12-31")
        var sessions: [String] = [], closes: [String: Double] = [:], historyError: String?
        do {
            let calendar = try rvCalendar(market: stock.market, today: today, last: last)
            sessions = calendar.sessions; calendarEnd = calendar.end
            closes = try historyCloses(stock: stock, today: today, sessions: sessions, expiries: selected, calendarEnd: calendarEnd)
        } catch is CancellationError { closes = [:]; throw CancellationError() }
        catch { closes = [:]; if fatalConnectionError != nil { throw error }; historyError = error.localizedDescription }
        var rvCache = StrategyEngine.RVWindowCache(closes: closes, sessions: sessions, today: today)
        for expiry in selected {
            try Task.checkCancellation()
            let dte = MarketDate.distance(from: today, to: expiry, market: stock.market)!
            let rv = expiry <= calendarEnd ? rvCache.value(expiry: expiry) : nil
            var earningsBlocked: Bool?
            do {
                let begin = max(today, MarketDate.adding(-6, to: expiry, market: stock.market)!)
                let items = try earningsItems(market: stock.market.openDCode, begin: begin, end: expiry)
                earningsBlocked = try Self.checkEarningsWindow(items: items, owner: owner, market: stock.market, begin: begin, expiry: expiry)
            } catch is CancellationError { throw CancellationError() }
            catch { if fatalConnectionError != nil { throw error }; earningsBlocked = nil }
            let chain: ChainReply
            do { chain = try request(.chain, ChainRequest(owner: owner, beginTime: expiry, endTime: expiry)) }
            catch is CancellationError { throw CancellationError() }
            catch {
                if fatalConnectionError != nil { throw error }
                for i in results.indices where policies[results[i].strategy] != nil { results[i].incomplete = true; results[i].reasons.append("\(expiry)：\(error.localizedDescription)") }; continue
            }
            let rawContracts = (chain.optionChain ?? []).flatMap { $0.option ?? [] }.flatMap { [$0.put, $0.call].compactMap { $0 } }
            if rawContracts.contains(where: { $0.optionExData == nil || ![1,2].contains($0.optionExData?.type ?? 0) }) {
                for i in results.indices where policies[results[i].strategy] != nil { results[i].incomplete = true; results[i].reasons.append("\(expiry)：期权链身份字段缺失") }
            }
            let contracts = rawContracts.filter { item in
                guard let option = item.optionExData, let strategy: Strategy = option.type == 1 ? .cc : option.type == 2 ? .csp : nil,
                      let policy = policies[strategy], (policy.minDTE...policy.maxDTE).contains(dte) else { return false }
                return option.strikePrice >= policy.minStrike && option.strikePrice <= policy.maxStrike
            }
            for offset in stride(from: 0, to: contracts.count, by: 100) {
                let batch = Array(contracts[offset..<min(offset + 100, contracts.count)])
                let quotes: [Snapshot]
                do {
                    let reply: SnapshotReply = try request(.snapshot, SnapshotRequest(securityList: batch.map { $0.basic.security }))
                    quotes = reply.snapshotList ?? []
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if fatalConnectionError != nil { throw error }
                    for i in results.indices where policies[results[i].strategy] != nil { results[i].incomplete = true; results[i].reasons.append("快照失败：\(error.localizedDescription)") }; continue
                }
                let quotesBySecurity = Dictionary(grouping: quotes, by: { $0.basic.security })
                let received = Date()
                for item in batch {
                    guard let option = item.optionExData else { continue }
                    let strategy: Strategy = option.type == 1 ? .cc : .csp
                    guard let index = results.firstIndex(where: { $0.strategy == strategy }), let policy = policies[strategy] else { continue }
                    let matches = quotesBySecurity[item.basic.security] ?? []
                    guard matches.count == 1, let quote = matches.first else { results[index].incomplete = true; results[index].reasons.append("\(item.basic.security.code)：快照缺失或重复"); continue }
                    if option.optionStandardType == 2 || option.suspend || quote.basic.isSuspend == true || (quote.basic.secStatus != nil && quote.basic.secStatus != 1 && quote.basic.secStatus != 0) {
                        results[index].reasons.append("\(item.basic.security.code)：非标准合约、停牌或不可用证券状态")
                        continue
                    }
                    var gaps: [String] = []
                    if option.owner != owner || option.strikeTime != expiry || quote.optionExData?.owner != owner || quote.optionExData?.strikePrice != option.strikePrice || quote.optionExData?.type != option.type { gaps.append("合约身份字段不一致") }
                    if option.optionStandardType != 1 || item.basic.secType != 8 || option.suspend || quote.basic.isSuspend != false || quote.basic.secStatus != 1 { gaps.append("合约非标准、停牌或状态未知") }
                    if Date().timeIntervalSince(observed) > 300 { gaps.append("扫描期间标的现价已过期，请减少关注或收窄期限") }
                    if let historyError { gaps.append("历史数据：\(historyError)") }
                    let rawShares = quote.optionExData?.contractSizeFloat ?? quote.optionExData?.contractSize.map(Double.init)
                    let validShares = rawShares.map { $0.isFinite && $0 > 0 && $0 < Double(Int.max) && $0.rounded() == $0 } ?? false
                    let shares = validShares ? rawShares.map(Int.init) : nil
                    if shares != item.basic.lotSize { gaps.append("期权链与快照合约股数冲突") }
                    if let other = quote.optionExData?.contractMultiplier, other != rawShares { gaps.append("快照合约规模字段冲突") }
                    let evidence = OptionEvidence(id: "\(stock.market.rawValue).\(item.basic.security.code)", stockID: stock.id,
                        strategy: strategy, expiry: expiry, dte: dte, spot: spot, strike: option.strikePrice, multiplier: shares,
                        bid: quote.basic.bidPrice, ask: quote.basic.askPrice, tick: quote.basic.priceSpread,
                        openInterest: quote.optionExData?.openInterest.flatMap { $0 >= 0 ? $0 : nil }, delta: quote.optionExData?.delta,
                        iv: quote.optionExData?.impliedVolatility.map { $0 / 100 }, rv: rv, cnyRate: fx,
                        earningsBlocked: earningsBlocked, receivedAt: received, spotObservedAt: observed, unavailable: gaps)
                    let evaluated = StrategyEngine.evaluate(evidence, policy: policy, market: stock.market, now: Date())
                    if let candidate = evaluated.candidate { results[index].candidates.append(candidate) }
                    results[index].incomplete = results[index].incomplete || evaluated.incomplete
                    results[index].reasons += evaluated.reasons.map { "\(item.basic.security.code)：\($0)" }
                }
            }
        }
        for i in results.indices {
            results[i].candidates = StrategyEngine.rank(results[i].candidates)
            results[i].reasons = StockResult.consolidateReasons(results[i].reasons)
            if results[i].candidates.isEmpty && results[i].reasons.isEmpty { results[i].reasons = ["行权价与期限范围内没有合格合约"] }
        }
        return results
    }
}

private struct KeepAliveRequest: Encodable { let time: String }
private struct EmptyReply: Decodable {}
