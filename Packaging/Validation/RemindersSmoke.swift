import CoreLocation
import EventKit
import Foundation

/// Unsaved in-memory objects only. Never requests permission, fetches personal data, or calls save/commit.
@main
struct RemindersSmoke {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Sauvilo-Reminders-Fixture-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let output = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : root.appendingPathComponent("reminders.ics")
        let paris = TimeZone(identifier: "Europe/Paris")!
        NSTimeZone.default = paris
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        func components(_ month: Int, _ day: Int, _ hour: Int? = nil, zone: TimeZone? = nil) -> DateComponents {
            var value = DateComponents()
            value.calendar = calendar
            value.timeZone = zone
            value.year = 2026; value.month = month; value.day = day
            value.hour = hour
            if hour != nil { value.minute = 0; value.second = 0 }
            return value
        }
        func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
        }
        let store = EKEventStore()
        let reminder = EKReminder(eventStore: store)
        reminder.title = "Préparer; budget, café 📷"
        reminder.notes = "Ligne 1\r\nBEGIN:VTODO\r\nUID:injection\\test"
        reminder.url = URL(string: "https://example.com/task?week=1")
        reminder.priority = 1
        reminder.startDateComponents = components(3, 22, 9, zone: paris)
        reminder.dueDateComponents = components(3, 22, 10, zone: paris)
        reminder.completionDate = date(4, 12, 12)
        reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 6)))
        reminder.addAlarm(EKAlarm(relativeOffset: -900))
        let id = UUID(uuidString: "3441DBB7-6465-42E6-9497-DBA584110231")!
        let serialized = RemindersSources.calendarLines(reminder, id: id, defaultTimeZone: paris)
        precondition(serialized.issues.isEmpty, "ICS projection unexpectedly lost values: \(serialized.issues)")
        precondition(serialized.lines.contains("DTSTART;TZID=\"Europe/Paris\":20260322T090000"))
        precondition(serialized.lines.contains("DUE;TZID=\"Europe/Paris\":20260322T100000"))
        precondition(serialized.lines.contains("STATUS:COMPLETED"))
        precondition(serialized.lines.contains("COMPLETED:20260412T100000Z"))
        precondition(serialized.lines.contains("PRIORITY:1"))
        precondition(serialized.lines.contains { $0.hasPrefix("RRULE:FREQ=WEEKLY;INTERVAL=1;") && $0.contains("COUNT=6") })
        precondition(serialized.lines.contains("TRIGGER:-PT900S"))
        precondition(!serialized.lines.contains("UID:injection\\test"))
        precondition(serialized.lines.filter { $0 == "BEGIN:VTODO" }.count == 1)
        let raw = RemindersSources.record(reminder, id: id, listID: UUID(), accountID: "fixture-account")
        let rawData = try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])
        let decoded = try JSONSerialization.jsonObject(with: rawData) as! [String: Any]
        precondition(decoded["isCompleted"] as? Bool == true)
        precondition(decoded["priority"] as? Int == 1)
        precondition(decoded["hasNotes"] as? Bool == true && decoded["hasAlarms"] as? Bool == true)
        precondition(decoded["hasRecurrenceRules"] as? Bool == true)
        precondition(decoded["completionDateSecondsSince1970"] as? Double == reminder.completionDate?.timeIntervalSince1970)
        precondition(decoded["notes"] as? String == reminder.notes)
        let due = decoded["dueDateComponents"] as! [String: Any]
        precondition(due["timeZone"] as? String == "Europe/Paris" && due["hour"] as? Int == 10)
        precondition((decoded["recurrenceRules"] as! [[String: Any]]).first?["occurrenceCount"] as? Int == 6)

        let floating = EKReminder(eventStore: store)
        floating.title = "Floating local time"
        floating.startDateComponents = components(7, 12, 12)
        floating.dueDateComponents = components(7, 12, 13)
        floating.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .daily, interval: 1,
            end: EKRecurrenceEnd(end: date(7, 20, 12))))
        let floated = RemindersSources.calendarLines(floating, id: UUID(), defaultTimeZone: paris)
        precondition(floated.lines.contains("DTSTART:20260712T120000"))
        precondition(floated.lines.contains("DUE:20260712T130000"))
        precondition(floated.lines.contains { $0.hasPrefix("RRULE:FREQ=DAILY;INTERVAL=1;") && $0.contains("UNTIL=20260720T120000") }, "Floating UNTIL mismatch: \(floated.lines.filter { $0.hasPrefix("RRULE") })")
        precondition(!floated.lines.contains { $0.hasPrefix("DTSTART") && ($0.contains("TZID") || $0.hasSuffix("Z")) })

        let civil = EKReminder(eventStore: store)
        civil.title = "Journée de changement d’heure"
        civil.dueDateComponents = components(3, 29)
        civil.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil))
        let civilLines = RemindersSources.calendarLines(civil, id: UUID(), defaultTimeZone: paris)
        precondition(civilLines.issues.isEmpty)
        precondition(civilLines.lines.contains("DUE;VALUE=DATE:20260329"))
        precondition(civilLines.lines.contains("DTSTART;VALUE=DATE:20260329"))
        let civilRaw = RemindersSources.record(civil, id: UUID(), listID: UUID(), accountID: "fixture")
        if civil.startDateComponents == nil {
            precondition(civilLines.lines.contains("X-SAUVILO-DTSTART-FROM-DUE:TRUE"))
            precondition(civilRaw["startDateComponents"] is NSNull)
        } else {
            // EventKit may itself synthesize a start when setting a due-only recurring reminder.
            precondition(!civilLines.lines.contains("X-SAUVILO-DTSTART-FROM-DUE:TRUE"))
            precondition(civilRaw["startDateComponents"] is [String: Any])
        }

        let monthly = EKRecurrenceRule(recurrenceWith: .monthly, interval: 2,
            daysOfTheWeek: [EKRecurrenceDayOfWeek(.monday, weekNumber: 1)], daysOfTheMonth: nil,
            monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: [1],
            end: EKRecurrenceEnd(occurrenceCount: 12))
        let monthlyLine = try RemindersSources.recurrenceLine(monthly, reference: components(3, 2, 9, zone: paris))
        precondition(monthlyLine.contains("FREQ=MONTHLY") && monthlyLine.contains("BYDAY=1MO") && monthlyLine.contains("COUNT=12"))

        let geofence = EKAlarm(relativeOffset: 0)
        let place = EKStructuredLocation(title: "Paris fixture")
        place.geoLocation = CLLocation(latitude: 48.8566, longitude: 2.3522)
        place.radius = 150
        geofence.structuredLocation = place
        geofence.proximity = .enter
        civil.addAlarm(geofence)
        let geoRaw = RemindersSources.record(civil, id: UUID(), listID: UUID(), accountID: "fixture")
        let geoAlarms = geoRaw["alarms"] as! [[String: Any]]
        let location = geoAlarms.first?["structuredLocation"] as! [String: Any]
        precondition(location["radius"] as? Double == 150)
        precondition((location["coordinate"] as! [String: Any])["latitude"] as? Double == 48.8566)
        precondition(!RemindersSources.calendarLines(civil, id: UUID()).lines.contains("BEGIN:VALARM"), "Geofences must stay in JSON rather than become false time alarms")

        var invalid = components(2, 30, 10)
        var rejected = false
        do { _ = try RemindersSources.componentLine("DUE", value: invalid) } catch { rejected = true }
        precondition(rejected, "Invalid civil dates must not silently roll into another month")
        invalid.month = 3; invalid.day = 1; invalid.year = nil
        rejected = false
        do { _ = try RemindersSources.componentLine("DUE", value: invalid) } catch { rejected = true }
        precondition(rejected)
        let long = "DESCRIPTION:" + String(repeating: "été 📷 e\u{301};,", count: 90)
        let folded = AppleSources.foldCalendarLine(long)
        precondition(folded.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        // RFC unfolding is byte-based: Swift canonical String search can combine the continuation
        // space with a following accent and fail to match a literal CRLF+space sequence.
        let bytes = Array(folded.utf8)
        var unfolded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if index + 2 < bytes.count, bytes[index] == 13, bytes[index + 1] == 10, bytes[index + 2] == 32 { index += 3 }
            else { unfolded.append(bytes[index]); index += 1 }
        }
        precondition(Data(unfolded) == Data(long.utf8))
        let fixture = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sauvilo//Reminders Fixture//EN"] +
            AppleSources.calendarTimeZoneLines(paris) + serialized.lines + floated.lines + civilLines.lines + ["END:VCALENDAR"]
        try Data((fixture.map(AppleSources.foldCalendarLine).joined(separator: "\r\n") + "\r\n").utf8).write(to: output)

        let registry = root.appendingPathComponent("identity/Registry.json")
        let scope = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        let first = try PhotoIdentityStore.resolve([PhotoIdentityInput(localIdentifier: "task-a"), PhotoIdentityInput(localIdentifier: "task-b")], registryURL: registry, localScope: scope + "/items")
        let again = try PhotoIdentityStore.resolve([PhotoIdentityInput(localIdentifier: "task-a")], registryURL: registry, localScope: scope + "/items")
        precondition(first["task-a"]?.id == again["task-a"]?.id && first["task-a"]?.id != first["task-b"]?.id)
        let destination = root.appendingPathComponent("source")
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        let prepared = root.appendingPathComponent("ready")
        try files.createDirectory(at: prepared, withIntermediateDirectories: true)
        try Data("{\"format\":\"SauviloReminders\",\"schemaVersion\":1}".utf8).write(to: prepared.appendingPathComponent("Reminders.json"))
        try RemindersSources.publish(prepared, to: destination)
        precondition(files.fileExists(atPath: destination.appendingPathComponent("Reminders.json").path))
        let foreign = root.appendingPathComponent("foreign")
        try files.createDirectory(at: foreign, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: foreign.appendingPathComponent("user.txt"))
        rejected = false
        do { try RemindersSources.publish(destination, to: foreign) } catch { rejected = true }
        precondition(rejected && files.fileExists(atPath: foreign.appendingPathComponent("user.txt").path))
        print("PASS: Reminders JSON public metadata, completion, dates/timezones, recurring VTODO/DST, geofence preservation, alarm projection, Unicode/injection, UUID stability, atomic staging protection; no permissions/fetch/save")
    }
}
