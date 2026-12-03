import EventKit
import Foundation

@main
struct CalendarSmoke {
    static func main() throws {
        let paris = TimeZone(identifier: "Europe/Paris")!
        NSTimeZone.default = paris
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        let store = EKEventStore()
        let floating = EKEvent(eventStore: store)
        floating.title = "Lunch; café, photos"
        floating.startDate = date(7, 12, 12)
        floating.endDate = date(7, 12, 13)
        floating.timeZone = nil
        floating.availability = .free
        floating.addAlarm(EKAlarm(relativeOffset: -900))
        let floatingLines = try AppleSources.calendarEventLines(floating, calendarIdentifier: "calendar", instanceKey: "lunch", defaultTimeZone: paris)
        precondition(floatingLines.contains("DTSTART:20260712T120000"))
        precondition(floatingLines.contains("DTEND:20260712T130000"))
        precondition(floatingLines.contains("SUMMARY:Lunch\\; café\\, photos"))
        if floating.availability == .free { precondition(floatingLines.contains("TRANSP:TRANSPARENT")) }
        precondition(floatingLines.contains("TRIGGER:-PT900S"))
        precondition(!floatingLines.contains(where: { $0.hasPrefix("DTSTART:") && $0.hasSuffix("Z") }))

        let zoned = EKEvent(eventStore: store)
        zoned.title = "Zoned appointment"
        zoned.startDate = date(7, 12, 12)
        zoned.endDate = date(7, 12, 13)
        zoned.timeZone = TimeZone(identifier: "America/New_York")
        let zonedLines = try AppleSources.calendarEventLines(zoned, calendarIdentifier: "calendar", instanceKey: "zoned", defaultTimeZone: paris)
        precondition(zonedLines.contains("DTSTART:20260712T100000Z"))
        precondition(zonedLines.contains("X-SAUVILO-ORIGINAL-TZID:America/New_York"))
        let recurring = EKEvent(eventStore: store)
        recurring.title = "Weekly"
        recurring.startDate = date(7, 12, 12)
        recurring.endDate = date(7, 12, 13)
        recurring.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
        let recurrenceLines = try AppleSources.calendarEventLines(recurring, calendarIdentifier: "calendar", instanceKey: "series:1", defaultTimeZone: paris)
        precondition(recurrenceLines.contains("X-SAUVILO-EXPANDED-OCCURRENCE:TRUE"))
        precondition(!recurrenceLines.contains(where: { $0.hasPrefix("RRULE:") }))

        let allDay = EKEvent(eventStore: store)
        allDay.title = "DST day"
        allDay.isAllDay = true
        allDay.timeZone = nil
        allDay.startDate = date(3, 29)
        allDay.endDate = date(3, 30)
        let allDayLines = try AppleSources.calendarEventLines(allDay, calendarIdentifier: "calendar", instanceKey: "all-day", defaultTimeZone: paris)
        precondition(allDayLines.contains("DTSTART;VALUE=DATE:20260329"))
        precondition(allDayLines.contains("DTEND;VALUE=DATE:20260330"))

        let text = "alpha\\beta\r\ncafé, photo; \u{0}\u{01}end"
        precondition(AppleSources.calendarText(text) == "alpha\\\\beta\\ncafé\\, photo\\; end")
        let long = "DESCRIPTION:" + String(repeating: "é📷e\u{301}", count: 80)
        let folded = AppleSources.foldCalendarLine(long)
        precondition(folded.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        precondition(folded.replacingOccurrences(of: "\r\n ", with: "") == long)
        let fixture = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sauvilo//Audit//EN"] +
            floatingLines + zonedLines + allDayLines + recurrenceLines + ["END:VCALENDAR"]
        let serialized = fixture.map(AppleSources.foldCalendarLine).joined(separator: "\r\n") + "\r\n"
        try Data(serialized.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        let firstUID = floatingLines.first(where: { $0.hasPrefix("UID:") })
        let repeated = try AppleSources.calendarEventLines(floating, calendarIdentifier: "calendar", instanceKey: "lunch", defaultTimeZone: paris)
        precondition(firstUID == repeated.first(where: { $0.hasPrefix("UID:") }))
        zoned.endDate = zoned.startDate.addingTimeInterval(-1)
        var rejected = false
        do { _ = try AppleSources.calendarEventLines(zoned, calendarIdentifier: "calendar", instanceKey: "invalid", defaultTimeZone: paris) }
        catch { rejected = true }
        precondition(rejected)
        print("PASS: floating clock time, UTC instants, all-day DST dates, relative display alarms, recurrence disclosure, stable UID, escaping and UTF-8 folding")
    }
}
