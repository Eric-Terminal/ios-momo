import AppCore
import SwiftUI

struct OverviewView: View {
    @Environment(TunnelController.self) private var tunnelController
    @Environment(ConfigurationController.self) private var configurationController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue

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

                if tunnelController.status == .connected {
                    Button("断开连接", role: .destructive) {
                        tunnelController.disconnect()
                    }
                } else if tunnelController.status == .unavailable {
                    Button("安装 VPN 配置") {
                        Task {
                            await tunnelController.installConfiguration()
                        }
                    }
                } else if tunnelController.status == .disconnected,
                          let generation = configurationController.activeGeneration,
                          let stack = ProxyStack(rawValue: selectedStack)
                {
                    Button("连接") {
                        tunnelController.connect(generation: generation, stack: stack)
                    }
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
                LabeledContent(
                    "代理栈",
                    value: ProxyStack(rawValue: selectedStack)?.displayName ?? "System"
                )
                if configurationController.isBusy {
                    ProgressView("正在编译")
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
        .navigationTitle("Clash Verge")
        .refreshable {
            await tunnelController.reload()
        }
    }

    private var statusDetail: String {
        switch tunnelController.status {
        case .unavailable:
            "安装系统 VPN 配置后才能由 Network Extension 接管流量"
        case .invalid:
            "请检查签名、权限与扩展配置"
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
}
