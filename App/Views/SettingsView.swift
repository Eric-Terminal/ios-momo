import RuntimeCore
import SwiftUI

struct SettingsView: View {
    @Environment(TunnelController.self) private var tunnelController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue
    @AppStorage("proxy-test-url") private var testURL = "https://www.gstatic.com/generate_204"
    @AppStorage("proxy-test-timeout") private var testTimeoutMilliseconds = 5_000
    @AppStorage("app-appearance") private var appearance = AppAppearance.system.rawValue

    var body: some View {
        Form {
            Section("TUN 协议栈") {
                Picker("协议栈", selection: $selectedStack) {
                    ForEach(ProxyStack.allCases) { stack in
                        Text(stack.displayName).tag(stack.rawValue)
                    }
                }

                if let stack = ProxyStack(rawValue: selectedStack), stack != .system {
                    Label(stack.riskDescription, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                Toggle(
                    "按需连接",
                    isOn: Binding(
                        get: { tunnelController.isOnDemandEnabled },
                        set: { enabled in
                            guard let stack = ProxyStack(rawValue: selectedStack) else { return }
                            Task {
                                await tunnelController.setOnDemandEnabled(enabled, stack: stack)
                            }
                        }
                    )
                )
                .disabled(tunnelController.status == .loading || tunnelController.status == .unavailable)
                Text("启用后，系统会在应用发起网络连接时自动建立 VPN。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("扩展内存预算") {
                LabeledContent("正常目标", value: "32 MiB")
                LabeledContent("硬上限", value: "50 MiB")
            }

            Section("界面") {
                Picker("外观", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { value in
                        Text(value.title).tag(value.rawValue)
                    }
                }
            }

            Section("节点测速") {
                TextField("测速地址", text: $testURL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Stepper(
                    "超时：\(testTimeoutMilliseconds / 1_000) 秒",
                    value: $testTimeoutMilliseconds,
                    in: 1_000 ... 30_000,
                    step: 1_000
                )
                Text("测速请求会通过被测节点访问上面的地址。整组测速最多同时测试四个节点。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
        .onChange(of: selectedStack) { _, value in
            guard let stack = ProxyStack(rawValue: value) else { return }
            Task { await tunnelController.updateDefaultStack(stack) }
        }
    }
}
