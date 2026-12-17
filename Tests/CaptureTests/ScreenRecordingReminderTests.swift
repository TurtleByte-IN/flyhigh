import Foundation
import Testing

@testable import Capture

@Suite struct ScreenRecordingReminderTests {
    private let app = "/Applications/FlyHigh.app"
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test func dueWhenFlyHighNeverTookATrialPicture() {
        #expect(ScreenRecordingReminder().isDue(at: start, app: app))
    }

    @Test func quietForThirtyDaysAfterMacOSAsked() {
        var reminder = ScreenRecordingReminder()
        reminder.asked(at: start, app: app)
        #expect(!reminder.isDue(at: start + 29 * day, app: app))
        #expect(reminder.isDue(at: start + 30 * day, app: app))
    }

    @Test func aQuietTrialPictureHoldsForADayWhenTheDateIsUnknown() {
        var reminder = ScreenRecordingReminder()
        reminder.checked(at: start, app: app)
        #expect(!reminder.isDue(at: start + day - 1, app: app))
        #expect(reminder.isDue(at: start + day, app: app))
    }

    @Test func aQuietTrialPictureBeforeTheDateFellDueDoesNotCountAfterIt() {
        var reminder = ScreenRecordingReminder()
        reminder.asked(at: start, app: app)
        reminder.checked(at: start + 29 * day + day / 2, app: app)
        // Due on day 30 although the last quiet picture is less than a day old.
        #expect(reminder.isDue(at: start + 30 * day, app: app))
        reminder.checked(at: start + 30 * day, app: app)
        #expect(!reminder.isDue(at: start + 30 * day + day / 2, app: app))
    }

    @Test func theAppAtAnotherPlaceIsAnotherRecord() {
        var reminder = ScreenRecordingReminder()
        reminder.asked(at: start, app: app)
        #expect(reminder.isDue(at: start + day, app: "/Users/someone/Downloads/FlyHigh.app"))
        reminder.checked(at: start + day, app: "/Users/someone/Downloads/FlyHigh.app")
        #expect(reminder.askedAt == nil)
    }

    @Test func survivesBeingSavedAndReadBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "ScreenRecordingReminderTests-\(UUID())"))
        var reminder = ScreenRecordingReminder()
        reminder.asked(at: start, app: app)
        reminder.save(to: defaults)
        #expect(ScreenRecordingReminder(defaults: defaults) == reminder)
    }
}
