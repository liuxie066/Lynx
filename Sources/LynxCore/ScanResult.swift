import Foundation

public struct ScreeningReasonGroup: Equatable, Sendable, Identifiable {
    public let subject: String?
    public let details: [String]
    public var id: String { subject ?? ("__general__." + details.joined(separator: "；")) }
    public var formattedLine: String {
        let body = details.joined(separator: "；")
        if let subject { return "\(subject)：\(body)" }
        return body
    }
    public init(subject: String?, details: [String]) {
        self.subject = subject
        self.details = details
    }
}

public struct StockResult: Codable, Equatable, Sendable, Identifiable {
    public let stock: WatchStock
    public let strategy: Strategy
    public var candidates: [Candidate] = []
    public var reasons: [String] = []
    public var incomplete = false
    public var id: String { stock.id + "." + strategy.rawValue }
    public init(stock: WatchStock, strategy: Strategy) { self.stock = stock; self.strategy = strategy }

    public var groupedReasons: [ScreeningReasonGroup] {
        Self.groupReasons(reasons)
    }

    public static func normalizeReasonSubject(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if (lower.hasPrefix("us.") || lower.hasPrefix("hk.")), trimmed.count > 3 {
            return String(trimmed.dropFirst(3))
        }
        return trimmed
    }

    public static func groupReasons(_ reasons: [String]) -> [ScreeningReasonGroup] {
        var general: [String] = []
        var generalSeen = Set<String>()
        var grouped: [String: [String]] = [:]
        var detailSeen: [String: Set<String>] = [:]

        for raw in reasons {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let colon = trimmed.firstIndex(of: "：") {
                let rawSubject = String(trimmed[..<colon])
                let detailText = String(trimmed[trimmed.index(after: colon)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let subject = normalizeReasonSubject(rawSubject)
                guard !subject.isEmpty, !detailText.isEmpty else { continue }
                let parts = detailText
                    .split(separator: "；")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                for part in parts {
                    if detailSeen[subject, default: []].insert(part).inserted {
                        grouped[subject, default: []].append(part)
                    }
                }
            } else if generalSeen.insert(trimmed).inserted {
                general.append(trimmed)
            }
        }

        var output: [ScreeningReasonGroup] = general.map { ScreeningReasonGroup(subject: nil, details: [$0]) }
        for subject in grouped.keys.sorted() {
            if let details = grouped[subject], !details.isEmpty {
                output.append(ScreeningReasonGroup(subject: subject, details: details))
            }
        }
        return output
    }

    public static func consolidateReasons(_ reasons: [String]) -> [String] {
        groupReasons(reasons).map(\.formattedLine)
    }
}
public struct MarketResult: Codable, Equatable, Sendable {
    public let market: Market
    public let startedAt: Date
    public var completedAt: Date
    public var stocks: [StockResult]
    public var connectionFailure: String?
    public var complete: Bool { connectionFailure == nil && stocks.allSatisfy { !$0.incomplete } }
    public init(market: Market, startedAt: Date, completedAt: Date, stocks: [StockResult]) {
        self.market = market; self.startedAt = startedAt; self.completedAt = completedAt; self.stocks = stocks
    }
    public mutating func finish(at now: Date) {
        completedAt = now
        for index in stocks.indices {
            let expired = stocks[index].candidates.filter { candidate in
                !(0...300).contains(now.timeIntervalSince(candidate.evidence.receivedAt)) ||
                candidate.evidence.spotObservedAt.map { !(0...300).contains(now.timeIntervalSince($0)) } ?? true
            }
            if !expired.isEmpty {
                let ids = Set(expired.map(\.id))
                stocks[index].candidates.removeAll { ids.contains($0.id) }
                stocks[index].incomplete = true
                stocks[index].reasons.append("部分行情在扫描完成前已过期；请收窄期限或减少同时关注的股票")
            }
        }
    }
    public func representatives(_ strategy: Strategy) -> [Candidate] {
        StrategyEngine.rank(stocks.filter { $0.strategy == strategy }.compactMap { $0.candidates.first }, acrossStocks: true)
    }
    public func top(_ strategy: Strategy) -> [String] { Array(representatives(strategy).prefix(3).map(\.id)) }
}
public enum ScanOutcome: Sendable {
    case closed(String)
    case result(MarketResult)
}
public struct MarketRecord: Codable, Equatable, Sendable {
    public var result: MarketResult?
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var message = "尚未刷新"
    public var stale = true
    public var baseline: [String: [String]] = [:]
    public var changes: [String: String] = [:]
    public var previousRanking: [String: [String]]?
    public var faultNotified = false
    public init() {}
    public mutating func accept(_ result: MarketResult) -> [Strategy] {
        self.result = result
        stale = !result.complete
        guard result.complete else { message = "数据不完整 · 查看各标的原因"; return [] }
        lastSuccess = result.completedAt
        message = "刷新成功"
        faultNotified = false
        changes = [:]
        var changed: [Strategy] = []
        for strategy in Strategy.allCases {
            let all = result.representatives(strategy).map(\.id)
            let new = Array(all.prefix(3))
            let old = baseline[strategy.rawValue]
            if let old, old != new { changed.append(strategy) }
            let previous = previousRanking?[strategy.rawValue] ?? old ?? []
            var previousIndices: [String: Int] = [:]
            for (index, id) in previous.enumerated() where previousIndices[id] == nil {
                previousIndices[id] = index
            }
            for (index, id) in all.enumerated() {
                if let before = previousIndices[id] {
                    let delta = before - index
                    changes[id] = delta == 0 ? "持平" : delta > 0 ? "上升 \(delta) 位" : "下降 \(-delta) 位"
                } else { changes[id] = "新增" }
            }
            baseline[strategy.rawValue] = new
            if previousRanking == nil { previousRanking = [:] }
            previousRanking?[strategy.rawValue] = all
        }
        return changed
    }
    public mutating func invalidate() { stale = true; baseline = [:]; previousRanking = [:]; changes = [:]; message = "设置已变更 · 等待刷新" }
}
public struct SavedResults: Codable, Sendable {
    public var schemaVersion = 1
    public var configuration: AppConfiguration
    public var markets: [String: MarketRecord]
    public init(configuration: AppConfiguration, markets: [String: MarketRecord]) { self.configuration = configuration; self.markets = markets }
}
public enum MarketDate {
    public static func formatter(_ market: Market, format: String = "yyyy-MM-dd") -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: market == .us ? "America/New_York" : "Asia/Hong_Kong"); f.dateFormat = format
        f.isLenient = false; return f
    }
    public static func day(_ date: Date, market: Market) -> String { formatter(market).string(from: date) }
    public static func adding(_ days: Int, to day: String, market: Market) -> String? {
        let f = formatter(market); guard let date = f.date(from: day) else { return nil }
        var c = Calendar(identifier: .gregorian); c.timeZone = f.timeZone
        return c.date(byAdding: .day, value: days, to: date).map(f.string(from:))
    }
    public static func distance(from start: String, to end: String, market: Market) -> Int? {
        let f = formatter(market); guard let a = f.date(from: start), let b = f.date(from: end) else { return nil }
        var c = Calendar(identifier: .gregorian); c.timeZone = f.timeZone
        return c.dateComponents([.day], from: a, to: b).day
    }
}

public enum DefaultMarketSelector {
    /// Morning switch hour (08:00 -> HK), evening switch hour (20:00 -> US) in local/Beijing time.
    public static let morningSwitchHour = 8
    public static let eveningSwitchHour = 20
    public static var defaultTimeZone: TimeZone { TimeZone(identifier: "Asia/Shanghai") ?? .current }

    public static func isRegularSessionOpen(_ market: Market, at date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: market == .us ? "America/New_York" : "Asia/Hong_Kong") ?? .current
        let comps = calendar.dateComponents([.year, .weekday, .hour, .minute], from: date)
        guard let weekday = comps.weekday, weekday != 1, weekday != 7,
              let hour = comps.hour, let minute = comps.minute else { return false }
        let minutes = hour * 60 + minute
        switch market {
        case .us:
            return (9 * 60 + 30 ..< 16 * 60).contains(minutes)
        case .hk:
            if comps.year == 2027 {
                let day = MarketDate.day(date, market: .hk)
                let schedule = HKCalendar.schedule2027()
                guard let kind = schedule[day] else { return false }
                if kind == 1 { return (9 * 60 + 30 ..< 12 * 60).contains(minutes) }
            }
            return (9 * 60 + 30 ..< 12 * 60).contains(minutes)
                || (13 * 60 ..< 16 * 60).contains(minutes)
        }
    }

    /// Returns a unique edge-trigger slot for [08:00, 20:00) (morning/HK) and [20:00, next 08:00) (evening/US).
    /// Crossing midnight stays in the previous evening's slot so it does not trigger a spurious switch at 00:00.
    public static func scheduleSlot(at date: Date, timeZone: TimeZone = defaultTimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        if (morningSwitchHour ..< eveningSwitchHour).contains(hour) {
            return "\(formatter.string(from: date))-morning"
        }
        let anchorDate: Date
        if hour < morningSwitchHour, let prev = calendar.date(byAdding: .day, value: -1, to: date) {
            anchorDate = prev
        } else {
            anchorDate = date
        }
        return "\(formatter.string(from: anchorDate))-evening"
    }

    public static func preferredMarket(
        at date: Date,
        openMarkets: Set<Market>? = nil,
        stocks: [WatchStock] = [],
        timeZone: TimeZone = defaultTimeZone
    ) -> Market {
        let hasUS = stocks.contains { $0.market == .us }
        let hasHK = stocks.contains { $0.market == .hk }
        if hasUS && !hasHK { return .us }
        if hasHK && !hasUS { return .hk }

        if let openMarkets {
            if openMarkets.contains(.hk) && !openMarkets.contains(.us) { return .hk }
            if openMarkets.contains(.us) && !openMarkets.contains(.hk) { return .us }
        } else {
            let hkOpen = isRegularSessionOpen(.hk, at: date)
            let usOpen = isRegularSessionOpen(.us, at: date)
            if hkOpen && !usOpen { return .hk }
            if usOpen && !hkOpen { return .us }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        return (morningSwitchHour ..< eveningSwitchHour).contains(hour) ? .hk : .us
    }
}
