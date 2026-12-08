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
    var copy = USCalendar.schedule2027()
    copy["2027-12-31"] = nil
    copy["2028-01-03"] = 0
    #expect(USCalendar.schedule2027()["2027-12-31"] == 0)
    #expect(USCalendar.schedule2027()["2028-01-03"] == nil)
}
