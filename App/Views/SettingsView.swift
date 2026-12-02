import RuntimeCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(TunnelController.self) private var tunnelController
    @Environment(ConfigurationController.self) private var configurationController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue
    @AppStorage("proxy-test-url") private var testURL = "https://www.gstatic.com/generate_204"
    @AppStorage("proxy-test-timeout") private var testTimeoutMilliseconds = 5_000
    @AppStorage("app-appearance") private var appearance = AppAppearance.system.rawValue
    @State private var applyingStack: ProxyStack?

    private enum PendingStackBannerState: Equatable {
        case hidden
        case pending(runningDisplayName: String, target: ProxyStack)
        case applying(target: ProxyStack)

        var isApplying: Bool {
            if case .applying = self {
                return true
            }
            return false
        }
    }

    private var currentStack: ProxyStack {
        ProxyStack(rawValue: selectedStack) ?? .system
    }

    private var pendingStackBannerState: PendingStackBannerState {
        // 重连过渡期 runningStack 会短暂置空，需锁定目标栈保持操作行在位，直至新会话指标就绪后再收起。
        if let applyingStack {
            return .applying(target: applyingStack)
        }
        guard let runningStack = tunnelController.runningStack,
              runningStack != currentStack.rawValue
        else {
            return .hidden
        }
        let runningDisplayName = ProxyStack(rawValue: runningStack)?.displayName ?? runningStack
        return .pending(runningDisplayName: runningDisplayName, target: currentStack)
    }

    private var stateTransitionAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(duration: 0.32, bounce: 0.0)
    }

    var body: some View {
        Form {
            Section {
                Picker("协议栈", selection: $selectedStack) {
                    ForEach(ProxyStack.allCases) { stack in
                        Text(stack.displayName).tag(stack.rawValue)
                    }
                }
                .disabled(applyingStack != nil)

                if pendingStackBannerState != .hidden {
                    pendingStackRow(for: pendingStackBannerState)
                        .transition(
                            reduceMotion
                                ? AnyTransition.opacity
                                : AnyTransition.opacity.combined(with: .move(edge: .top))
                        )
                }
            } header: {
                Text("TUN 协议栈")
            } footer: {
                stackFooter(for: currentStack)
            }

            Section {
                Toggle(
                    "按需连接",
                    isOn: Binding(
                        get: { tunnelController.isOnDemandEnabled },
                        set: { enabled in
                            let stack = currentStack
                            Task {
                                await tunnelController.setOnDemandEnabled(enabled, stack: stack)
                            }
                        }
                    )
                )
                .disabled(
                    tunnelController.status == .loading
                        || tunnelController.status == .unavailable
                        || applyingStack != nil
                )
            } footer: {
                Text("启用后，系统会在应用发起网络连接时自动建立 VPN。")
            }

            Section {
                LabeledContent("正常目标", value: "32 MiB")
                    .monospacedDigit()
                LabeledContent("硬上限", value: "50 MiB")
                    .monospacedDigit()
            } header: {
                Text("扩展内存预算")
            } footer: {
                Text("Packet Tunnel 运行在受限的系统网络扩展进程中，超出 50 MiB 会被系统直接终止。")
            }

            Section("界面") {
                Picker("外观", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { value in
                        Text(value.title).tag(value.rawValue)
                    }
                }
            }

            Section {
                TextField("测速地址", text: $testURL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Stepper(
                    value: $testTimeoutMilliseconds,
                    in: 1_000 ... 30_000,
                    step: 1_000
                ) {
                    Text("超时：\(testTimeoutMilliseconds / 1_000) 秒")
                        .monospacedDigit()
                }
            } header: {
                Text("节点测速")
            } footer: {
                Text("测速请求会通过被测节点访问上述地址，整组测速最多并发测试四个节点。")
            }
        }
        .animation(stateTransitionAnimation, value: pendingStackBannerState)
        .animation(stateTransitionAnimation, value: selectedStack)
        .navigationTitle("设置")
        .task(id: tunnelController.status) {
            await tunnelController.refreshMetrics()
        }
        .onChange(of: selectedStack) { _, value in
            guard let stack = ProxyStack(rawValue: value) else { return }
            Task { await tunnelController.updateDefaultStack(stack) }
        }
    }

    @ViewBuilder
    private func stackFooter(for stack: ProxyStack) -> some View {
        if stack.hasHighMemoryRisk {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(stack.riskDescription)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("高内存风险：\(stack.riskDescription)")
        } else {
            Text(stack.riskDescription)
        }
    }

    @ViewBuilder
    private func pendingStackRow(for state: PendingStackBannerState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.body)
                .foregroundStyle(state.isApplying ? Color.secondary : Color.accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                switch state {
                case .hidden:
                    EmptyView()
                case let .pending(runningDisplayName, target):
                    Text("当前运行 \(runningDisplayName)")
                        .font(.subheadline.weight(.medium))
                    Text("重新连接后切换至 \(target.displayName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                case let .applying(target):
                    Text("正在重新连接…")
                        .font(.subheadline.weight(.medium))
                    Text("正在切换至 \(target.displayName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .contentTransition(.opacity)

            Spacer(minLength: 8)

            switch state {
            case .hidden:
                EmptyView()
            case let .pending(_, target):
                if let generation = configurationController.activeGeneration {
                    Button("重新连接") {
                        Task {
                            await applyStackByRestarting(target, generation: generation)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .layoutPriority(1)
                    .disabled(configurationController.isBusy)
                    .accessibilityHint("重新建立 VPN 连接以应用 \(target.displayName) 协议栈")
                }
            case .applying:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在重新连接")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func applyStackByRestarting(_ stack: ProxyStack, generation: String) async {
        guard applyingStack == nil else { return }
        applyingStack = stack
        defer { applyingStack = nil }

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
}
