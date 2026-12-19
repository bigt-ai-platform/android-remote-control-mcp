import Darwin
import Foundation
import Security
import SwiftUI
import UIKit

enum KeychainStore {
    private static let service = "com.danielealbano.mobilemcp"
    private static let account = "bearer-token"

    static func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func saveToken(_ token: String) -> Bool {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updates: [String: Any] = [
            kSecValueData as String: data,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addition = query
            addition[kSecValueData as String] = data
            addition[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addition as CFDictionary, nil) == errSecSuccess
        }
        return updateStatus == errSecSuccess
    }
}

@MainActor
final class ServerViewModel: ObservableObject {
    enum ServerState {
        case stopped
        case starting
        case running
        case error(String)
    }

    @Published var portText: String
    @Published var token: String
    @Published var status: ServerState = .stopped
    @Published var logs: [String] = []

    private let server = HTTPServer()

    var isRunning: Bool {
        if case .running = status {
            return true
        }
        return false
    }

    var statusText: String {
        switch status {
        case .stopped:
            return "Stopped"
        case .starting:
            return "Starting"
        case .running:
            return "Running"
        case .error(let message):
            return "Error: \(message)"
        }
    }

    var endpointURL: String {
        let host = localIPv4Address() ?? "<phone-ip>"
        return "http://\(host):\(portText)/mcp"
    }

    var toolNames: [String] {
        ToolExecutor.shared.toolList().compactMap { $0["name"] as? String }
    }

    init() {
        let defaults = UserDefaults.standard
        let savedPort = defaults.integer(forKey: "port")
        portText = String(savedPort == 0 ? 8080 : savedPort)
        if let savedToken = KeychainStore.loadToken(), !savedToken.isEmpty {
            token = savedToken
        } else {
            let generated = ServerViewModel.randomToken()
            token = generated
            KeychainStore.saveToken(generated)
        }
    }

    func start() {
        guard let port = UInt16(portText), port > 0 else {
            status = .error("Port must be between 1 and 65535")
            return
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            status = .error("Bearer token is required")
            return
        }
        UserDefaults.standard.set(Int(port), forKey: "port")
        KeychainStore.saveToken(trimmedToken)
        status = .starting
        logs.removeAll()
        do {
            try server.start(
                port: port,
                token: trimmedToken,
                onStatus: { [weak self] value in
                    Task { @MainActor in
                        self?.applyStatus(value)
                    }
                },
                onLog: { [weak self] line in
                    Task { @MainActor in
                        self?.appendLog(line)
                    }
                }
            )
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    func stop() {
        server.stop()
        status = .stopped
    }

    func regenerateToken() {
        let wasRunning = isRunning
        if wasRunning {
            stop()
        }
        let generated = ServerViewModel.randomToken()
        token = generated
        KeychainStore.saveToken(generated)
        if wasRunning {
            start()
        }
    }

    func copyEndpoint() {
        UIPasteboard.general.string = endpointURL
        appendLog("Copied endpoint URL")
    }

    private func applyStatus(_ value: String) {
        if value == "running" {
            status = .running
        } else if value.hasPrefix("error:") {
            let message = String(value.dropFirst("error:".count)).trimmingCharacters(in: .whitespaces)
            status = .error(message)
        }
    }

    private func appendLog(_ line: String) {
        logs.insert(line, at: 0)
        if logs.count > 50 {
            logs.removeLast(logs.count - 50)
        }
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func localIPv4Address() -> String? {
        var preferred: String?
        var fallback: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return nil
        }
        defer {
            if let ifaddr {
                freeifaddrs(ifaddr)
            }
        }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let flags = current.pointee.ifa_flags
            if (flags & UInt32(IFF_UP)) != 0,
               (flags & UInt32(IFF_LOOPBACK)) == 0,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let value = String(cString: hostname)
                    if !value.isEmpty {
                        let interfaceName = String(cString: current.pointee.ifa_name)
                        if interfaceName.hasPrefix("en") {
                            preferred = value
                            break
                        }
                        if fallback == nil {
                            fallback = value
                        }
                    }
                }
            }
            pointer = current.pointee.ifa_next
        }
        return preferred ?? fallback
    }
}
