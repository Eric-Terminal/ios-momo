import AppCore
import MihomoKit
import SwiftUI

struct LogsView: View {
    @Environment(TunnelController.self) private var tunnelController
    @State private var searchText = ""
    @State private var level = "全部"

    private let levels = ["全部", "debug", "info", "warning", "error"]

    private var filteredLogs: [MihomoLogEntry] {
        tunnelController.logs.logs.filter { entry in
            (level == "全部" || entry.level == level)
                && (searchText.isEmpty || entry.message.localizedCaseInsensitiveContains(searchText))
        }
    }

    private var exportedDiagnostics: String {
        let lines = filteredLogs.map { entry in
            "[\(entry.timestamp)] [\(entry.level.uppercased())] \(entry.message)"
        }
        return DiagnosticRedactor.redact(lines.joined(separator: "\n"))
    }

    var body: some View {
        Group {
            if tunnelController.status != .connected {
                ContentUnavailableView(
                    "日志缓冲区未启动",
                    systemImage: "text.alignleft",
                    description: Text("Core 运行期间最多保留最近 500 条日志。")
                )
            } else {
                List(filteredLogs) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.level.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(levelColor(entry.level))
                            Spacer()
                            Text(entry.timestamp)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("日志")
        .searchable(text: $searchText, prompt: "搜索日志")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ShareLink(
                    item: exportedDiagnostics,
                    subject: Text("Clash Verge iOS 脱敏日志")
                ) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(filteredLogs.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Picker("级别", selection: $level) {
                    ForEach(levels, id: \.self, content: Text.init)
                }
            }
        }
        .refreshable {
            await tunnelController.refreshLogs()
        }
        .task(id: tunnelController.status) {
            if tunnelController.status == .connected {
                await tunnelController.refreshLogs()
            }
        }
    }

    private func levelColor(_ value: String) -> Color {
        switch value {
        case "error": .red
        case "warning": .orange
        case "debug": .secondary
        default: .blue
        }
    }
}
