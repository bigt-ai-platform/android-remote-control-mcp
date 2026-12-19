import EventKit
import Foundation

@MainActor
final class CalendarTools {
    private let store = EKEventStore()

    private func requestAccess() async throws -> Bool {
        try await store.requestFullAccessToEvents()
    }

    func calendars() async throws -> [JSONObject] {
        let granted = try await requestAccess()
        guard granted else {
            throw StaticToolError("Calendar permission denied")
        }
        return store.calendars(for: .event).map { calendar -> JSONObject in
            [
                "id": calendar.calendarIdentifier,
                "title": calendar.title,
                "source": calendar.source.title,
                "allows_modifications": calendar.allowsContentModifications,
                "type": String(describing: calendar.type),
            ]
        }
    }

    func search(
        start: Date,
        end: Date,
        calendarID: String?,
        limit: Int
    ) async throws -> [JSONObject] {
        let granted = try await requestAccess()
        guard granted else {
            throw StaticToolError("Calendar permission denied")
        }
        let selected: [EKCalendar]?
        if let calendarID, !calendarID.isEmpty {
            guard let match = store.calendars(for: .event).first(where: { $0.calendarIdentifier == calendarID }) else {
                throw StaticToolError("Calendar not found: \(calendarID)")
            }
            selected = [match]
        } else {
            selected = nil
        }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected)
        let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        return events.prefix(limit).map { eventJSON($0) }
    }

    func create(
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        notes: String?,
        location: String?,
        calendarID: String?
    ) async throws -> JSONObject {
        let granted = try await requestAccess()
        guard granted else {
            throw StaticToolError("Calendar permission denied")
        }
        guard end >= start else {
            throw StaticToolError("end must be after start")
        }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        event.notes = notes
        event.location = location
        if let calendarID, !calendarID.isEmpty {
            guard let calendar = store.calendars(for: .event).first(where: { $0.calendarIdentifier == calendarID }) else {
                throw StaticToolError("Calendar not found: \(calendarID)")
            }
            event.calendar = calendar
        } else {
            guard let calendar = store.defaultCalendarForNewEvents else {
                throw StaticToolError("No default calendar available; pass calendar_id from ios_list_calendars")
            }
            event.calendar = calendar
        }
        try store.save(event, span: .thisEvent)
        return eventJSON(event)
    }

    private func eventJSON(_ event: EKEvent) -> JSONObject {
        let startDate: Date? = event.startDate
        let endDate: Date? = event.endDate
        var object: JSONObject = [
            "id": event.eventIdentifier ?? "",
            "title": event.title ?? "",
            "start": startDate.map { iso8601String($0) } ?? "",
            "end": endDate.map { iso8601String($0) } ?? "",
            "all_day": event.isAllDay,
            "calendar_id": event.calendar?.calendarIdentifier ?? "",
        ]
        if let location = event.location, !location.isEmpty {
            object["location"] = location
        }
        if let notes = event.notes, !notes.isEmpty {
            object["notes"] = notes
        }
        return object
    }
}
