import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: ServerViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(model.statusText)
                            .foregroundStyle(statusColor)
                            .multilineTextAlignment(.trailing)
                    }
                    Button(model.isRunning ? "Stop server" : "Start server") {
                        if model.isRunning {
                            model.stop()
                        } else {
                            model.start()
                        }
                    }
                    TextField("Port", text: $model.portText)
                        .keyboardType(.numberPad)
                        .disabled(model.isRunning)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Bearer token")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Token", text: $model.token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.footnote, design: .monospaced))
                            .disabled(model.isRunning)
                        Button("Generate new token") {
                            model.regenerateToken()
                        }
                    }
                    if model.isRunning {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("MCP endpoint (same Wi-Fi)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(model.endpointURL)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                            Button("Copy endpoint") {
                                model.copyEndpoint()
                            }
                        }
                    }
                }

                Section("iOS limitations") {
                    Text("This app runs a local MCP server only while MobileMCP is open. iOS does not allow third-party apps to inspect or control other apps, so screen capture, touch injection, app launching, shell commands, and cross-app accessibility tools are not available. Permission-gated tools prompt the first time they run.")
                        .font(.footnote)
                    Text("Use the bearer token above as Authorization: Bearer <token> on POST /mcp. GET /health is unauthenticated.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Available tools") {
                    ForEach(model.toolNames, id: \.self) { name in
                        Text(name)
                            .font(.system(.footnote, design: .monospaced))
                    }
                }

                if !model.logs.isEmpty {
                    Section("Recent log") {
                        ForEach(0..<min(model.logs.count, 20), id: \.self) { index in
                            Text(model.logs[index])
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle("MobileMCP")
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .running:
            return .green
        case .starting:
            return .orange
        case .error(_):
            return .red
        case .stopped:
            return .secondary
        }
    }
}
