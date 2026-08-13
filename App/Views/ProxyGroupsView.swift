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
    @AppStorage("favorite-proxy-nodes") private var favoriteProxyNodesData = "[]"
    let groupName: String
    @State private var searchText = ""
    @State private var favoritesOnly = false

    private var group: MihomoProxyGroup? {
        tunnelController.proxyGroups.first { $0.name == groupName }
    }

    private var nodes: [MihomoProxyNode] {
        (group?.nodes ?? []).filter { node in
            (!favoritesOnly || favoriteKeys.contains(favoriteKey(node.name)))
                && (searchText.isEmpty
                    || node.name.localizedCaseInsensitiveContains(searchText)
                    || node.type.localizedCaseInsensitiveContains(searchText))
        }
    }

    private var favoriteKeys: Set<String> {
        guard let data = favoriteProxyNodesData.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data)
        else {
            return []
        }
        return Set(values)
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
                        HStack(spacing: 5) {
                            Text(node.name)
                                .foregroundStyle(.primary)
                            if favoriteKeys.contains(favoriteKey(node.name)) {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                                    .accessibilityLabel("已收藏")
                            }
                        }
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
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    toggleFavorite(node.name)
                } label: {
                    Label(
                        favoriteKeys.contains(favoriteKey(node.name)) ? "取消收藏" : "收藏",
                        systemImage: favoriteKeys.contains(favoriteKey(node.name))
                            ? "star.slash"
                            : "star"
                    )
                }
                .tint(.yellow)
            }
        }
        .navigationTitle(groupName)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索节点")
        .refreshable {
            await tunnelController.refreshProxyGroups()
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Toggle(isOn: $favoritesOnly) {
                    Label("只看收藏", systemImage: favoritesOnly ? "star.fill" : "star")
                }
                .toggleStyle(.button)
            }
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

    private func favoriteKey(_ nodeName: String) -> String {
        "\(groupName)\u{0}\(nodeName)"
    }

    private func toggleFavorite(_ nodeName: String) {
        var keys = favoriteKeys
        let key = favoriteKey(nodeName)
        if keys.remove(key) == nil {
            keys.insert(key)
        }
        guard let data = try? JSONEncoder().encode(keys.sorted()) else { return }
        favoriteProxyNodesData = String(decoding: data, as: UTF8.self)
    }
}
