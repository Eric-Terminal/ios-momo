import MihomoKit
import SwiftUI

struct ConnectionsView: View {
    @Environment(TunnelController.self) private var tunnelController
    @State private var searchText = ""
    @State private var confirmsClosingAll = false

    private var filteredConnections: [MihomoConnection] {
        tunnelController.connections.connections.filter { connection in
            searchText.isEmpty
                || connection.destination.localizedCaseInsensitiveContains(searchText)
                || connection.host?.localizedCaseInsensitiveContains(searchText) == true
                || connection.process?.localizedCaseInsensitiveContains(searchText) == true
                || connection.chains.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
        }
    }

    var body: some View {
        Group {
            if tunnelController.status != .connected {
                ContentUnavailableView(
                    "没有活动的代理核心",
                    systemImage: "network.slash",
                    description: Text("连接后，这里会显示当前 TCP 与 UDP 会话。")
                )
            } else if filteredConnections.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "当前没有连接" : "没有匹配的连接",
                    systemImage: "network"
                )
            } else {
                List(filteredConnections) { connection in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(connection.host?.isEmpty == false ? connection.host! : connection.destination)
                            .font(.headline)
                            .lineLimit(1)
                        HStack {
                            Text(connection.network.uppercased())
                            if let chain = connection.chains.last {
                                Text(chain)
                            }
                            Spacer()
                            Text("↑ \(formatBytes(connection.uploadBytes))")
                            Text("↓ \(formatBytes(connection.downloadBytes))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let rule = connection.rule, !rule.isEmpty {
                            Text([rule, connection.rulePayload].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .swipeActions {
                        Button("断开", role: .destructive) {
                            Task {
                                await tunnelController.closeConnection(id: connection.id)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("连接")
        .searchable(text: $searchText, prompt: "域名、进程或代理链")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("全部断开", role: .destructive) {
                    confirmsClosingAll = true
                }
                .disabled(tunnelController.connections.total == 0)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Text("\(tunnelController.connections.total)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .refreshable {
            await tunnelController.refreshConnections()
        }
        .task(id: tunnelController.status) {
            if tunnelController.status == .connected {
                await tunnelController.refreshConnections()
            }
        }
        .confirmationDialog(
            "断开全部活动连接？",
            isPresented: $confirmsClosingAll,
            titleVisibility: .visible
        ) {
            Button("全部断开", role: .destructive) {
                Task { await tunnelController.closeAllConnections() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("现有 TCP 与 UDP 会话会被关闭，应用可能立即重新建立连接。")
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}
