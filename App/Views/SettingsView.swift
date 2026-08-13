import AppCore
import SwiftUI

struct SettingsView: View {
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue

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
            }

            Section("扩展内存预算") {
                LabeledContent("正常目标", value: "32 MiB")
                LabeledContent("硬上限", value: "50 MiB")
            }
        }
        .navigationTitle("设置")
    }
}
