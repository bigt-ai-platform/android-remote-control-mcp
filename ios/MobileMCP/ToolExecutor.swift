import Foundation
import UIKit
import UserNotifications

@MainActor
final class ToolExecutor {
    static let shared = ToolExecutor()

    private let locationTools = LocationTools()
    private let contactsTools = ContactsTools()
    private let calendarTools = CalendarTools()
    private let fileTools = FileTools()
    private let definitions: [ToolDefinition]

    private init() {
        definitions = ToolExecutor.makeDefinitions()
    }

    func toolList() -> [JSONObject] {
        definitions.map(\.jsonObject)
    }

    func execute(name: String, arguments: JSONObject) async -> ToolResult {
        do {
            switch name {
            case "ios_device_info":
                return deviceInfo()
            case "ios_get_clipboard":
                return clipboardGet()
            case "ios_set_clipboard":
                return try clipboardSet(arguments)
            case "ios_open_url":
                return try await openURL(arguments)
            case "ios_get_location":
                return try await getLocation(arguments)
            case "ios_search_contacts":
                return try await searchContacts(arguments)
            case "ios_list_calendars":
                let calendars = try await calendarTools.calendars()
                return .data(prettyJSON(["calendars": calendars]))
            case "ios_search_calendar_events":
                return try await searchCalendarEvents(arguments)
            case "ios_create_calendar_event":
                return try await createCalendarEvent(arguments)
            case "ios_list_files":
                return try listFiles(arguments)
            case "ios_read_file":
                return try readFile(arguments)
            case "ios_write_file":
                return try writeFile(arguments)
            case "ios_post_notification":
                return try await postNotification(arguments)
            default:
                return .error("Unknown tool: \(name)")
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .error(message)
        }
    }

    private func deviceInfo() -> ToolResult {
        let device = UIDevice.current
        let batteryWasEnabled = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        let rawLevel = device.batteryLevel
        let batteryState = batteryStateString(device.batteryState)
        device.isBatteryMonitoringEnabled = batteryWasEnabled

        let batteryLevel: Any
        if rawLevel >= 0 {
            batteryLevel = Int((rawLevel * 100).rounded())
        } else {
            batteryLevel = NSNull()
        }
        let vendorID: Any
        if let identifier = device.identifierForVendor?.uuidString {
            vendorID = identifier
        } else {
            vendorID = NSNull()
        }
        let info: JSONObject = [
            "platform": "ios",
            "name": device.name,
            "model": device.model,
            "system_name": device.systemName,
            "system_version": device.systemVersion,
            "vendor_id": vendorID,
            "battery_level_percent": batteryLevel,
            "battery_state": batteryState,
            "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "app_version": appVersion(),
        ]
        return .data(prettyJSON(info))
    }

    private func batteryStateString(_ state: UIDevice.BatteryState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        @unknown default: return "unknown"
        }
    }

    private func clipboardGet() -> ToolResult {
        let text = UIPasteboard.general.string ?? ""
        return .data(prettyJSON(["text": text]))
    }

    private func clipboardSet(_ arguments: JSONObject) throws -> ToolResult {
        guard let text = arguments["text"] as? String else {
            throw StaticToolError("Missing or invalid 'text'")
        }
        UIPasteboard.general.string = text
        return .action("Clipboard updated")
    }

    private func openURL(_ arguments: JSONObject) async throws -> ToolResult {
        let raw = try requiredStringArgument(arguments, "url")
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty else {
            throw StaticToolError("Invalid url")
        }
        let allowedSchemes = ["http", "https", "mailto", "tel", "sms", "shortcuts"]
        guard allowedSchemes.contains(scheme) else {
            throw StaticToolError("Unsupported URL scheme: \(scheme)")
        }
        let opened: Bool = await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { success in
                continuation.resume(returning: success)
            }
        }
        if opened {
            return .action("Opened URL")
        }
        return .error("Could not open URL")
    }

    private func getLocation(_ arguments: JSONObject) async throws -> ToolResult {
        let location = try await locationTools.currentLocation()
        var payload: JSONObject = [
            "latitude": location.coordinate.latitude,
            "longitude": location.coordinate.longitude,
            "horizontal_accuracy_meters": location.horizontalAccuracy,
            "altitude_meters": location.altitude,
            "timestamp": iso8601String(location.timestamp),
        ]
        if boolArgument(arguments, "include_address") {
            do {
                let placemarks = try await locationTools.reverseGeocode(location)
                if let placemark = placemarks.first {
                    var address: JSONObject = [:]
                    if let value = placemark.name { address["name"] = value }
                    if let value = placemark.thoroughfare { address["street"] = value }
                    if let value = placemark.subThoroughfare { address["street_number"] = value }
                    if let value = placemark.locality { address["city"] = value }
                    if let value = placemark.administrativeArea { address["state"] = value }
                    if let value = placemark.postalCode { address["postal_code"] = value }
                    if let value = placemark.country { address["country"] = value }
                    if let value = placemark.isoCountryCode { address["iso_country_code"] = value }
                    payload["address"] = address
                }
            } catch {
                payload["address_error"] = error.localizedDescription
            }
        }
        return .data(prettyJSON(payload))
    }

    private func searchContacts(_ arguments: JSONObject) async throws -> ToolResult {
        let query = stringArgument(arguments, "query")
        let limit = min(max(intArgument(arguments, "limit", defaultValue: 20), 1), 100)
        let contacts = try await contactsTools.search(query: query, limit: limit)
        return .data(prettyJSON(["contacts": contacts]))
    }

    private func searchCalendarEvents(_ arguments: JSONObject) async throws -> ToolResult {
        let start = try dateArgument(arguments, "start")
        let end = try dateArgument(arguments, "end")
        guard end >= start else {
            throw StaticToolError("end must be after start")
        }
        let limit = min(max(intArgument(arguments, "limit", defaultValue: 50), 1), 500)
        let events = try await calendarTools.search(
            start: start,
            end: end,
            calendarID: stringArgument(arguments, "calendar_id"),
            limit: limit
        )
        return .data(prettyJSON(["events": events]))
    }

    private func createCalendarEvent(_ arguments: JSONObject) async throws -> ToolResult {
        let title = try requiredStringArgument(arguments, "title")
        let start = try dateArgument(arguments, "start")
        let end = try dateArgument(arguments, "end")
        let event = try await calendarTools.create(
            title: title,
            start: start,
            end: end,
            allDay: boolArgument(arguments, "all_day"),
            notes: stringArgument(arguments, "notes"),
            location: stringArgument(arguments, "location"),
            calendarID: stringArgument(arguments, "calendar_id")
        )
        return .action(prettyJSON(event))
    }

    private func listFiles(_ arguments: JSONObject) throws -> ToolResult {
        let path = stringArgument(arguments, "path") ?? ""
        let entries = try fileTools.list(path: path)
        return .data(prettyJSON([
            "path": path.isEmpty ? "." : path,
            "entries": entries,
        ]))
    }

    private func readFile(_ arguments: JSONObject) throws -> ToolResult {
        let path = try requiredStringArgument(arguments, "path")
        let maxBytes = min(max(intArgument(arguments, "max_bytes", defaultValue: 65_536), 1), 1_048_576)
        let content = try fileTools.read(path: path, maxBytes: maxBytes)
        return .data(content)
    }

    private func writeFile(_ arguments: JSONObject) throws -> ToolResult {
        let path = try requiredStringArgument(arguments, "path")
        guard let content = arguments["content"] as? String else {
            throw StaticToolError("Missing or invalid 'content'")
        }
        let bytes = try fileTools.write(
            path: path,
            content: content,
            append: boolArgument(arguments, "append")
        )
        return .action("Wrote \(bytes) bytes to \(path)")
    }

    private func postNotification(_ arguments: JSONObject) async throws -> ToolResult {
        let title = try requiredStringArgument(arguments, "title")
        let body = stringArgument(arguments, "body") ?? ""
        let delay = max(doubleArgument(arguments, "delay_seconds", defaultValue: 0), 0)
        let granted = try await requestNotificationAuthorization()
        guard granted else {
            throw StaticToolError("Notification permission denied")
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger: UNNotificationTrigger?
        if delay > 0 {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(delay, 1), repeats: false)
        } else {
            trigger = nil
        }
        let identifier = UUID().uuidString
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try await addNotification(request)
        return .action("Scheduled notification \(identifier)")
    }

    private func requestNotificationAuthorization() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private func addNotification(_ request: UNNotificationRequest) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func dateArgument(_ arguments: JSONObject, _ key: String) throws -> Date {
        let raw = try requiredStringArgument(arguments, key)
        guard let date = parseISO8601(raw) else {
            throw StaticToolError("\(key) must be an ISO-8601 timestamp with a timezone, for example 2026-01-01T09:00:00Z")
        }
        return date
    }

    private static func schema(
        properties: JSONObject = [:],
        required: [String] = []
    ) -> JSONObject {
        [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false,
        ]
    }

    private static func stringProperty(_ description: String) -> JSONObject {
        ["type": "string", "description": description]
    }

    private static func boolProperty(_ description: String) -> JSONObject {
        ["type": "boolean", "description": description]
    }

    private static func intProperty(
        _ description: String,
        minimum: Int,
        maximum: Int
    ) -> JSONObject {
        [
            "type": "integer",
            "description": description,
            "minimum": minimum,
            "maximum": maximum,
        ]
    }

    private static func makeDefinitions() -> [ToolDefinition] {
        [
            ToolDefinition(
                name: "ios_device_info",
                description: "Return iOS device, system, and battery information.",
                inputSchema: schema()
            ),
            ToolDefinition(
                name: "ios_get_clipboard",
                description: "Read the current clipboard text. iOS may show a paste permission prompt.",
                inputSchema: schema()
            ),
            ToolDefinition(
                name: "ios_set_clipboard",
                description: "Replace the clipboard with the given text.",
                inputSchema: schema(
                    properties: [
                        "text": stringProperty("Text to copy to the clipboard."),
                    ],
                    required: ["text"]
                )
            ),
            ToolDefinition(
                name: "ios_open_url",
                description: "Open an http, https, mailto, tel, sms, or shortcuts URL.",
                inputSchema: schema(
                    properties: [
                        "url": stringProperty("Absolute URL to open."),
                    ],
                    required: ["url"]
                )
            ),
            ToolDefinition(
                name: "ios_get_location",
                description: "Return the device's current location. Requires location permission while the app is in use.",
                inputSchema: schema(
                    properties: [
                        "include_address": boolProperty("Also reverse-geocode the location into a postal address."),
                    ]
                )
            ),
            ToolDefinition(
                name: "ios_search_contacts",
                description: "Search contacts by name. Requires Contacts permission.",
                inputSchema: schema(
                    properties: [
                        "query": stringProperty("Name fragment to search for. Omit to list contacts."),
                        "limit": intProperty("Maximum number of contacts to return.", minimum: 1, maximum: 100),
                    ]
                )
            ),
            ToolDefinition(
                name: "ios_list_calendars",
                description: "List calendars available through EventKit. Requires full Calendar access.",
                inputSchema: schema()
            ),
            ToolDefinition(
                name: "ios_search_calendar_events",
                description: "List calendar events in a time range. Requires full Calendar access.",
                inputSchema: schema(
                    properties: [
                        "start": stringProperty("Range start as an ISO-8601 timestamp with timezone."),
                        "end": stringProperty("Range end as an ISO-8601 timestamp with timezone."),
                        "calendar_id": stringProperty("Optional calendar identifier from ios_list_calendars."),
                        "limit": intProperty("Maximum number of events to return.", minimum: 1, maximum: 500),
                    ],
                    required: ["start", "end"]
                )
            ),
            ToolDefinition(
                name: "ios_create_calendar_event",
                description: "Create a calendar event. Requires full Calendar access.",
                inputSchema: schema(
                    properties: [
                        "title": stringProperty("Event title."),
                        "start": stringProperty("Event start as an ISO-8601 timestamp with timezone."),
                        "end": stringProperty("Event end as an ISO-8601 timestamp with timezone."),
                        "all_day": boolProperty("Whether the event is all day."),
                        "notes": stringProperty("Optional event notes."),
                        "location": stringProperty("Optional event location."),
                        "calendar_id": stringProperty("Optional calendar identifier from ios_list_calendars."),
                    ],
                    required: ["title", "start", "end"]
                )
            ),
            ToolDefinition(
                name: "ios_list_files",
                description: "List entries in the app's Documents directory. Paths are relative to Documents.",
                inputSchema: schema(
                    properties: [
                        "path": stringProperty("Optional relative directory path inside Documents."),
                    ]
                )
            ),
            ToolDefinition(
                name: "ios_read_file",
                description: "Read a UTF-8 text file from the app's Documents directory.",
                inputSchema: schema(
                    properties: [
                        "path": stringProperty("Relative path inside Documents."),
                        "max_bytes": intProperty("Maximum file size to read.", minimum: 1, maximum: 1_048_576),
                    ],
                    required: ["path"]
                )
            ),
            ToolDefinition(
                name: "ios_write_file",
                description: "Write or append UTF-8 text to a file in the app's Documents directory.",
                inputSchema: schema(
                    properties: [
                        "path": stringProperty("Relative path inside Documents."),
                        "content": stringProperty("UTF-8 text to write."),
                        "append": boolProperty("Append instead of replacing the file."),
                    ],
                    required: ["path", "content"]
                )
            ),
            ToolDefinition(
                name: "ios_post_notification",
                description: "Schedule a local notification after an optional delay. Requires notification permission.",
                inputSchema: schema(
                    properties: [
                        "title": stringProperty("Notification title."),
                        "body": stringProperty("Optional notification body."),
                        "delay_seconds": [
                            "type": "number",
                            "description": "Seconds to wait before delivering the notification. Zero delivers immediately.",
                            "minimum": 0,
                        ] as JSONObject,
                    ],
                    required: ["title"]
                )
            ),
        ]
    }
}
