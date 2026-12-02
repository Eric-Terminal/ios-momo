import MihomoKit
import RuntimeCore
import SwiftUI

struct OverviewView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(TunnelController.self) private var tunnelController
    @Environment(ConfigurationController.self) private var configurationController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue
    @State private var isRestarting = false

    private struct StackOverviewState: Equatable {
        let primaryTitle: String
        let pendingTargetTitle: String?
    }

    private var preferredStack: ProxyStack {
        ProxyStack(rawValue: selectedStack) ?? .system
    }

    private var stackOverviewState: StackOverviewState {
        // 保持字段标题恒定，未连接时展示所选协议栈，连接后若所选栈变更则温和提示待重连目标。
        let preferred = preferredStack
        guard let runningStack = tunnelController.runningStack else {
            return StackOverviewState(
                primaryTitle: preferred.displayName,
                pendingTargetTitle: nil
            )
        }
        let runningTitle = ProxyStack(rawValue: runningStack)?.displayName ?? runningStack
        let pendingTitle = runningStack == preferred.rawValue ? nil : preferred.displayName
        return StackOverviewState(
            primaryTitle: runningTitle,
            pendingTargetTitle: pendingTitle
        )
    }

    private var stateTransitionAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(duration: 0.32, bounce: 0.0)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(statusColor)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(tunnelController.status.title)
                            .font(.title3.weight(.semibold))
                        Text(statusDetail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)

                if isRestarting {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在重新连接…")
                            .foregroundStyle(.secondary)
                    }
                } else if tunnelController.status == .connected {
                    Button("断开连接", role: .destructive) {
                        tunnelController.disconnect()
                    }
                    if let generation = configurationController.activeGeneration {
                        Button("重新连接") {
                            let stack = preferredStack
                            Task {
                                await restartTunnel(generation: generation, stack: stack)
                            }
                        }
                        .disabled(configurationController.isBusy)
                    }
                } else if tunnelController.status == .unavailable {
                    Button("安装 VPN 配置") {
                        let stack = preferredStack
                        Task {
                            await tunnelController.installConfiguration(stack: stack)
                        }
                    }
                } else if tunnelController.status == .disconnected,
                          let generation = configurationController.activeGeneration
                {
                    Button("连接") {
                        tunnelController.connect(generation: generation, stack: preferredStack)
                    }
                    .disabled(configurationController.isBusy)
                }
            }

            if let lastError = tunnelController.lastError {
                Section("最近错误") {
                    Text(lastError)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            Section("运行配置") {
                LabeledContent(
                    "当前配置",
                    value: configurationController.selectedProfile?.name ?? "尚未加载"
                )
                LabeledContent("协议栈") {
                    if let pendingTargetTitle = stackOverviewState.pendingTargetTitle {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(stackOverviewState.primaryTitle)
                                .foregroundStyle(.secondary)
                            Text("重连后切换至 \(pendingTargetTitle)")
                                .font(.caption)
                                .foregroundStyle(.tint)
                        }
                    } else {
                        Text(stackOverviewState.primaryTitle)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker(
                    "代理模式",
                    selection: Binding(
                        get: {
                            MihomoTunnelMode(rawValue: tunnelController.metrics?.mode ?? "")
                                ?? .rule
                        },
                        set: { mode in
                            Task { await tunnelController.setMode(mode) }
                        }
                    )
                ) {
                    ForEach(MihomoTunnelMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(tunnelController.status != .connected)
                if configurationController.isBusy {
                    ProgressView("正在编译")
                }
            }

            if let metrics = tunnelController.metrics {
                Section("Core 状态") {
                    LabeledContent(
                        "扩展占用",
                        value: formatBytes(Int64(metrics.physicalFootprintBytes ?? metrics.rssBytes))
                    )
                    LabeledContent("Go Heap", value: formatBytes(Int64(metrics.heapAllocBytes)))
                    LabeledContent("数据路径", value: dataPathName(metrics.dataPath))
                    LabeledContent("活动连接", value: "\(metrics.activeConnections)")
                    LabeledContent("累计上传", value: formatBytes(metrics.uploadTotal))
                    LabeledContent("累计下载", value: formatBytes(metrics.downloadTotal))
                    if let droppedToCore = metrics.bridgeDroppedToCore,
                       let droppedToFlow = metrics.bridgeDroppedToFlow,
                       droppedToCore + droppedToFlow > 0
                    {
                        LabeledContent(
                            "桥接丢包",
                            value: "入 \(droppedToCore) / 出 \(droppedToFlow)"
                        )
                    }
                }
            }

            if let configurationError = configurationController.lastError {
                Section("配置错误") {
                    Text(configurationError)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .animation(stateTransitionAnimation, value: stackOverviewState)
        .animation(stateTransitionAnimation, value: isRestarting)
        .navigationTitle("Clash Verge")
        .refreshable {
            await tunnelController.reload()
            await tunnelController.refreshMetrics()
        }
        .task(id: tunnelController.status) {
            while !Task.isCancelled, tunnelController.status == .connected {
                await tunnelController.refreshMetrics()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func restartTunnel(generation: String, stack: ProxyStack) async {
        guard !isRestarting else { return }
        isRestarting = true
        defer { isRestarting = false }

        await tunnelController.restart(generation: generation, stack: stack)
        while !Task.isCancelled,
              tunnelController.status == .connecting || tunnelController.status == .disconnecting
        {
            try? await Task.sleep(for: .milliseconds(150))
        }
        if tunnelController.status == .connected {
            await tunnelController.refreshMetrics()
        }
    }

    private var statusDetail: String {
        switch tunnelController.status {
        case .unavailable:
            "安装系统 VPN 配置后才能由 Network Extension 接管流量"
        case .invalid:
            "请检查签名、权限与扩展配置"
        case .reasserting:
            "底层网络正在切换，Tunnel 会在可用后恢复路由"
        default:
            "Packet Tunnel Extension 与主界面分别运行"
        }
    }

    private var statusSymbol: String {
        tunnelController.status == .connected ? "checkmark.shield.fill" : "shield.lefthalf.filled"
    }

    private var statusColor: Color {
        tunnelController.status == .connected ? .green : .secondary
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    private func dataPathName(_ value: String?) -> String {
        switch value {
        case "direct-utun": "utun 直连"
        case "packet-flow": "PacketFlow 兼容桥"
        default: "未知"
        }
    }
}
