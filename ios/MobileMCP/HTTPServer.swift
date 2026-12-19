import Foundation
import Network

final class HTTPServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.danielealbano.mobilemcp.http")
    private let maxRequestBytes = 4 * 1024 * 1024
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var token = ""
    private var onStatus: ((String) -> Void)?
    private var onLog: ((String) -> Void)?

    func start(
        port: UInt16,
        token: String,
        onStatus: @escaping (String) -> Void,
        onLog: @escaping (String) -> Void
    ) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw StaticToolError("Invalid port \(port)")
        }
        var startError: Error?
        queue.sync {
            cleanupLocked(notify: false)
            self.token = token
            self.onStatus = onStatus
            self.onLog = onLog
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let newListener = try NWListener(using: parameters, on: nwPort)
                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    self.queue.async {
                        switch state {
                        case .ready:
                            self.onStatus?("running")
                            self.onLog?("Listening on port \(port)")
                        case .failed(let error):
                            self.onLog?("Server failed: \(error.localizedDescription)")
                            self.onStatus?("error: \(error.localizedDescription)")
                            self.cleanupLocked(notify: false)
                        case .waiting(let error):
                            self.onLog?("Waiting: \(error.localizedDescription)")
                        case .cancelled:
                            break
                        default:
                            break
                        }
                    }
                }
                newListener.newConnectionHandler = { [weak self] connection in
                    self?.queue.async {
                        self?.accept(connection)
                    }
                }
                self.listener = newListener
                newListener.start(queue: self.queue)
            } catch {
                startError = error
            }
        }
        if let startError {
            throw startError
        }
    }

    func stop() {
        queue.sync {
            cleanupLocked(notify: true)
        }
    }

    private func cleanupLocked(notify: Bool) {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
        if notify {
            onStatus?("stopped")
            onLog?("Server stopped")
        }
    }

    private func accept(_ connection: NWConnection) {
        activeConnections[ObjectIdentifier(connection)] = connection
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            do {
                if let request = try self.parseRequest(accumulated) {
                    self.respond(to: request, on: connection)
                    return
                }
            } catch {
                self.send(HTTPResponse.json(["error": "bad request"], status: 400), on: connection)
                return
            }
            if error != nil || isComplete || accumulated.count > self.maxRequestBytes {
                if accumulated.isEmpty {
                    self.finish(connection)
                    return
                }
                let status = accumulated.count > self.maxRequestBytes ? 413 : 400
                self.send(HTTPResponse.json(["error": "bad request"], status: status), on: connection)
                return
            }
            self.receive(connection, buffer: accumulated)
        }
    }

    private func parseRequest(_ data: Data) throws -> HTTPRequest? {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: delimiter) else {
            if data.count > 64 * 1024 {
                throw StaticToolError("Request headers too large")
            }
            return nil
        }
        let headerData = data.subdata(in: 0..<range.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw StaticToolError("Invalid request headers")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            throw StaticToolError("Missing request line")
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            throw StaticToolError("Invalid request line")
        }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        guard contentLength >= 0, contentLength <= maxRequestBytes else {
            throw StaticToolError("Request body too large")
        }
        let bodyStart = range.upperBound
        guard data.count >= bodyStart + contentLength else {
            return nil
        }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        return HTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func respond(to request: HTTPRequest, on connection: NWConnection) {
        let expectedToken = token
        Task { [weak self] in
            let response = await MCPRouter.shared.handle(request: request, expectedToken: expectedToken)
            self?.queue.async {
                self?.send(response, on: connection)
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        let body = response.body ?? Data()
        var headers = response.headers
        headers["Content-Length"] = "\(body.count)"
        headers["Connection"] = "close"
        if headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/json"
        }
        var head = "HTTP/1.1 \(response.status) \(reasonPhrase(response.status))\r\n"
        for key in headers.keys.sorted() {
            head += "\(key): \(headers[key] ?? "")\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            guard let self else {
                connection.cancel()
                return
            }
            self.queue.async {
                self.finishLocked(connection)
            }
        })
    }

    private func finish(_ connection: NWConnection) {
        queue.async {
            self.finishLocked(connection)
        }
    }

    private func finishLocked(_ connection: NWConnection) {
        connection.cancel()
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
    }

    private func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 500: return "Internal Server Error"
        default: return "Response"
        }
    }
}
