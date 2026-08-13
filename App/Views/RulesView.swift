import MihomoKit
import SwiftUI

struct RulesView: View {
    @Environment(TunnelController.self) private var tunnelController
    @State private var searchText = ""

    private var filteredRules: [MihomoRule] {
        tunnelController.rules.rules.filter { rule in
            searchText.isEmpty
                || rule.type.localizedCaseInsensitiveContains(searchText)
                || rule.payload.localizedCaseInsensitiveContains(searchText)
                || rule.outbound.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        Group {
            if tunnelController.status != .connected {
                ContentUnavailableView(
                    "规则尚不可用",
                    systemImage: "list.bullet.rectangle",
                    description: Text("连接后按页读取 Core 中实际生效的规则。")
                )
            } else {
                List {
                    ForEach(filteredRules) { rule in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("#\(rule.index)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(rule.type)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(rule.outbound)
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                            }
                            if !rule.payload.isEmpty {
                                Text(rule.payload)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if searchText.isEmpty, tunnelController.rules.total > 200 {
                        HStack {
                            Button("上一页") {
                                let offset = max(tunnelController.rules.offset - 200, 0)
                                Task { await tunnelController.refreshRules(offset: Int32(offset)) }
                            }
                            .disabled(tunnelController.rules.offset == 0)
                            Spacer()
                            Text("\(tunnelController.rules.offset + 1)–\(min(tunnelController.rules.offset + tunnelController.rules.rules.count, tunnelController.rules.total)) / \(tunnelController.rules.total)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("下一页") {
                                let offset = tunnelController.rules.offset + tunnelController.rules.rules.count
                                Task { await tunnelController.refreshRules(offset: Int32(offset)) }
                            }
                            .disabled(
                                tunnelController.rules.offset + tunnelController.rules.rules.count
                                    >= tunnelController.rules.total
                            )
                        }
                    }
                }
            }
        }
        .navigationTitle("规则")
        .searchable(text: $searchText, prompt: "搜索当前页")
        .refreshable {
            await tunnelController.refreshRules(offset: Int32(tunnelController.rules.offset))
        }
        .task(id: tunnelController.status) {
            if tunnelController.status == .connected {
                await tunnelController.refreshRules()
            }
        }
    }
}
