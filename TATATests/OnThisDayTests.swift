import Foundation
import Testing
@testable import TATA

struct OnThisDayTests {
    private func date(_ string: String) throws -> Date {
        try Date(string, strategy: .iso8601)
    }

    @Test func matchesOnlyEarlierYearsWithTheSameMonthAndDay() throws {
        let day = OnThisDay(now: try date("2026-12-20T09:00:00Z"), timeZone: .gmt)
        #expect(try day.matches(date("2025-12-20T23:59:59Z")))
        #expect(try day.matches(date("2010-12-20T00:00:00Z")))
        #expect(try !day.matches(date("2026-12-20T00:00:00Z")))
        #expect(try !day.matches(date("2027-12-20T00:00:00Z")))
        #expect(try !day.matches(date("2025-11-20T09:00:00Z")))
        #expect(try !day.matches(date("2025-12-19T09:00:00Z")))
        #expect(!day.matches(nil))
    }

    @Test func usesLocalDayAcrossMidnightAndNewYear() throws {
        let taipei = try #require(TimeZone(identifier: "Asia/Taipei"))
        let now = try date("2026-12-31T16:00:00Z")
        let day = OnThisDay(now: now, timeZone: taipei)
        let photo = try date("2025-01-01T01:00:00Z")
        #expect(day.matches(photo))
        #expect(!OnThisDay(now: now, timeZone: .gmt).matches(photo))
        #expect(!OnThisDay(now: now.addingTimeInterval(-1), timeZone: taipei).matches(photo))
        #expect(day == OnThisDay(now: now.addingTimeInterval(3600), timeZone: taipei))
    }

    @Test func leapDayRequiresAnExactMatch() throws {
        let day = OnThisDay(now: try date("2024-02-29T12:00:00Z"), timeZone: .gmt)
        #expect(try day.matches(date("2020-02-29T01:00:00Z")))
        #expect(try !day.matches(date("2023-02-28T01:00:00Z")))
        #expect(try !day.matches(date("2023-03-01T01:00:00Z")))
    }
}
