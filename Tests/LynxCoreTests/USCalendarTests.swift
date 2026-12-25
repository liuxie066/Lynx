import Testing
@testable import LynxCore

@Test func usCalendar2027MatchesReviewedOMDatasetBoundariesAndHolidays() {
    let schedule = USCalendar.schedule2027()
    #expect(USCalendar.dataset == "NYSE_2027_TRADESTATION_20261109_v1")
    #expect(USCalendar.source == "https://www.nyse.com/trade/hours-calendars")
    #expect(USCalendar.applicabilitySource == "https://www.tradestation.com/learn/market-hours/stock-market-holidays/")
    #expect(schedule.count == 251)
    for date in ["2027-01-01", "2027-01-18", "2027-02-15", "2027-03-26", "2027-05-31", "2027-06-18", "2027-07-05", "2027-09-06", "2027-11-25", "2027-12-24"] {
        #expect(schedule[date] == nil)
    }
    #expect(schedule["2027-11-26"] == 1)
    #expect(schedule.filter { $0.value == 1 }.count == 1)
    #expect(schedule["2027-12-31"] == 0)
    #expect(schedule["2027-01-02"] == nil)
    #expect(schedule["2027-01-03"] == nil)
    #expect(schedule["2026-12-31"] == nil)
    #expect(schedule["2028-01-03"] == nil)
    #expect(schedule.keys.allSatisfy { $0 >= "2027-01-01" && $0 <= "2027-12-31" })
}

@Test func usCalendarAgreementAcceptsPartialEvidenceAndBothHalfDayTypes() {
    let schedule = USCalendar.schedule2027()
    #expect(USCalendar.agrees(provider: [:], schedule: schedule))
    #expect(USCalendar.agrees(provider: ["2027-12-31": 0], schedule: schedule))
    #expect(USCalendar.agrees(provider: ["2027-11-26": 1], schedule: schedule))
    #expect(USCalendar.agrees(provider: ["2027-11-26": 2], schedule: schedule))
    #expect(USCalendar.agrees(provider: schedule, schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2027-01-01": 0], schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2027-11-26": 0], schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2027-12-31": 1], schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2027-12-31": 2], schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2027-11-26": 3], schedule: schedule))
    #expect(!USCalendar.agrees(provider: ["2028-01-03": 0], schedule: schedule))
}

@Test func usCalendarReturnedScheduleCannotMutateSharedTable() {
    var copy2026 = USCalendar.schedule2026()
    copy2026["2026-07-02"] = nil
    copy2026["2026-11-27"] = 0
    #expect(USCalendar.schedule2026()["2026-07-02"] == 0)
    #expect(USCalendar.schedule2026()["2026-11-27"] == 1)

    var copy = USCalendar.schedule2027()
    copy["2027-12-31"] = nil
    copy["2028-01-03"] = 0
    #expect(USCalendar.schedule2027()["2027-12-31"] == 0)
    #expect(USCalendar.schedule2027()["2028-01-03"] == nil)
}

@Test func usCalendar2026MatchesReviewedOMDatasetBoundariesAndYearLookup() {
    let schedule = USCalendar.schedule2026()
    #expect(USCalendar.dataset2026 == "NYSE_NASDAQ_2026_SCHEDULED_v1")
    #expect(USCalendar.source2026 == "https://www.nyse.com/trade/hours-calendars")
    #expect(schedule.count == 251)
    let holidays = [
        "2026-01-01", "2026-01-19", "2026-02-16", "2026-04-03", "2026-05-25",
        "2026-06-19", "2026-07-03", "2026-09-07", "2026-11-26", "2026-12-25"
    ]
    for date in holidays {
        #expect(schedule[date] == nil)
    }
    #expect(schedule["2026-11-27"] == 1)
    #expect(schedule["2026-12-24"] == 1)
    #expect(schedule.filter { $0.value == 1 }.count == 2)
    #expect(schedule["2026-07-02"] == 0)
    #expect(schedule["2026-07-04"] == nil)
    #expect(schedule["2026-07-05"] == nil)
    #expect(schedule["2025-12-31"] == nil)
    #expect(schedule["2027-01-04"] == nil)
    #expect(schedule.keys.allSatisfy { $0 >= "2026-01-01" && $0 <= "2026-12-31" })

    #expect(USCalendar.schedule(forYear: 2025) == nil)
    #expect(USCalendar.schedule(forYear: 2026) == schedule)
    #expect(USCalendar.schedule(forYear: 2027) == USCalendar.schedule2027())
    #expect(USCalendar.schedule(forYear: 2028) == nil)
}
