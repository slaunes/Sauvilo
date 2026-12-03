import AppKit
import CryptoKit
import Darwin
@preconcurrency import EventKit
import Foundation

/// Read-only portable exports of reminders exposed by EventKit, including completed reminders.
/// Modern Reminders-only features are explicitly outside EventKit's public model; see the export README.
enum RemindersSources {
    private enum ExportError: LocalizedError {
        case permission, account, fetch, invalid(String), unowned
        var errorDescription: String? {
            let fr = SauviloLocale.french
            switch self {
            case .permission: return fr ? "Autorisez l’accès complet à Rappels dans Réglages Système > Confidentialité et sécurité > Rappels." : "Allow full Reminders access in System Settings > Privacy & Security > Reminders."
            case .account: return fr ? "Le compte Rappels est introuvable ou ambigu. Choisissez explicitement le compte à sauvegarder." : "The Reminders account is unavailable or ambiguous. Explicitly select the account to back up."
            case .fetch: return fr ? "EventKit n’a pas renvoyé les rappels. La sauvegarde ne sera pas considérée comme vide." : "EventKit did not return reminders. The backup will not be treated as empty."
            case .invalid(let value): return fr ? "Valeur Rappels non représentable dans l’ICS : \(value). Elle reste conservée dans le JSON." : "Reminders value cannot be represented in ICS: \(value). It remains preserved in JSON."
            case .unowned: return fr ? "Le dossier intermédiaire Rappels contient des données non reconnues." : "The Reminders staging folder contains unrecognized data."
            }
        }
    }

    static func availableAccounts() async throws -> [AppleAccountOption] {
        let store = EKEventStore()
        try await authorize(store)
        let calendars = store.calendars(for: .reminder)
        var sources: [String: EKSource] = [:]
        for list in calendars {
            guard let source = list.source else { throw ExportError.account }
            sources[source.sourceIdentifier] = source
        }
        return sources.values.map { AppleAccountOption(id: $0.sourceIdentifier, name: $0.title) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func stage(into folder: URL, icloudOnly: Bool, containerIDs: [String]?,
                      progress: @escaping (String) async throws -> Void) async throws -> [String] {
        let store = EKEventStore()
        try await authorize(store)
        let allLists = store.calendars(for: .reminder)
        var allSources: [String: EKSource] = [:]
        for list in allLists {
            guard let source = list.source else { throw ExportError.invalid("list account") }
            allSources[source.sourceIdentifier] = source
        }
        let accountIDs: Set<String>
        if let containerIDs, !containerIDs.isEmpty {
            accountIDs = Set(containerIDs)
            guard accountIDs.isSubset(of: Set(allSources.keys)) else { throw ExportError.account }
        } else if icloudOnly {
            let matches = allSources.values.filter {
                $0.sourceType == .calDAV && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("iCloud") == .orderedSame
            }
            guard matches.count == 1, let source = matches.first else { throw ExportError.account }
            accountIDs = [source.sourceIdentifier]
        } else { accountIDs = Set(allSources.keys) }
        let lists = allLists.filter { accountIDs.contains($0.source.sourceIdentifier) }
            .sorted { ($0.title, $0.calendarIdentifier) < ($1.title, $1.calendarIdentifier) }
        let files = FileManager.default
        let prepared = folder.deletingLastPathComponent().appendingPathComponent(".sauvilo-reminders-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: prepared.appendingPathComponent("Lists"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: prepared) }
        let registry = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvilo/RemindersIdentity/Registry.json")
        let localScope = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        let listIdentities = try PhotoIdentityStore.resolve(lists.map { PhotoIdentityInput(localIdentifier: $0.calendarIdentifier) },
            registryURL: registry, localScope: localScope + "/lists")
        var indexLists: [[String: Any]] = []
        var issues: [String] = []
        var count = 0
        var completed = 0
        var seen = Set<String>()
        for list in lists {
            try await progress(list.title)
            try Task.checkCancellation()
            guard let listIdentity = listIdentities[list.calendarIdentifier] else { throw ExportError.invalid("list identity") }
            let request = Fetch(store: store)
            let fetched = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    request.start(predicate: store.predicateForReminders(in: [list]), continuation: continuation)
                }
            } onCancel: { request.cancel() }
            let reminders = fetched.reminders
            let inputs = reminders.map {
                // EventKit external IDs may collide (imported copies / recurring instances).
                // Keep each stored item's own identity; never merge tasks by title or external UID.
                PhotoIdentityInput(localIdentifier: $0.calendarItemIdentifier)
            }
            let identities = try PhotoIdentityStore.resolve(inputs, registryURL: registry, localScope: localScope + "/items")
            var records: [[String: Any]] = []
            var components: [String] = []
            var zones: [String: TimeZone] = [:]
            for reminder in reminders.sorted(by: { $0.calendarItemIdentifier < $1.calendarItemIdentifier }) {
                try await progress(reminder.title ?? list.title)
                try Task.checkCancellation()
                guard reminder.calendar?.calendarIdentifier == list.calendarIdentifier,
                      seen.insert(reminder.calendarItemIdentifier).inserted,
                      let identity = identities[reminder.calendarItemIdentifier] else {
                    throw ExportError.invalid("duplicate or concurrently moved reminder")
                }
                var value = record(reminder, id: identity.id, listID: listIdentity.id,
                                   accountID: list.source.sourceIdentifier)
                value["identity"] = try jsonObject(identity)
                records.append(value)
                let serialized = calendarLines(reminder, id: identity.id)
                components += serialized.lines
                issues += serialized.issues.map { "\(list.title) / \(reminder.title ?? identity.id.uuidString): \($0)" }
                for zone in [reminder.startDateComponents?.timeZone, reminder.dueDateComponents?.timeZone].compactMap({ $0 }) {
                    zones[zone.identifier] = zone
                }
                count += 1
                if reminder.isCompleted { completed += 1 }
            }
            let basename = safeName(list.title) + "-" + listIdentity.id.uuidString
            let jsonName = "Lists/" + basename + ".json"
            let icsName = "Lists/" + basename + ".ics"
            let listRecord = try listMetadata(list, identity: listIdentity)
            try writeJSON(["format": "SauviloRemindersList", "schemaVersion": 1,
                           "list": listRecord, "reminders": records], to: prepared.appendingPathComponent(jsonName))
            var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sauvilo//Reminders Export//EN", "CALSCALE:GREGORIAN",
                         "X-WR-CALNAME:" + AppleSources.calendarText(list.title)]
            for (_, zone) in zones.sorted(by: { $0.key < $1.key }) { lines += AppleSources.calendarTimeZoneLines(zone) }
            lines += components + ["END:VCALENDAR"]
            try Data((lines.map(AppleSources.foldCalendarLine).joined(separator: "\r\n") + "\r\n").utf8)
                .write(to: prepared.appendingPathComponent(icsName), options: .atomic)
            var indexed = listRecord
            indexed["jsonFile"] = jsonName
            indexed["calendarFile"] = icsName
            indexed["reminderCount"] = reminders.count
            indexLists.append(indexed)
        }
        let accounts = accountIDs.sorted().compactMap { id -> [String: Any]? in
            guard let source = allSources[id] else { return nil }
            return ["identifier": id, "title": source.title, "type": source.sourceType.rawValue]
        }
        try writeJSON(["format": "SauviloReminders", "schemaVersion": 1, "exportedAt": stamp(Date()),
            "scope": "all-committed-eventkit-reminders-in-selected-accounts", "dateWindow": NSNull(),
            "accounts": accounts, "lists": indexLists, "reminderCount": count, "completedCount": completed,
            "icsIssues": issues, "limitations": limitations], to: prepared.appendingPathComponent("Reminders.json"))
        try Data(readme(count: count, completed: completed, lists: lists.count, issues: issues.count).utf8)
            .write(to: prepared.appendingPathComponent("README-Reminders.txt"), options: .atomic)
        try await progress(SauviloLocale.french ? "Finalisation des rappels" : "Finalizing reminders")
        try Task.checkCancellation()
        try publish(prepared, to: folder)
        return issues
    }

    private static func authorize(_ store: EKEventStore) async throws {
        let allowed = try await store.requestFullAccessToReminders()
        guard allowed, EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { throw ExportError.permission }
        try Task.checkCancellation()
    }

    /// EventKit has not annotated its objects Sendable. This export transfers each fetched batch once,
    /// after its callback finishes, and then only reads it from the export task; no save/mutation occurs.
    private struct Fetched: @unchecked Sendable { var reminders: [EKReminder] }

    /// CancelFetchRequest does not invoke its callback, so cancellation must also finish the continuation.
    private final class Fetch: @unchecked Sendable {
        private let store: EKEventStore
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Fetched, Error>?
        private var token: Any?
        private var finished = false
        private var cancelled = false
        init(store: EKEventStore) { self.store = store }
        func start(predicate: NSPredicate, continuation: CheckedContinuation<Fetched, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            lock.unlock()
            let token = store.fetchReminders(matching: predicate) { self.finish($0) }
            lock.lock()
            self.token = token
            let cancel = cancelled
            lock.unlock()
            if cancel { store.cancelFetchRequest(token) }
        }
        private func finish(_ reminders: [EKReminder]?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let completion = continuation
            continuation = nil
            lock.unlock()
            if let reminders { completion?.resume(returning: Fetched(reminders: reminders)) }
            else { completion?.resume(throwing: ExportError.fetch) }
        }
        func cancel() {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            cancelled = true
            finished = true
            let completion = continuation
            continuation = nil
            let token = token
            lock.unlock()
            if let token { store.cancelFetchRequest(token) }
            completion?.resume(throwing: CancellationError())
        }
    }

    /// Preserves raw public values independently from the portable ICS projection.
    static func record(_ reminder: EKReminder, id: UUID, listID: UUID, accountID: String) -> [String: Any] {
        ["id": id.uuidString, "identifier": reminder.calendarItemIdentifier,
         "externalIdentifier": optional(reminder.calendarItemExternalIdentifier), "listID": listID.uuidString,
         "listIdentifier": optional(reminder.calendar?.calendarIdentifier), "accountIdentifier": accountID,
         "title": optional(reminder.title), "notes": optional(reminder.notes), "location": optional(reminder.location),
         "hasNotes": reminder.hasNotes, "hasAlarms": reminder.hasAlarms,
         "hasRecurrenceRules": reminder.hasRecurrenceRules, "hasAttendees": reminder.hasAttendees,
         "url": optional(reminder.url?.absoluteString), "priority": reminder.priority,
         "creationDate": optional(reminder.creationDate.map(stamp)), "modificationDate": optional(reminder.lastModifiedDate.map(stamp)),
         "creationDateSecondsSince1970": optional(reminder.creationDate.map { finite($0.timeIntervalSince1970) }),
         "modificationDateSecondsSince1970": optional(reminder.lastModifiedDate.map { finite($0.timeIntervalSince1970) }),
         "timeZone": optional(reminder.timeZone?.identifier), "isCompleted": reminder.isCompleted,
         "completionDate": optional(reminder.completionDate.map(stamp)),
         "completionDateSecondsSince1970": optional(reminder.completionDate.map { finite($0.timeIntervalSince1970) }),
         "startDateComponents": optional(reminder.startDateComponents.map(dateComponents)),
         "dueDateComponents": optional(reminder.dueDateComponents.map(dateComponents)),
         "alarms": (reminder.alarms ?? []).map(alarmRecord),
         "recurrenceRules": (reminder.recurrenceRules ?? []).map(recurrenceRecord),
         "attendees": (reminder.attendees ?? []).map { participant in
             ["name": optional(participant.name), "url": participant.url.absoluteString,
              "role": participant.participantRole.rawValue, "type": participant.participantType.rawValue,
              "status": participant.participantStatus.rawValue, "isCurrentUser": participant.isCurrentUser] as [String: Any]
         }]
    }

    static func dateComponents(_ value: DateComponents) -> [String: Any] {
        var result: [String: Any] = ["calendar": optional(value.calendar.map { String(describing: $0.identifier) }),
            "calendarTimeZone": optional(value.calendar?.timeZone.identifier), "timeZone": optional(value.timeZone?.identifier)]
        let fields: [(String, Int?)] = [("era", value.era), ("year", value.year), ("month", value.month), ("day", value.day),
            ("hour", value.hour), ("minute", value.minute), ("second", value.second), ("nanosecond", value.nanosecond),
            ("weekday", value.weekday), ("weekdayOrdinal", value.weekdayOrdinal), ("quarter", value.quarter),
            ("weekOfMonth", value.weekOfMonth), ("weekOfYear", value.weekOfYear), ("yearForWeekOfYear", value.yearForWeekOfYear)]
        for (key, field) in fields { result[key] = optional(field) }
        result["isLeapMonth"] = optional(value.isLeapMonth)
        return result
    }

    private static func recurrenceRecord(_ rule: EKRecurrenceRule) -> [String: Any] {
        ["calendarIdentifier": rule.calendarIdentifier, "frequency": rule.frequency.rawValue, "interval": rule.interval,
         "firstDayOfTheWeek": rule.firstDayOfTheWeek,
         "daysOfTheWeek": optional(rule.daysOfTheWeek?.map { ["dayOfWeek": $0.dayOfTheWeek.rawValue, "weekNumber": $0.weekNumber] }),
         "daysOfTheMonth": optional(rule.daysOfTheMonth), "monthsOfTheYear": optional(rule.monthsOfTheYear),
         "weeksOfTheYear": optional(rule.weeksOfTheYear), "daysOfTheYear": optional(rule.daysOfTheYear),
         "setPositions": optional(rule.setPositions), "endDate": optional(rule.recurrenceEnd?.endDate.map(stamp)),
         "endDateSecondsSince1970": optional(rule.recurrenceEnd?.endDate.map { finite($0.timeIntervalSince1970) }),
         "occurrenceCount": optional(rule.recurrenceEnd?.occurrenceCount)]
    }

    private static func alarmRecord(_ alarm: EKAlarm) -> [String: Any] {
        var result: [String: Any] = ["type": alarm.type.rawValue, "relativeOffset": finite(alarm.relativeOffset),
            "absoluteDate": optional(alarm.absoluteDate.map(stamp)),
            "absoluteDateSecondsSince1970": optional(alarm.absoluteDate.map { finite($0.timeIntervalSince1970) }), "proximity": alarm.proximity.rawValue,
            "emailAddress": optional(alarm.emailAddress), "soundName": optional(alarm.soundName)]
        if let location = alarm.structuredLocation {
            var value: [String: Any] = ["title": optional(location.title), "radius": finite(location.radius)]
            if let geo = location.geoLocation {
                value["coordinate"] = ["latitude": finite(geo.coordinate.latitude), "longitude": finite(geo.coordinate.longitude),
                    "altitude": finite(geo.altitude), "horizontalAccuracy": finite(geo.horizontalAccuracy),
                    "verticalAccuracy": finite(geo.verticalAccuracy), "course": finite(geo.course), "speed": finite(geo.speed),
                    "timestamp": stamp(geo.timestamp), "timestampSecondsSince1970": finite(geo.timestamp.timeIntervalSince1970),
                    "floor": optional(geo.floor?.level)] as [String: Any]
            }
            result["structuredLocation"] = value
        } else { result["structuredLocation"] = NSNull() }
        return result
    }

    private static func listMetadata(_ list: EKCalendar, identity: PhotoIdentityRecord) throws -> [String: Any] {
        var value: [String: Any] = ["id": identity.id.uuidString, "identifier": list.calendarIdentifier,
            "title": list.title, "accountIdentifier": list.source.sourceIdentifier, "type": list.type.rawValue,
            "allowsContentModifications": list.allowsContentModifications, "isSubscribed": list.isSubscribed,
            "isImmutable": list.isImmutable, "allowedEntityTypes": list.allowedEntityTypes.rawValue]
        if let color = list.color?.usingColorSpace(.sRGB) {
            value["colorRGBA"] = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }
        value["identity"] = try jsonObject(identity)
        return value
    }

    static func calendarLines(_ reminder: EKReminder, id: UUID, defaultTimeZone: TimeZone = .current) -> (lines: [String], issues: [String]) {
        var issues: [String] = []
        for (name, missing) in [("notes", reminder.hasNotes && reminder.notes == nil),
            ("alarms", reminder.hasAlarms && (reminder.alarms ?? []).isEmpty),
            ("recurrence", reminder.hasRecurrenceRules && (reminder.recurrenceRules ?? []).isEmpty),
            ("attendees", reminder.hasAttendees && (reminder.attendees ?? []).isEmpty)] where missing {
            issues.append(ExportError.invalid("EventKit reports unavailable " + name).localizedDescription)
        }
        var lines = ["BEGIN:VTODO", "UID:\(id.uuidString)@sauvilo.reminders",
            "DTSTAMP:" + utc(reminder.lastModifiedDate ?? reminder.creationDate ?? reminder.completionDate ?? Date(timeIntervalSince1970: 0)),
            "SUMMARY:" + AppleSources.calendarText(reminder.title ?? ""),
            "STATUS:" + (reminder.isCompleted ? "COMPLETED" : "NEEDS-ACTION"), "PRIORITY:\(reminder.priority)"]
        if let date = reminder.creationDate { lines.append("CREATED:" + utc(date)) }
        if let date = reminder.lastModifiedDate { lines.append("LAST-MODIFIED:" + utc(date)) }
        if let date = reminder.completionDate { lines.append("COMPLETED:" + utc(date)) }
        if let value = reminder.notes { lines.append("DESCRIPTION:" + AppleSources.calendarText(value)) }
        if let value = reminder.location { lines.append("LOCATION:" + AppleSources.calendarText(value)) }
        if let value = reminder.url?.absoluteString {
            if value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                issues.append(ExportError.invalid("URL").localizedDescription)
            } else { lines.append("URL:" + value) }
        }
        for (name, value) in [("DTSTART", reminder.startDateComponents), ("DUE", reminder.dueDateComponents)] {
            if let value {
                do { lines.append(try componentLine(name, value: value)) }
                catch { issues.append(error.localizedDescription) }
            }
        }
        let rules = reminder.recurrenceRules ?? []
        var recurrenceReference = reminder.startDateComponents
        if !rules.isEmpty, recurrenceReference == nil, let due = reminder.dueDateComponents {
            do {
                lines.append(try componentLine("DTSTART", value: due))
                lines.append("X-SAUVILO-DTSTART-FROM-DUE:TRUE")
                recurrenceReference = due
            } catch { /* DUE's unsupported components have already been reported. */ }
        }
        for rule in rules {
            guard let recurrenceReference else {
                issues.append(ExportError.invalid("recurrence without a start/due date").localizedDescription)
                continue
            }
            do { lines.append(try recurrenceLine(rule, reference: recurrenceReference,
                                               defaultTimeZone: defaultTimeZone)) }
            catch { issues.append(error.localizedDescription) }
        }
        for alarm in reminder.alarms ?? [] {
            // Geofences, email, procedure and named sounds have no faithful universally portable VALARM mapping.
            guard alarm.type == .display, alarm.proximity == .none, alarm.structuredLocation == nil else { continue }
            let trigger: String
            if let date = alarm.absoluteDate { trigger = "TRIGGER;VALUE=DATE-TIME:" + utc(date) }
            else {
                guard recurrenceReference != nil || reminder.startDateComponents != nil else {
                    issues.append(ExportError.invalid("relative alarm without DTSTART").localizedDescription); continue
                }
                let value = alarm.relativeOffset.rounded()
                guard value.isFinite, abs(value) < Double(Int64.max) else {
                    issues.append(ExportError.invalid("alarm offset").localizedDescription); continue
                }
                let seconds = Int64(value)
                trigger = "TRIGGER:" + (seconds < 0 ? "-" : "") + "PT\(seconds.magnitude)S"
            }
            lines += ["BEGIN:VALARM", "ACTION:DISPLAY", trigger,
                      "DESCRIPTION:" + AppleSources.calendarText(reminder.title ?? ""), "END:VALARM"]
        }
        lines.append("END:VTODO")
        return (lines, issues)
    }

    static func componentLine(_ name: String, value: DateComponents) throws -> String {
        guard value.calendar == nil || value.calendar?.identifier == .gregorian,
              let year = value.year, (1...9999).contains(year), let month = value.month, let day = value.day else {
            throw ExportError.invalid(name)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let dateOnly = value.hour == nil && value.minute == nil && value.second == nil
        let hour = value.hour ?? 0, minute = value.minute ?? 0, second = value.second ?? 0
        guard (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second), value.era == nil || value.era == 1,
              let check = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)),
              calendar.component(.year, from: check) == year, calendar.component(.month, from: check) == month,
              calendar.component(.day, from: check) == day else { throw ExportError.invalid(name) }
        let date = String(format: "%04d%02d%02d", year, month, day)
        if dateOnly { return name + ";VALUE=DATE:" + date }
        let time = String(format: "T%02d%02d%02d", hour, minute, second)
        if let zone = value.timeZone {
            let identifier = zone.identifier.replacingOccurrences(of: "^", with: "^^").replacingOccurrences(of: "\"", with: "^'")
            guard !identifier.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw ExportError.invalid(name + " TZID") }
            return name + ";TZID=\"" + identifier + "\":" + date + time
        }
        return name + ":" + date + time
    }

    static func recurrenceLine(_ rule: EKRecurrenceRule, reference: DateComponents?, defaultTimeZone: TimeZone = .current) throws -> String {
        guard rule.calendarIdentifier.lowercased() == "gregorian", rule.interval > 0 else { throw ExportError.invalid("recurrence calendar/interval") }
        let frequency: String
        switch rule.frequency {
        case .daily: frequency = "DAILY"
        case .weekly: frequency = "WEEKLY"
        case .monthly: frequency = "MONTHLY"
        case .yearly: frequency = "YEARLY"
        @unknown default: throw ExportError.invalid("recurrence frequency")
        }
        let days = [1: "SU", 2: "MO", 3: "TU", 4: "WE", 5: "TH", 6: "FR", 7: "SA"]
        var parts = ["FREQ=" + frequency, "INTERVAL=\(rule.interval)"]
        if let weekdays = rule.daysOfTheWeek, !weekdays.isEmpty {
            var result: [String] = []
            for day in weekdays {
                guard let label = days[day.dayOfTheWeek.rawValue] else { throw ExportError.invalid("BYDAY") }
                result.append((day.weekNumber == 0 ? "" : String(day.weekNumber)) + label)
            }
            parts.append("BYDAY=" + result.joined(separator: ","))
        }
        for (key, numbers) in [("BYMONTHDAY", rule.daysOfTheMonth), ("BYMONTH", rule.monthsOfTheYear),
            ("BYWEEKNO", rule.weeksOfTheYear), ("BYYEARDAY", rule.daysOfTheYear), ("BYSETPOS", rule.setPositions)] {
            if let numbers, !numbers.isEmpty { parts.append(key + "=" + numbers.map(\.stringValue).joined(separator: ",")) }
        }
        if rule.firstDayOfTheWeek != 0, let day = days[rule.firstDayOfTheWeek] { parts.append("WKST=" + day) }
        if let end = rule.recurrenceEnd {
            if let date = end.endDate {
                let allDay = reference.map { $0.hour == nil && $0.minute == nil && $0.second == nil } ?? false
                if allDay {
                    let formatter = formatter("yyyyMMdd", zone: reference?.timeZone ?? defaultTimeZone)
                    parts.append("UNTIL=" + formatter.string(from: date))
                } else if reference != nil && reference?.timeZone == nil {
                    parts.append("UNTIL=" + formatter("yyyyMMdd'T'HHmmss", zone: defaultTimeZone).string(from: date))
                } else { parts.append("UNTIL=" + utc(date)) }
            } else if end.occurrenceCount > 0 { parts.append("COUNT=\(end.occurrenceCount)") }
        }
        return "RRULE:" + parts.joined(separator: ";")
    }

    /// Publish only complete source staging; a cancellation never leaves half a list in the scanned folder.
    static func publish(_ prepared: URL, to folder: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: folder.path) {
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ExportError.unowned }
            let children = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            if !children.isEmpty {
                let marker = folder.appendingPathComponent("Reminders.json")
                let values = try marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, let bytes = values.fileSize,
                      bytes < 64 * 1024 * 1024, let object = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any],
                      object["format"] as? String == "SauviloReminders", object["schemaVersion"] as? Int == 1 else { throw ExportError.unowned }
            }
            if renamex_np(prepared.path, folder.path, UInt32(RENAME_SWAP)) == 0 { return }
            let failure = errno
            guard [ENOTSUP, EINVAL, ENOSYS].contains(failure) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure)) }
            let old = folder.deletingLastPathComponent().appendingPathComponent(".sauvilo-reminders-old-" + UUID().uuidString)
            try files.moveItem(at: folder, to: old)
            do { try files.moveItem(at: prepared, to: folder) }
            catch { if !files.fileExists(atPath: folder.path) { try? files.moveItem(at: old, to: folder) }; throw error }
            try? files.removeItem(at: old)
        } else { try files.moveItem(at: prepared, to: folder) }
    }

    private static let limitations = [
        "EventKit public committed reminders only, including completed; no date limit; no writes to Reminders.",
        "JSON preserves public dates/components, alarms, geofences, recurrence rules, participants and opaque source/list/item identifiers.",
        "List ordering/groups, item ordering, subtasks, sections, tags, smart lists, flags, assignments, attachments, images, collaboration and recently deleted data are not exposed reliably by EventKit and are not promised.",
        "Repeating tasks are preserved as stored items and rules; private completion history and unavailable recurrence exceptions cannot be reconstructed.",
        "ICS is a projection: geofence/audio/email/procedure alarms remain in JSON; procedure URLs are unavailable; ICS timezone transitions cover 1900 through 2100.",
        "App UUIDs use a separate local identity registry; external identifiers remain raw metadata and never merge distinct stored tasks. Identity after a source/account full resync may need reconciliation.",
        "For recurring due-only tasks, ICS projects DUE to DTSTART and marks X-SAUVILO-DTSTART-FROM-DUE; JSON retains the original missing start. Undated recurrence or relative alarms without a start are JSON-only and reported.",
        "Restore JSON/ICS to a folder, inspect, then import with a compatible task app. This export does not automatically recreate modern Reminders-only features."
    ]

    private static func readme(count: Int, completed: Int, lists: Int, issues: Int) -> String {
        """
        Sauvilo — Rappels / Reminders
        FR
        Export EventKit : \(count) rappels stockés, dont \(completed) terminés, dans \(lists) listes. Aucune fenêtre de dates. Aucune écriture dans Rappels.
        Reminders.json décrit les comptes/listes et leurs fichiers. Lists/*.json conserve les valeurs publiques complètes ; les ICS VTODO servent à l’échange.
        Dates civiles, horaires flottants et fuseaux restent distincts. Les JSON conservent les composantes d’origine. Anomalies ICS : \(issues).
        Les alarmes géographiques, sons, courriels et actions restent dans le JSON. Les URL des anciennes actions ne sont plus accessibles.
        EventKit ne garantit pas l’accès aux sous-tâches, sections, étiquettes, listes intelligentes, drapeaux, pièces jointes/images, affectations, collaboration, ordre des listes/rappels, éléments récemment supprimés ou historique privé de récurrence. Ils ne sont pas promis dans cette sauvegarde.
        Une tâche récurrente avec seulement une échéance reçoit un DTSTART identique dans la projection ICS (marqué X-SAUVILO-DTSTART-FROM-DUE). Le JSON conserve l’absence de début d’origine. Les règles de récurrence sont conservées, sans prétendre reconstituer les exceptions/historiques non exposés. VTIMEZONE couvre 1900–2100 ; un lecteur doit utiliser sa base IANA à jour au-delà.
        Restaurez vers un dossier, inspectez le JSON et importez l’ICS dans une application de tâches compatible. Il ne s’agit pas d’une restauration automatique complète de l’application Rappels.

        EN
        EventKit export: \(count) stored reminders, including \(completed) completed, in \(lists) lists. No date window. No writes to Reminders.
        Reminders.json indexes accounts/lists and their files. Lists/*.json preserves full public values; VTODO ICS provides an interchange projection.
        Civil dates, floating clocks and time zones remain distinct. JSON retains original date components. ICS anomalies: \(issues).
        Geofence, sound, email and procedure alarms remain in JSON. Legacy procedure URLs are no longer available.
        EventKit does not reliably expose subtasks, sections, tags, smart lists, flags, attachments/images, assignments, collaboration, list/item ordering, recently deleted items or private recurrence history. Those features are not promised in this backup.
        A recurring due-only task gets a matching DTSTART in the ICS projection (marked X-SAUVILO-DTSTART-FROM-DUE); JSON retains its original missing start. Recurrence rules are preserved without claiming unavailable exceptions/history. VTIMEZONE covers 1900–2100; readers need an up-to-date IANA database outside that range.
        Restore to a folder, inspect JSON and import ICS in a compatible task app. This is not an automatic complete restoration of the Reminders app.
        """
    }

    private static func writeJSON(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: url, options: .atomic)
    }
    private static func jsonObject<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    private static func optional(_ value: Any?) -> Any { value ?? NSNull() }
    private static func finite(_ value: Double) -> Any { value.isFinite ? value : String(describing: value) }
    private static func stamp(_ date: Date) -> String {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return value.string(from: date)
    }
    private static func utc(_ date: Date) -> String { formatter("yyyyMMdd'T'HHmmss'Z'", zone: TimeZone(secondsFromGMT: 0)!).string(from: date) }
    private static func formatter(_ format: String, zone: TimeZone) -> DateFormatter {
        let value = DateFormatter()
        value.calendar = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = zone
        value.dateFormat = format
        return value
    }
    private static func safeName(_ value: String) -> String {
        let bad = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let cleaned = value.components(separatedBy: bad).joined(separator: "–").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        for character in cleaned { if result.utf8.count + character.utf8.count > 140 { break }; result.append(character) }
        return result.isEmpty ? "Reminders" : result
    }
}
