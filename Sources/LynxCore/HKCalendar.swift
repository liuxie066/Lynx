import Foundation

private func buildYearlySchedule(
    year: Int,
    market: Market,
    holidays: Set<String>,
    halfDays: Set<String>
) -> [String: Int] {
    let f = MarketDate.formatter(market)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = f.timeZone
    var day = "\(year)-01-01"
    let end = "\(year)-12-31"
    var result: [String: Int] = [:]
    while day <= end {
        let weekday = calendar.component(.weekday, from: f.date(from: day)!)
        let suffix = String(day.suffix(5))
        if weekday != 1 && weekday != 7 && !holidays.contains(suffix) {
            result[day] = halfDays.contains(suffix) ? 1 : 0
        }
        day = MarketDate.adding(1, to: day, market: market)!
    }
    return result
}

// Scheduled HKEX securities calendars (2026 & 2027), aligned with the reviewed OM baseline.
// Used for frontend default market selection (2026 & 2027) and cross-year RV coverage (2027 only).
// Half-days count as one close-to-close RV session and close at 12:00 Asia/Hong_Kong.
// Never used as the live scan market-state gate (OpenD Qot_GetMarketState 3223 is authoritative).
public enum HKCalendar {
    public static let source2026 = "https://www.hkex.com.hk/News/HKEX-Calendar?sc_lang=en"
    public static let dataset2026 = "HKEX_2026_SCHEDULED_v1"
    public static let source = "https://www.hkex.com.hk/Services/Circulars-and-Notices/Participant-and-Members-Circulars/SEHK/2026/SEHK_CT_077_2026Jun01162846?sc_lang=en"
    public static let dataset = "HKEX_CT07726_2027_v1"

    public static func schedule2026() -> [String: Int] { schedule2026Table }
    public static func schedule2027() -> [String: Int] { schedule2027Table }
    public static func schedule(forYear year: Int) -> [String: Int]? {
        switch year {
        case 2026: return schedule2026Table
        case 2027: return schedule2027Table
        default: return nil
        }
    }

    private static let schedule2026Table: [String: Int] = buildYearlySchedule(
        year: 2026,
        market: .hk,
        holidays: ["01-01", "02-17", "02-18", "02-19", "04-03", "04-06", "04-07", "05-01", "05-25", "06-19", "07-01", "10-01", "10-19", "12-25"],
        halfDays: ["02-16", "12-24", "12-31"]
    )
    private static let schedule2027Table: [String: Int] = buildYearlySchedule(
        year: 2027,
        market: .hk,
        holidays: ["01-01", "02-08", "02-09", "03-26", "03-29", "04-05", "05-13", "06-09", "07-01", "09-16", "10-01", "10-08", "12-27"],
        halfDays: ["02-05", "12-24", "12-31"]
    )

    public static func agrees(provider: [String: Int], schedule: [String: Int]) -> Bool {
        provider.allSatisfy { day, type in
            guard let expected = schedule[day] else { return false }
            return type == 0 ? expected == 0 : [1,2].contains(type) && expected == 1
        }
    }
}

// Scheduled US underlying-equity calendars (2026 & 2027), aligned with the reviewed OM baseline.
// 2027 uses NYSE dates with TradeStation's NYSE/Nasdaq applicability statement (not independent Nasdaq confirmation).
// Used for frontend default market selection (2026 & 2027) and cross-year RV coverage (2027 only).
// Half-days count as one close-to-close RV session and close at 13:00 America/New_York.
// Never used as the live scan market-state gate (OpenD Qot_GetMarketState 3223 is authoritative).
public enum USCalendar {
    public static let source2026 = "https://www.nyse.com/trade/hours-calendars"
    public static let dataset2026 = "NYSE_NASDAQ_2026_SCHEDULED_v1"
    public static let source = "https://www.nyse.com/trade/hours-calendars"
    public static let applicabilitySource = "https://www.tradestation.com/learn/market-hours/stock-market-holidays/"
    public static let dataset = "NYSE_2027_TRADESTATION_20261109_v1"

    public static func schedule2026() -> [String: Int] { schedule2026Table }
    public static func schedule2027() -> [String: Int] { schedule2027Table }
    public static func schedule(forYear year: Int) -> [String: Int]? {
        switch year {
        case 2026: return schedule2026Table
        case 2027: return schedule2027Table
        default: return nil
        }
    }

    private static let schedule2026Table: [String: Int] = buildYearlySchedule(
        year: 2026,
        market: .us,
        holidays: ["01-01", "01-19", "02-16", "04-03", "05-25", "06-19", "07-03", "09-07", "11-26", "12-25"],
        halfDays: ["11-27", "12-24"]
    )
    private static let schedule2027Table: [String: Int] = buildYearlySchedule(
        year: 2027,
        market: .us,
        holidays: ["01-01", "01-18", "02-15", "03-26", "05-31", "06-18", "07-05", "09-06", "11-25", "12-24"],
        halfDays: ["11-26"]
    )

    public static func agrees(provider: [String: Int], schedule: [String: Int]) -> Bool {
        provider.allSatisfy { day, type in
            guard let expected = schedule[day] else { return false }
            return type == 0 ? expected == 0 : [1,2].contains(type) && expected == 1
        }
    }
}
