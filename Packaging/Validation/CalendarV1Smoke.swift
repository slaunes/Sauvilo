import EventKit
import Foundation

@main
struct CalendarV1Smoke {
    static func main() throws {
        let paris = TimeZone(identifier: "Europe/Paris")!
        NSTimeZone.default = paris
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        let store = EKEventStore()
        let master = EKEvent(eventStore: store)
        master.title = "Réunion, budget; Paris"
        master.startDate = date(3, 22, 9)
        master.endDate = date(3, 22, 10)
        master.timeZone = paris
        master.addAlarm(EKAlarm(relativeOffset: -900))
        let rules = try AppleSources.calendarRecurrenceLines("FREQ=WEEKLY;INTERVAL=1;BYDAY=SU;COUNT=6")
        precondition(rules == ["RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=SU;COUNT=6"])
        let series = try AppleSources.calendarEventLines(master, calendarIdentifier: "cal", instanceKey: "master",
            defaultTimeZone: paris, originalUID: "series@sauvilo.test", recurrenceLines: rules,
            excludedDates: [date(4, 5, 9), date(4, 5, 9)], sequence: 4, preserveTimeZone: true)
        precondition(series.contains("UID:series@sauvilo.test"))
        precondition(series.contains("DTSTART;TZID=\"Europe/Paris\":20260322T090000"))
        precondition(series.contains("RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=SU;COUNT=6"))
        precondition(series.filter { $0.hasPrefix("EXDATE") } == ["EXDATE;TZID=\"Europe/Paris\":20260405T090000"])
        precondition(series.contains("SEQUENCE:4"))
        precondition(!series.contains("X-SAUVILO-EXPANDED-OCCURRENCE:TRUE"))
        let exception = EKEvent(eventStore: store)
        exception.title = "Réunion décalée"
        exception.startDate = date(4, 12, 11)
        exception.endDate = date(4, 12, 12)
        exception.timeZone = paris
        let detached = try AppleSources.calendarEventLines(exception, calendarIdentifier: "cal", instanceKey: "exception",
            defaultTimeZone: paris, originalUID: "series@sauvilo.test", recurrenceID: date(4, 12, 9), preserveTimeZone: true)
        precondition(detached.contains("RECURRENCE-ID;TZID=\"Europe/Paris\":20260412T090000"))
        precondition(detached.contains("DTSTART;TZID=\"Europe/Paris\":20260412T110000"))
        let allDay = EKEvent(eventStore: store)
        allDay.title = "Journée"
        allDay.startDate = date(3, 29)
        allDay.endDate = date(3, 30)
        allDay.isAllDay = true
        let civil = try AppleSources.calendarEventLines(allDay, calendarIdentifier: "cal", instanceKey: "day",
            defaultTimeZone: paris, originalUID: "day@sauvilo.test", recurrenceLines: ["RRULE:FREQ=YEARLY"],
            excludedDates: [date(3, 29)], recurrenceID: date(3, 29), preserveTimeZone: true)
        precondition(civil.contains("RECURRENCE-ID;VALUE=DATE:20260329"))
        precondition(civil.contains("EXDATE;VALUE=DATE:20260329"))
        let extended = try AppleSources.calendarRecurrenceLines("RRULE:FREQ=MONTHLY;BYDAY=1MO;BYSETPOS=1\r\nRDATE;VALUE=DATE:20260101")
        precondition(extended.count == 2)
        var rejected = false
        do { _ = try AppleSources.calendarRecurrenceLines("RRULE:FREQ=DAILY\r\nEND:VEVENT\r\nBEGIN:VEVENT") }
        catch { rejected = true }
        precondition(rejected)
        let zones = AppleSources.calendarTimeZoneLines(paris)
        precondition(zones.first == "BEGIN:VTIMEZONE" && zones.last == "END:VTIMEZONE")
        precondition(zones.contains("TZID:Europe/Paris"))
        precondition(zones.contains("DTSTART:20260329T020000"))
        precondition(zones.contains("DTSTART:20261025T030000"))
        let fixture = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sauvilo//V1 Fixture//EN"] + zones + series + detached + civil + ["END:VCALENDAR"]
        let rendered = fixture.map(AppleSources.foldCalendarLine).joined(separator: "\r\n") + "\r\n"
        precondition(rendered.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        try Data(rendered.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        // Compiles only. Does not execute the script, open accounts, fetch events, or request Automation consent.
        var compileError: NSDictionary?
        let script = NSAppleScript(source: AppleSources.calendarAutomationScript(calendarIDs: ["fixture-\"\\id"]))!
        precondition(script.compileAndReturnError(&compileError), "AppleScript compile failed: \(compileError ?? [:])")
        print("PASS: recurring masters, original UID, EXDATE de-duplication, detached RECURRENCE-ID, all-day DST, alarms, injection rejection, VTIMEZONE DST transitions, UTF-8 folding, Calendar automation compile-only")
    }
}
