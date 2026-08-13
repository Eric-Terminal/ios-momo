import MihomoKit
import SwiftUI

struct RulesView: View {
    private enum Content: String, CaseIterable, Identifiable {
        case rules = "规则"
        case providers = "Provider"

        var id: Self { self }
    }

    @Environment(TunnelController.self) private var tunnelController
    @State private var searchText = ""
    @State private var content = Content.rules

    private var filteredRules: [MihomoRule] {
        tunnelController.rules.rules.filter { rule in
            searchText.isEmpty
                || rule.type.localizedCaseInsensitiveContains(searchText)
                || rule.payload.localizedCaseInsensitiveContains(searchText)
                || rule.outbound.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var filteredProviders: [MihomoRuleProvider] {
        tunnelController.ruleProviders.providers.filter { provider in
            searchText.isEmpty
                || provider.name.localizedCaseInsensitiveContains(searchText)
                || provider.behavior.localizedCaseInsensitiveContains(searchText)
                || provider.vehicleType.localizedCaseInsensitiveContains(searchText)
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
                    if content == .rules {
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
                    } else if filteredProviders.isEmpty {
                        ContentUnavailableView(
                            searchText.isEmpty ? "没有规则 Provider" : "没有匹配的 Provider",
                            systemImage: "shippingbox"
                        )
                    } else {
                        ForEach(filteredProviders) { provider in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(provider.name)
                                    .font(.headline)
                                HStack {
                                    Text(provider.behavior)
                                    Text(provider.vehicleType)
                                    Spacer()
                                    Text("\(provider.count) 条")
                                        .monospacedDigit()
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("规则")
        .searchable(text: $searchText, prompt: "搜索当前页")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("内容", selection: $content) {
                    ForEach(Content.allCases) { value in
                        Text(value.rawValue).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
            }
        }
        .refreshable {
            if content == .rules {
                await tunnelController.refreshRules(offset: Int32(tunnelController.rules.offset))
            } else {
                await tunnelController.refreshRuleProviders()
            }
        }
        .task(id: "\(tunnelController.status)-\(content.rawValue)") {
            if tunnelController.status == .connected {
                if content == .rules {
                    await tunnelController.refreshRules()
                } else {
                    await tunnelController.refreshRuleProviders()
                }
            }
        }
    }
}
