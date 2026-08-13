import SwiftUI

struct ConfigurationView: View {
    var body: some View {
        ContentUnavailableView(
            "还没有配置",
            systemImage: "doc.badge.plus",
            description: Text("导入和编译流程完成后，配置会在这里集中管理。")
        )
        .navigationTitle("配置")
    }
}
