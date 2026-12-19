import Foundation

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

struct HTTPResponse {
    let status: Int
    let headers: [String: String]
    let body: Data?

    static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> HTTPResponse {
        var merged = headers
        merged["Content-Type"] = "application/json"
        let data =
            (try? JSONSerialization.data(withJSONObject: object, options: []))
                ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: merged, body: data)
    }

    static func empty(status: Int, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: nil)
    }
}

@MainActor
final class MCPRouter {
    static let shared = MCPRouter()

    private init() {}

    func handle(request: HTTPRequest, expectedToken: String) async -> HTTPResponse {
        let path = URLComponents(string: request.path)?.path ?? request.path
        if path == "/health" {
            guard request.method == "GET" else {
                return methodNotAllowed(allowed: "GET")
            }
            return HTTPResponse.json([
                "status": "healthy",
                "version": appVersion(),
            ])
        }
        guard path == "/mcp" else {
            return HTTPResponse.json(["error": "not found"], status: 404)
        }
        guard request.method == "POST" else {
            return methodNotAllowed(allowed: "POST")
        }
        guard let authorization = request.header("authorization"),
              authorization == "Bearer \(expectedToken)" else {
            return HTTPResponse.json(
                ["error": "unauthorized"],
                status: 401,
                headers: ["WWW-Authenticate": "Bearer"]
            )
        }
        return await handleMCP(body: request.body)
    }

    private func methodNotAllowed(allowed: String) -> HTTPResponse {
        HTTPResponse.json(
            ["error": "method not allowed"],
            status: 405,
            headers: ["Allow": allowed]
        )
    }

    private func handleMCP(body: Data) async -> HTTPResponse {
        guard !body.isEmpty,
              let parsed = try? JSONSerialization.jsonObject(with: body),
              let object = parsed as? JSONObject else {
            return jsonRPCError(id: NSNull(), code: -32700, message: "Parse error", status: 400)
        }
        let idValue = object["id"]
        guard idValue != nil else {
            return HTTPResponse.empty(status: 202)
        }
        let responseId: Any = idValue ?? NSNull()
        guard let method = object["method"] as? String, !method.isEmpty else {
            return jsonRPCError(id: responseId, code: -32600, message: "Invalid Request")
        }
        let params = object["params"] as? JSONObject ?? [:]

        switch method {
        case "initialize":
            let requested = (params["protocolVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let supported = ["2024-11-05", "2025-03-26", "2025-06-18"]
            let version = requested.flatMap { supported.contains($0) ? $0 : nil } ?? "2025-06-18"
            return jsonRPCResult(
                id: responseId,
                result: [
                    "protocolVersion": version,
                    "capabilities": [
                        "tools": [
                            "listChanged": false,
                        ],
                    ],
                    "serverInfo": [
                        "name": "MobileMCP iOS",
                        "version": appVersion(),
                    ],
                ]
            )
        case "notifications/initialized":
            return jsonRPCResult(id: responseId, result: [:])
        case "ping":
            return jsonRPCResult(id: responseId, result: [:])
        case "tools/list":
            let tools = ToolExecutor.shared.toolList()
            return jsonRPCResult(id: responseId, result: ["tools": tools])
        case "tools/call":
            guard let name = params["name"] as? String, !name.isEmpty else {
                return jsonRPCError(id: responseId, code: -32602, message: "Invalid params: tool name required")
            }
            let arguments = params["arguments"] as? JSONObject ?? [:]
            let result = await ToolExecutor.shared.execute(name: name, arguments: arguments)
            return jsonRPCResult(id: responseId, result: result.jsonObject)
        default:
            return jsonRPCError(id: responseId, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func jsonRPCResult(id: Any, result: JSONObject) -> HTTPResponse {
        HTTPResponse.json([
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ])
    }

    private func jsonRPCError(
        id: Any,
        code: Int,
        message: String,
        status: Int = 200
    ) -> HTTPResponse {
        HTTPResponse.json(
            [
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": code,
                    "message": message,
                ],
            ],
            status: status
        )
    }
}

func appVersion() -> String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
}
