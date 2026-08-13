import SwiftUI

struct OverviewView: View {
    @Environment(TunnelController.self) private var tunnelController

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
                LabeledContent("当前配置", value: "尚未导入")
                LabeledContent("代理栈", value: "System")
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
