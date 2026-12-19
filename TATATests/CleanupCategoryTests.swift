import Foundation
import Photos
import Testing
@testable import TATA

struct CleanupCategoryTests {
    @Test func sizesIncludeThreshold() {
        #expect(CleanupCategory.largePhotos.includesSize(10_000_000))
        #expect(!CleanupCategory.largePhotos.includesSize(9_999_999))
        #expect(CleanupCategory.largeVideos.includesSize(100_000_000))
        #expect(!CleanupCategory.largeVideos.includesSize(99_999_999))
    }

    @Test func shortRecordingMatchesBothCategories() {
        for duration in [0.0, 0.1, 5, 5.01] {
            let groups = CleanupCategory.groups(type: .video, subtypes: .videoScreenRecording,
                                                duration: duration, created: nil, cutoff: .now, isBurst: false)
            #expect(groups.contains(.recordings))
            #expect(groups.contains(.shortVideos) == (duration > 0 && duration <= 5))
            #expect(!groups.contains(.largePhotos))
        }
    }

    @Test func oldScreenshotsUseLocalCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Taipei"))
        let now = try Date("2026-12-20T12:00:00Z", strategy: .iso8601)
        let cutoff = CleanupCategory.screenshotCutoff(now: now, calendar: calendar)
        for days in [89, 90, 91] {
            let created = calendar.date(byAdding: .day, value: -days, to: now)
            let groups = CleanupCategory.groups(type: .image, subtypes: .photoScreenshot, duration: 0,
                                                created: created, cutoff: cutoff, isBurst: false)
            #expect(groups.contains(.screenshots))
            #expect(groups.contains(.oldScreenshots) == (days >= 90))
        }
        let burst = CleanupCategory.groups(type: .image, subtypes: [], duration: 0,
                                           created: .distantPast, cutoff: cutoff, isBurst: true)
        #expect(burst.contains(.bursts))
        #expect(!burst.contains(.oldScreenshots))
    }
}
