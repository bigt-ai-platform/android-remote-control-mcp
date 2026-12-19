# MobileMCP for iOS (limited)

This directory contains a native SwiftUI iOS app that runs a local MCP server on the iPhone. It is intentionally limited: iOS does not provide a public cross-app accessibility or automation API for non-jailbroken apps, so this app cannot inspect or control other apps. It exposes only app-local and permission-gated tools and runs only while the app is open and active.

Do not expect parity with the Android or HarmonyOS apps. Screen capture, touch injection, app launching, shell commands, notifications from other apps, calls, camera, sharing, OAuth pairing, and the free tunnel are not part of this iOS target.

## Requirements

- macOS with Xcode 15 or newer and the iOS 17 SDK.
- An iPhone on iOS 17 or newer, or an iOS 17 simulator.
- An Apple signing team and a unique bundle identifier for running on a physical device.
- Clients must be on the same local network as the iPhone. The server is HTTP only on the local network.

The Xcode project cannot be built with Gradle, Make, or the HarmonyOS tools on Linux. Build and run it from Xcode on macOS.

## Build and run

1. Open `ios/MobileMCP.xcodeproj` in Xcode.
2. Select the `MobileMCP` target, open Signing & Capabilities, choose your team, and change `com.danielealbano.mobilemcp` if the identifier is already taken.
3. Select an iPhone or simulator and run the app.
4. On first server start, allow the Local Network permission prompt.
5. Tap Start server. The app shows the endpoint URL and a bearer token.
6. Keep MobileMCP in the foreground. iOS can suspend local sockets when the app moves to the background.

Command-line simulator build from the repository root on macOS:

```sh
xcodebuild -project ios/MobileMCP.xcodeproj -scheme MobileMCP -sdk iphonesimulator -configuration Debug build
```

The app has no external package dependencies. It uses SwiftUI, Network.framework, Security.framework, CoreLocation, Contacts, EventKit, UserNotifications, and UIKit.

## Connecting a client

The MCP endpoint is `POST /mcp` over HTTP/1.1 with `Content-Length` and `Authorization: Bearer <token>`. `GET /health` is unauthenticated.

```sh
curl http://<phone-ip>:8080/health
curl -X POST http://<phone-ip>:8080/mcp \
  -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer <token>' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}'
```

The server is stateless and does not issue an `Mcp-Session-Id`. It supports `initialize`, `ping`, `tools/list`, and `tools/call`, plus notification requests such as `notifications/initialized` and `notifications/cancelled`, which receive `202 Accepted`. `GET` and `DELETE` on `/mcp` return `405 Method Not Allowed` with `Allow: POST`. Each HTTP connection handles one request and closes.

The bearer token is generated with 256 bits of randomness, stored in the Keychain, and required on `/mcp`. Regenerating the token restarts a running server. The `/health` endpoint does not reveal the token or private data.

## Tools

Every tool is listed by `tools/list` and called with `tools/call`. Tool names use the `ios_` prefix because this is a limited iOS-specific surface, not the Android tool contract.

| Tool | Description |
|---|---|
| `ios_device_info` | Device, system, battery, low power mode, and app version information. |
| `ios_get_clipboard` | Read clipboard text. iOS may show a paste permission prompt. |
| `ios_set_clipboard` | Replace clipboard text. |
| `ios_open_url` | Open `http`, `https`, `mailto`, `tel`, `sms`, or `shortcuts` URLs. |
| `ios_get_location` | Current location, with optional reverse-geocoded address. Requires while-in-use location permission. |
| `ios_search_contacts` | Search contacts by name, with optional limit. Requires Contacts permission. |
| `ios_list_calendars` | List EventKit calendars. Requires full Calendar access. |
| `ios_search_calendar_events` | List events in an ISO-8601 time range. Requires full Calendar access. |
| `ios_create_calendar_event` | Create an event with optional notes, location, all-day flag, and calendar id. Requires full Calendar access. |
| `ios_list_files` | List entries under the app's Documents directory. Paths are relative and cannot escape Documents. |
| `ios_read_file` | Read a UTF-8 text file from Documents, with a size limit. |
| `ios_write_file` | Write or append UTF-8 text to Documents. |
| `ios_post_notification` | Schedule a local notification with an optional delay. Requires notification permission. |

Data-returning tools prepend the same untrusted-content warning used by the Android app. Action-only confirmations such as clipboard writes, URL opens, file writes, event creation, and notification scheduling do not. Protocol errors are JSON-RPC errors. Tool failures return a normal tool result with `isError: true` and the reason as text.

## Security notes

- Paths are resolved inside the app's Documents sandbox and rejected if they are absolute or traverse outside it.
- Request bodies are capped at 4 MB and requests are read with an explicit `Content-Length`.
- The bearer token is not written to logs or sent over the network except in the `Authorization` header.
- Local network HTTP has no TLS. Use it only on a trusted network. There is no tunnel, public URL, OAuth flow, or pairing-code claim flow in this iOS target.
- Permission prompts are triggered only when the relevant tool is called. The app stays useful without granting permissions it does not need.

## Source layout

| File | Purpose |
|---|---|
| `MobileMCP/MobileMCPApp.swift` | SwiftUI app entry point. |
| `MobileMCP/ContentView.swift` | Server controls, endpoint display, token controls, limitations, tool list, and recent logs. |
| `MobileMCP/ServerViewModel.swift` | Server lifecycle, token storage, endpoint formatting, and status logs. |
| `MobileMCP/HTTPServer.swift` | Network.framework TCP listener and minimal HTTP/1.1 request/response handling. |
| `MobileMCP/MCPRouter.swift` | HTTP routing, bearer authentication, and stateless MCP JSON-RPC dispatch. |
| `MobileMCP/MCPTypes.swift` | Tool definitions, tool results, JSON helpers, and untrusted-content warning. |
| `MobileMCP/ToolExecutor.swift` | Tool schemas and handlers, including device info, clipboard, URLs, and notifications. |
| `MobileMCP/LocationTools.swift` | CoreLocation permission and one-shot location support. |
| `MobileMCP/ContactsTools.swift` | Contacts permission and name search. |
| `MobileMCP/CalendarTools.swift` | EventKit calendar listing, event search, and event creation. |
| `MobileMCP/FileTools.swift` | Sandboxed Documents file listing, reading, and writing. |

## Manual verification checklist

After building on macOS or a physical iPhone:

1. Start the server, confirm `GET /health` returns `{"status":"healthy","version":"1.0.0"}`.
2. Send an unauthenticated `POST /mcp` and confirm `401 Unauthorized`.
3. Send `initialize`, `tools/list`, and `tools/call` for `ios_device_info` and confirm 13 tools are listed and the untrusted warning is present on data results.
4. Call `ios_set_clipboard`, then `ios_get_clipboard`, and paste into another app to verify.
5. Call `ios_list_files`, `ios_write_file`, and `ios_read_file` for a relative path, then confirm a `../` path is rejected.
6. Call location, contacts, and calendar tools and confirm the permission prompts appear and results are returned or clearly denied.
7. Move the app to the background and confirm the endpoint stops responding as iOS suspends the app, then resume and restart the server if needed.
