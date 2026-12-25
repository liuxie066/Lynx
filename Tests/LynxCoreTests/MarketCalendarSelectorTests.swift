import Foundation
import Testing
@testable import LynxCore

private let hkTimeZone = TimeZone(identifier: "Asia/Hong_Kong")!
private let usTimeZone = TimeZone(identifier: "America/New_York")!
private let beijingTimeZone = TimeZone(identifier: "Asia/Shanghai")!

private func zonedDate(
    _ year: Int,
    _ month: Int,
    _ day: Int,
    _ hour: Int,
    _ minute: Int,
    timeZone: TimeZone
) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func zonedDate(isoDay: String, hour: Int, minute: Int, timeZone: TimeZone) -> Date {
    let parts = isoDay.split(separator: "-").map { Int($0)! }
    return zonedDate(parts[0], parts[1], parts[2], hour, minute, timeZone: timeZone)
}

@Test func hkCalendar2026And2027MatchReviewedOMDatasetsAndYearLookup() {
    let schedule2026 = HKCalendar.schedule2026()
    #expect(HKCalendar.dataset2026 == "HKEX_2026_SCHEDULED_v1")
    #expect(HKCalendar.source2026 == "https://www.hkex.com.hk/News/HKEX-Calendar?sc_lang=en")
    #expect(schedule2026.count == 247)
    let hk2026Holidays = [
        "2026-01-01", "2026-02-17", "2026-02-18", "2026-02-19",
        "2026-04-03", "2026-04-06", "2026-04-07", "2026-05-01",
        "2026-05-25", "2026-06-19", "2026-07-01", "2026-10-01",
        "2026-10-19", "2026-12-25"
    ]
    for day in hk2026Holidays {
        #expect(schedule2026[day] == nil)
    }
    for day in ["2026-02-16", "2026-12-24", "2026-12-31"] {
        #expect(schedule2026[day] == 1)
    }
    #expect(schedule2026.filter { $0.value == 1 }.count == 3)
    #expect(schedule2026["2026-09-26"] == nil)
    #expect(schedule2026["2026-12-26"] == nil)
    #expect(schedule2026.keys.allSatisfy { $0 >= "2026-01-01" && $0 <= "2026-12-31" })

    let schedule2027 = HKCalendar.schedule2027()
    #expect(HKCalendar.dataset == "HKEX_CT07726_2027_v1")
    #expect(schedule2027.count == 248)
    let hk2027Holidays = [
        "2027-01-01", "2027-02-08", "2027-02-09", "2027-03-26",
        "2027-03-29", "2027-04-05", "2027-05-13", "2027-06-09",
        "2027-07-01", "2027-09-16", "2027-10-01", "2027-10-08",
        "2027-12-27"
    ]
    for day in hk2027Holidays {
        #expect(schedule2027[day] == nil)
    }
    for day in ["2027-02-05", "2027-12-24", "2027-12-31"] {
        #expect(schedule2027[day] == 1)
    }
    #expect(schedule2027.filter { $0.value == 1 }.count == 3)
    #expect(schedule2027.keys.allSatisfy { $0 >= "2027-01-01" && $0 <= "2027-12-31" })

    var copy2026 = HKCalendar.schedule2026()
    copy2026["2026-12-31"] = 0
    copy2026["2026-12-25"] = 0
    #expect(HKCalendar.schedule2026()["2026-12-31"] == 1)
    #expect(HKCalendar.schedule2026()["2026-12-25"] == nil)

    #expect(HKCalendar.schedule(forYear: 2025) == nil)
    #expect(HKCalendar.schedule(forYear: 2026) == schedule2026)
    #expect(HKCalendar.schedule(forYear: 2027) == schedule2027)
    #expect(HKCalendar.schedule(forYear: 2028) == nil)
}

@Test func isRegularSessionOpenRejectsAll2026And2027HolidaysForHKAndUS() {
    let hkHolidays = [
        // 2026 (14)
        "2026-01-01", "2026-02-17", "2026-02-18", "2026-02-19",
        "2026-04-03", "2026-04-06", "2026-04-07", "2026-05-01",
        "2026-05-25", "2026-06-19", "2026-07-01", "2026-10-01",
        "2026-10-19", "2026-12-25",
        // 2027 (13)
        "2027-01-01", "2027-02-08", "2027-02-09", "2027-03-26",
        "2027-03-29", "2027-04-05", "2027-05-13", "2027-06-09",
        "2027-07-01", "2027-09-16", "2027-10-01", "2027-10-08",
        "2027-12-27"
    ]
    for day in hkHolidays {
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 10, minute: 30, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 14, minute: 0, timeZone: hkTimeZone)))
    }

    let usHolidays = [
        // 2026 (10)
        "2026-01-01", "2026-01-19", "2026-02-16", "2026-04-03", "2026-05-25",
        "2026-06-19", "2026-07-03", "2026-09-07", "2026-11-26", "2026-12-25",
        // 2027 (10)
        "2027-01-01", "2027-01-18", "2027-02-15", "2027-03-26", "2027-05-31",
        "2027-06-18", "2027-07-05", "2027-09-06", "2027-11-25", "2027-12-24"
    ]
    for day in usHolidays {
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 10, minute: 30, timeZone: usTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 14, minute: 0, timeZone: usTimeZone)))
    }
}

@Test func isRegularSessionOpenEnforcesHalfDayAndRegularSessionBoundaries() {
    // HK half-days (2026 & 2027): 09:30..<12:00 HKT only, no afternoon session.
    for day in ["2026-02-16", "2026-12-24", "2026-12-31", "2027-02-05", "2027-12-24", "2027-12-31"] {
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 9, minute: 29, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 9, minute: 30, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 11, minute: 59, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 12, minute: 0, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 13, minute: 0, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 13, minute: 30, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 15, minute: 59, timeZone: hkTimeZone)))
    }

    // HK regular day lunch break and closing boundaries.
    for day in ["2026-12-28", "2027-01-04"] {
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 9, minute: 29, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 9, minute: 30, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 11, minute: 59, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 12, minute: 0, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 12, minute: 59, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 13, minute: 0, timeZone: hkTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 15, minute: 59, timeZone: hkTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(isoDay: day, hour: 16, minute: 0, timeZone: hkTimeZone)))
    }

    // US half-days (2026 & 2027): 09:30..<13:00 ET only.
    for day in ["2026-11-27", "2026-12-24", "2027-11-26"] {
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 9, minute: 29, timeZone: usTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 9, minute: 30, timeZone: usTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 12, minute: 59, timeZone: usTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 13, minute: 0, timeZone: usTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 14, minute: 0, timeZone: usTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 15, minute: 59, timeZone: usTimeZone)))
    }

    // US regular-session edge dates: 2026-07-02 (full day before observed Jul 3) and 2027-12-31 (full day).
    for day in ["2026-07-02", "2027-12-31"] {
        #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 13, minute: 30, timeZone: usTimeZone)))
        #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 15, minute: 59, timeZone: usTimeZone)))
        #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(isoDay: day, hour: 16, minute: 0, timeZone: usTimeZone)))
    }
}

@Test func isRegularSessionOpenHandlesDSTTransitionsAndCrossMidnightBoundaries() {
    // 2026 spring DST (Mar 8) -> Mar 9 (Mon, EDT UTC-4): 21:30..04:00(+1) Beijing.
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 3, 9, 21, 29, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 3, 9, 21, 30, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 3, 10, 3, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 3, 10, 4, 0, timeZone: beijingTimeZone)))

    // 2026 fall DST (Nov 1) -> Nov 2 (Mon, EST UTC-5): 22:30..05:00(+1) Beijing.
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 2, 21, 30, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 2, 22, 29, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 2, 22, 30, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 3, 4, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 3, 5, 0, timeZone: beijingTimeZone)))

    // 2027 spring DST (Mar 14) -> Mar 15 (Mon, EDT UTC-4): 21:30..04:00(+1) Beijing.
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 3, 15, 21, 29, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 3, 15, 21, 30, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 3, 16, 3, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 3, 16, 4, 0, timeZone: beijingTimeZone)))

    // 2027 fall DST (Nov 7) -> Nov 8 (Mon, EST UTC-5): 22:30..05:00(+1) Beijing.
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 11, 8, 21, 30, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 11, 8, 22, 29, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 11, 8, 22, 30, timeZone: beijingTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 11, 9, 4, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2027, 11, 9, 5, 0, timeZone: beijingTimeZone)))

    // Cross-Beijing-midnight US half-day: 2026-11-27 12:59 EST == 2026-11-28 01:59 CST (Saturday in Beijing, Friday in NY).
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 28, 1, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 11, 28, 2, 0, timeZone: beijingTimeZone)))

    // Cross-Beijing-midnight before US holiday: 2026-07-02 15:59 EDT == 2026-07-03 03:59 CST
    // (Beijing date is already Jul 3 Independence Day observed, while NY local date is still regular full-day Jul 2).
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 7, 3, 3, 59, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 7, 3, 4, 0, timeZone: beijingTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2026, 7, 3, 22, 0, timeZone: beijingTimeZone)))
}

@Test func preferredMarketRespectsHolidaysHalfDaysPriorityAndFallback() throws {
    let bothStocks = [try WatchStock(market: .us, code: "AAPL"), try WatchStock(market: .hk, code: "00700")]
    let usOnly = [try WatchStock(market: .us, code: "AAPL")]
    let hkOnly = [try WatchStock(market: .hk, code: "00700")]

    // 1. 2026-12-25 Christmas: both HK & US closed -> falls back to caller's 08:00..20:00 schedule instead of false open override.
    let hkChristmasMorning = zonedDate(2026, 12, 25, 10, 30, timeZone: hkTimeZone) // 2026-12-24 21:30 EST
    #expect(DefaultMarketSelector.preferredMarket(at: hkChristmasMorning, stocks: bothStocks, timeZone: beijingTimeZone) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: hkChristmasMorning, stocks: bothStocks, timeZone: usTimeZone) == .us)

    let usChristmasMorning = zonedDate(2026, 12, 25, 10, 30, timeZone: usTimeZone) // 2026-12-25 23:30 CST
    #expect(DefaultMarketSelector.preferredMarket(at: usChristmasMorning, stocks: bothStocks, timeZone: beijingTimeZone) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: usChristmasMorning, stocks: bothStocks, timeZone: usTimeZone) == .hk)

    // 2. 2026-12-31 13:30 HKT (HK half-day afternoon closed, 00:30 EST): no false HK open pull in NY evening slot.
    let hkNewYearsEveAfternoon = zonedDate(2026, 12, 31, 13, 30, timeZone: hkTimeZone)
    #expect(DefaultMarketSelector.preferredMarket(at: hkNewYearsEveAfternoon, stocks: bothStocks, timeZone: beijingTimeZone) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: hkNewYearsEveAfternoon, stocks: bothStocks, timeZone: usTimeZone) == .us)

    // 3. 2027-01-01 New Year's Day (both closed): no false US open pull in NY daytime slot.
    let usNewYearMorning = zonedDate(2027, 1, 1, 10, 30, timeZone: usTimeZone)
    #expect(DefaultMarketSelector.preferredMarket(at: usNewYearMorning, stocks: bothStocks, timeZone: beijingTimeZone) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: usNewYearMorning, stocks: bothStocks, timeZone: usTimeZone) == .hk)

    // 4. 2027-11-26 14:00 EST (US Day after Thanksgiving half-day afternoon closed): no false US open pull in NY daytime slot.
    let usThanksgivingFridayAfternoon = zonedDate(2027, 11, 26, 14, 0, timeZone: usTimeZone)
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayAfternoon, stocks: bothStocks, timeZone: beijingTimeZone) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayAfternoon, stocks: bothStocks, timeZone: usTimeZone) == .hk)

    // Contrast: during genuine open morning on 2027-11-26 12:30 EST, US open session overrides NY daytime fallback.
    let usThanksgivingFridayOpen = zonedDate(2027, 11, 26, 12, 30, timeZone: usTimeZone)
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayOpen, stocks: bothStocks, timeZone: usTimeZone) == .us)

    // Priority: single-market watchlist protection > explicit live openMarkets > static calendar > 08:00..20:00 fallback.
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayOpen, openMarkets: [.hk], stocks: usOnly, timeZone: beijingTimeZone) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: hkChristmasMorning, openMarkets: [.us], stocks: hkOnly, timeZone: beijingTimeZone) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: hkChristmasMorning, openMarkets: [.us], stocks: bothStocks, timeZone: beijingTimeZone) == .us)

    // Explicit empty openMarkets ([], meaning OpenD confirmed both markets closed) bypasses static open session and falls back to time window.
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayOpen, openMarkets: [], stocks: bothStocks, timeZone: usTimeZone) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: usThanksgivingFridayOpen, openMarkets: nil, stocks: bothStocks, timeZone: usTimeZone) == .us)

    // Uncovered future year (2028): weekdays fall back to regular session hours, weekends remain closed.
    #expect(DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(2028, 12, 25, 10, 30, timeZone: hkTimeZone)))
    #expect(DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2028, 12, 25, 10, 30, timeZone: usTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.hk, at: zonedDate(2028, 12, 23, 10, 30, timeZone: hkTimeZone)))
    #expect(!DefaultMarketSelector.isRegularSessionOpen(.us, at: zonedDate(2028, 12, 23, 10, 30, timeZone: usTimeZone)))
}
