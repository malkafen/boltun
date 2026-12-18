import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct PostReminderViewTests {
    @Test func presetsUseElapsedTimeAndTomorrowUsesTheAccountTimeZoneAcrossDST() throws {
        let workspace = Fixture.workspace()
        workspace.session.me?.timezone = ["useAutomaticTimezone": "false", "manualTimezone": "America/New_York"]
        let calendar = workspace.reminderCalendar
        let start = try #require(ISO8601DateFormatter().date(from: "2026-03-08T04:30:15Z"))
        #expect(ReminderPreset.halfHour.date(from: start, calendar: calendar) == start.addingTimeInterval(1800))
        #expect(ReminderPreset.oneHour.date(from: start, calendar: calendar) == start.addingTimeInterval(3600))
        #expect(ReminderPreset.twoHours.date(from: start, calendar: calendar) == start.addingTimeInterval(7200))
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-03-08T13:00:00Z"))
        #expect(ReminderPreset.tomorrow.date(from: start, calendar: calendar) == expected)
        workspace.session.me?.timezone = ["useAutomaticTimezone": "true", "automaticTimezone": "Invalid/Zone"]
        #expect(workspace.reminderCalendar.timeZone == workspace.calendar.timeZone)
    }

    @Test func pickerAndMessageAction() async throws {
        let transport = Fixture.transport()
        let path = "users/me/posts/r1/reminder"
        transport.on("POST", path, json: #"{"status":"OK"}"#)
        let workspace = Fixture.workspace(transport: transport)
        workspace.session.now = workspace.now
        let post = try #require(workspace.session.posts["r1"])
        let context = workspace.timelineContext(lastViewedAt: 0, showReplyContext: true)
        let model = TimelineBuilder.row(for: post, previous: nil, continuation: false, context: context)
        let row = MessageRow(model: model, workspace: workspace, inThread: true)
        let picker = PostReminderPicker(workspace: workspace, onConfirm: row.scheduleReminder)
        let image = await MainSnapshot.render(picker, size: CGSize(width: 430, height: 200))
        #expect(MainSnapshot.distinctColors(image, samples: 80) > 8)
        let selected = workspace.now().addingTimeInterval(4500)
        picker.onConfirm(selected)
        #expect(await eventually { transport.requests("POST", path).count == 1 })
        let request = try #require(transport.requests("POST", path).first)
        #expect(body(request)["target_time"] as? Int64 == Int64(selected.timeIntervalSince1970))
    }
}
