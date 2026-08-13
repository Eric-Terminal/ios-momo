import MihomoKit
import SwiftUI

struct ProxyGroupsView: View {
    @Environment(TunnelController.self) private var tunnelController
    @State private var searchText = ""

    private var filteredGroups: [MihomoProxyGroup] {
        tunnelController.proxyGroups.filter { group in
            searchText.isEmpty
                || group.name.localizedCaseInsensitiveContains(searchText)
                || group.now.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        Group {
            if tunnelController.status != .connected {
                ContentUnavailableView(
                    "代理核心未连接",
                    systemImage: "bolt.slash",
                    description: Text("连接 Packet Tunnel 后可以查看并切换代理组。")
                )
            } else if filteredGroups.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List(filteredGroups) { group in
                    NavigationLink {
                        ProxyGroupDetailView(groupName: group.name)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(group.name)
                                    .font(.headline)
                                Spacer()
                                Text(group.type)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(group.now)
                                .font(.subheadline)
                                .foregroundStyle(.tint)
                            if group.truncated {
                                Text("节点较多，扩展只返回前 512 项")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .navigationTitle("代理")
        .searchable(text: $searchText, prompt: "搜索代理组或当前节点")
        .refreshable {
            await tunnelController.refreshProxyGroups()
        }
        .task(id: tunnelController.status) {
            if tunnelController.status == .connected {
                await tunnelController.refreshProxyGroups()
            }
        }
    }
}

private struct ProxyGroupDetailView: View {
    @Environment(TunnelController.self) private var tunnelController
    @AppStorage("proxy-test-url") private var testURL = "https://www.gstatic.com/generate_204"
    @AppStorage("proxy-test-timeout") private var testTimeoutMilliseconds = 5_000
    let groupName: String
    @State private var searchText = ""

    private var group: MihomoProxyGroup? {
        tunnelController.proxyGroups.first { $0.name == groupName }
    }

    private var nodes: [MihomoProxyNode] {
        (group?.nodes ?? []).filter { node in
            searchText.isEmpty
                || node.name.localizedCaseInsensitiveContains(searchText)
                || node.type.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        List(nodes) { node in
            Button {
                Task {
                    await tunnelController.selectProxy(groupName: groupName, proxyName: node.name)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: node.name == group?.now ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(
                            node.name == group?.now ? Color.accentColor : Color.secondary
                        )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(node.name)
                            .foregroundStyle(.primary)
                        Text(node.type)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if tunnelController.isTestingProxy(
                        groupName: groupName,
                        proxyName: node.name
                    ) {
                        ProgressView()
                            .controlSize(.small)
                    } else if node.delay > 0 {
                        Text("\(node.delay) ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(node.alive ? .green : .red)
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(group?.selectable != true)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    Task {
                        await tunnelController.testProxy(
                            groupName: groupName,
                            proxyName: node.name,
                            testURL: testURL,
                            timeoutMilliseconds: Int32(testTimeoutMilliseconds)
                        )
                    }
                } label: {
                    Label("测速", systemImage: "gauge.with.dots.needle.33percent")
                }
                .tint(.blue)
            }
        }
        .navigationTitle(groupName)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索节点")
        .refreshable {
            await tunnelController.refreshProxyGroups()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task {
                        await tunnelController.testProxyGroup(
                            groupName: groupName,
                            testURL: testURL,
                            timeoutMilliseconds: Int32(testTimeoutMilliseconds)
                        )
                    }
                } label: {
                    if tunnelController.testingProxyGroupNames.contains(groupName) {
                        ProgressView()
                    } else {
                        Label("全部测速", systemImage: "gauge.with.dots.needle.50percent")
                    }
                }
                .disabled(tunnelController.testingProxyGroupNames.contains(groupName))
            }
        }
    }
}
