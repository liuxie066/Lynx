import Foundation
import Testing
@testable import LynxCore

private func fxDate(_ timestamp: String) throws -> Date {
    try #require(MarketDate.formatter(.hk, format: "yyyyMMddHHmmss").date(from: timestamp))
}

private func fxPayload(timestamp: String, usd: String = "7.2", hkd: String = "0.92") -> String {
    "v_whUSDCNY=\"x~x~USDCNY~\(usd)~x~\(timestamp)\";\nv_whHKDCNY=\"x~x~HKDCNY~\(hkd)~x~\(timestamp)\";"
}

@Test func year2026RegressionPreserved() throws {
    // Ordinary 2026 session
    #expect(ExchangeRates.usable(try fxDate("20261124150000"), at: try fxDate("20261124160000")))
    // Weekend carry: Fri 2026-11-20 -> Mon 2026-11-23 pre-open vs open
    #expect(ExchangeRates.usable(try fxDate("20261120160000"), at: try fxDate("20261123092959")))
    #expect(!ExchangeRates.usable(try fxDate("20261120160000"), at: try fxDate("20261123093000")))
    // 2026 National Day holiday carry (10-01..10-07)
    #expect(ExchangeRates.usable(try fxDate("20260930160000"), at: try fxDate("20261005120000")))
    #expect(ExchangeRates.usable(try fxDate("20260930160000"), at: try fxDate("20261008092959")))
    #expect(!ExchangeRates.usable(try fxDate("20260930160000"), at: try fxDate("20261008093000")))
    // 2026 statutory make-up weekend (2026-10-10 Sat) stays closed for CFETS
    #expect(ExchangeRates.usable(try fxDate("20261009160000"), at: try fxDate("20261010150000")))
    #expect(!ExchangeRates.usable(try fxDate("20261010150000"), at: try fxDate("20261010150000")))
    // 2025 -> 2026 cross-year quotes remain fail-closed
    #expect(!ExchangeRates.usable(try fxDate("20251231160000"), at: try fxDate("20260101023000")))
    #expect(!ExchangeRates.usable(try fxDate("20251231160000"), at: try fxDate("20260101100000")))
    // NB-3: 2026-01-01 02:30 belongs to 2025-12-31 night session -> fail-closed
    #expect(!ExchangeRates.usable(try fxDate("20260101023000"), at: try fxDate("20260101023000")))
    #expect(!ExchangeRates.usable(try fxDate("20260101023000"), at: try fxDate("20260101100000")))
}

@Test func crossYear2026To2027NewYearCarryAndRollover() throws {
    let dec31Quote = try fxDate("20261231160000")
    let jan01NightQuote = try fxDate("20270101023000")

    // Active 2026-12-31 session (including post-17:30 and cross-year night session)
    #expect(ExchangeRates.usable(dec31Quote, at: try fxDate("20261231173000")))
    #expect(ExchangeRates.usable(dec31Quote, at: try fxDate("20270101023000")))
    #expect(ExchangeRates.usable(jan01NightQuote, at: try fxDate("20270101025959")))

    // After 03:00 close, carried across 2027-01-01..01-03 New Year holiday until 2027-01-04 09:29:59
    for nowText in ["20270101030000", "20270101100000", "20270103230000", "20270104092959"] {
        let now = try fxDate(nowText)
        #expect(ExchangeRates.usable(dec31Quote, at: now), "dec31 quote at \(nowText)")
        #expect(ExchangeRates.usable(jan01NightQuote, at: now), "jan01 night quote at \(nowText)")
    }

    // Parse verifies both USDCNY and HKDCNY during cross-year holiday carry
    let carriedRates = ExchangeRates.parse(fxPayload(timestamp: "20261231160000"), now: try fxDate("20270101100000"))
    #expect(carriedRates == [.us: 7.2, .hk: 0.92])

    // Once 2027-01-04 09:30:00 opens, prior-year session quotes become stale
    #expect(!ExchangeRates.usable(dec31Quote, at: try fxDate("20270104093000")))
    #expect(!ExchangeRates.usable(jan01NightQuote, at: try fxDate("20270104093000")))
    #expect(ExchangeRates.parse(fxPayload(timestamp: "20261231160000"), now: try fxDate("20270104093000")).isEmpty)

    // NB-3: exact right-open boundary of 2026-12-31 night session (2027-01-01 03:00:00) is rejected
    #expect(!ExchangeRates.usable(try fxDate("20270101030000"), at: try fxDate("20270101100000")))

    // Fresh 2027-01-04 session quotes are accepted via usable and parse
    #expect(ExchangeRates.usable(try fxDate("20270104093000"), at: try fxDate("20270104160000")))
    #expect(ExchangeRates.usable(try fxDate("20270104150000"), at: try fxDate("20270104160000")))
    let firstDayRates = ExchangeRates.parse(fxPayload(timestamp: "20270104150000"), now: try fxDate("20270104160000"))
    #expect(firstDayRates == [.us: 7.2, .hk: 0.92])
}

@Test func year2027AllSevenHolidaysCarryAndRejectHolidayStampedQuotes() throws {
    let holidays: [(name: String, preHolidayQuote: String, holidayDays: [String], resumeDay: String)] = [
        ("元旦", "20261231160000", ["20270101", "20270102", "20270103"], "20270104"),
        // 春节 02-05..02-13 连同 02-14 调休周日一起休市，02-15 开市
        ("春节", "20270204160000", ["20270205", "20270208", "20270212", "20270213", "20270214"], "20270215"),
        ("清明节", "20270402160000", ["20270403", "20270404", "20270405"], "20270406"),
        ("劳动节", "20270430160000", ["20270501", "20270503", "20270505"], "20270506"),
        ("端午节", "20270608160000", ["20270609"], "20270610"),
        ("中秋节", "20270914160000", ["20270915"], "20270916"),
        ("国庆节", "20270930160000", ["20271001", "20271004", "20271007"], "20271008"),
    ]

    for holiday in holidays {
        let preQuote = try fxDate(holiday.preHolidayQuote)
        for day in holiday.holidayDays {
            let midday = try fxDate("\(day)150000")
            #expect(ExchangeRates.usable(preQuote, at: midday), "\(holiday.name) carry on \(day)")
            #expect(!ExchangeRates.usable(midday, at: midday), "\(holiday.name) reject holiday-stamped quote on \(day)")
        }
        #expect(ExchangeRates.usable(preQuote, at: try fxDate("\(holiday.resumeDay)092959")), "\(holiday.name) pre-open carry")
        #expect(!ExchangeRates.usable(preQuote, at: try fxDate("\(holiday.resumeDay)093000")), "\(holiday.name) rollover at open")
        #expect(ExchangeRates.usable(try fxDate("\(holiday.resumeDay)093000"), at: try fxDate("\(holiday.resumeDay)160000")), "\(holiday.name) resume fresh quote")
    }
}

@Test func year2027MakeUpWorkdayWeekendsRemainClosed() throws {
    // All 5 statutory make-up workday weekends in 国办发明电〔2026〕10号 stay closed for CFETS FX
    let makeUpWeekends: [(lastTradingQuote: String, makeUpDay: String, nextMonday: String)] = [
        ("20270129160000", "20270131", "20270201"), // 春节前调休周日
        ("20270204160000", "20270214", "20270215"), // 春节后调休周日
        ("20270507160000", "20270508", "20270510"), // 劳动节后调休周六
        ("20270924160000", "20270926", "20270927"), // 国庆节前调休周日
        ("20271008160000", "20271009", "20271011"), // 国庆节后调休周六
    ]

    for item in makeUpWeekends {
        let lastQuote = try fxDate(item.lastTradingQuote)
        let makeUpMidday = try fxDate("\(item.makeUpDay)150000")
        #expect(ExchangeRates.usable(lastQuote, at: makeUpMidday), "carry on make-up weekend \(item.makeUpDay)")
        #expect(!ExchangeRates.usable(makeUpMidday, at: makeUpMidday), "reject quote stamped on make-up weekend \(item.makeUpDay)")
        #expect(ExchangeRates.usable(lastQuote, at: try fxDate("\(item.nextMonday)092959")), "carry until next Monday pre-open \(item.nextMonday)")
        #expect(!ExchangeRates.usable(lastQuote, at: try fxDate("\(item.nextMonday)093000")), "expire at next Monday open \(item.nextMonday)")
    }
}

@Test func unsupportedYearsFailClosed() throws {
    // 2025- fails closed
    #expect(!ExchangeRates.usable(try fxDate("20251231160000"), at: try fxDate("20251231170000")))
    #expect(ExchangeRates.parse(fxPayload(timestamp: "20251231160000"), now: try fxDate("20251231170000")).isEmpty)

    // 2027-12-31 (Fri) is still valid inside 2027
    let dec31Of2027 = try fxDate("20271231160000")
    #expect(ExchangeRates.usable(dec31Of2027, at: try fxDate("20271231235959")))

    // 2027-12-31 -> 2028-01-01 fails closed immediately at midnight and beyond
    for nowText in ["20280101000000", "20280101023000", "20280101100000"] {
        let now = try fxDate(nowText)
        #expect(!ExchangeRates.usable(dec31Of2027, at: now), "2027 quote at \(nowText)")
        #expect(ExchangeRates.parse(fxPayload(timestamp: "20271231160000"), now: now).isEmpty)
    }

    // 2028+ own quotes fail closed via both usable and parse
    #expect(!ExchangeRates.usable(try fxDate("20280101100000"), at: try fxDate("20280101100000")))
    #expect(!ExchangeRates.usable(try fxDate("20280103150000"), at: try fxDate("20280103160000")))
    #expect(ExchangeRates.parse(fxPayload(timestamp: "20280103150000"), now: try fxDate("20280103160000")).isEmpty)

    // NB-2 / NB-3: 5-digit far-future year whose string prefix starts with "2026" still fails closed
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
    let farFutureQuoted = try #require(calendar.date(from: DateComponents(year: 20260, month: 1, day: 5, hour: 15, minute: 0, second: 0)))
    let farFutureNow = try #require(calendar.date(from: DateComponents(year: 20260, month: 1, day: 5, hour: 16, minute: 0, second: 0)))
    #expect(!ExchangeRates.usable(farFutureQuoted, at: farFutureNow))
}

@Test func invalidFuturePostSessionAndStaleQuotesRejected() throws {
    // Future quote (quoted > now)
    #expect(!ExchangeRates.usable(try fxDate("20270104160001"), at: try fxDate("20270104160000")))

    // Half-open session boundary [09:30, next day 03:00)
    #expect(ExchangeRates.usable(try fxDate("20270105025959"), at: try fxDate("20270105080000")))
    #expect(!ExchangeRates.usable(try fxDate("20270105030000"), at: try fxDate("20270105080000")))

    // Ordinary overnight gap without full closure: valid up to 09:29:59 (< 24h), invalid at 09:30:00
    #expect(ExchangeRates.usable(try fxDate("20270104093000"), at: try fxDate("20270105092959")))
    #expect(!ExchangeRates.usable(try fxDate("20270104093000"), at: try fxDate("20270105093000")))

    // Stale quote across trading sessions (> 24h)
    #expect(!ExchangeRates.usable(try fxDate("20270104150000"), at: try fxDate("20270106160000")))

    // Malformed rate or wrong pair rejected by parse even on a valid 2027 session
    let now2027 = try fxDate("20270104160000")
    #expect(ExchangeRates.parse("v_whUSDCNY=\"x~x~USDCNY~0~x~20270104150000\";", now: now2027).isEmpty)
    #expect(ExchangeRates.parse("v_whUSDCNY=\"x~x~USDCNY~nan~x~20270104150000\";", now: now2027).isEmpty)
    #expect(ExchangeRates.parse("v_whUSDCNY=\"x~x~EURCNY~7.2~x~20270104150000\";", now: now2027).isEmpty)
}
