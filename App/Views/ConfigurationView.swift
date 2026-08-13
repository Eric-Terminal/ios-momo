import AppCore
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationView: View {
    @Environment(ConfigurationController.self) private var configurationController
    @State private var showsFileImporter = false
    @State private var showsTextImporter = false
    @State private var showsRemoteImporter = false
    @State private var showsQRCodeScanner = false

    var body: some View {
        List {
            if configurationController.profiles.isEmpty, !configurationController.isBusy {
                ContentUnavailableView(
                    "还没有配置",
                    systemImage: "doc.badge.plus",
                    description: Text("可以导入本地 YAML、粘贴文本或下载订阅。")
                )
            } else {
                ForEach(configurationController.profiles) { profile in
                    NavigationLink {
                        ConfigurationEditorView(profile: profile)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: sourceSymbol(profile.sourceKind))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                Text(profile.lastRefreshedAt ?? profile.updatedAt, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if profile.id == configurationController.selectedProfileID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("当前配置")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("启用") {
                            Task {
                                await configurationController.select(profile)
                            }
                        }
                        .tint(.accentColor)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("删除", role: .destructive) {
                            Task {
                                await configurationController.delete(profile)
                            }
                        }
                    }
                }
            }

            if let lastError = configurationController.lastError {
                Section("配置错误") {
                    Text(lastError)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .overlay {
            if configurationController.isBusy {
                ProgressView("正在编译配置")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .navigationTitle("配置")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("导入 YAML 文件", systemImage: "doc.badge.plus") {
                        showsFileImporter = true
                    }
                    Button("粘贴 YAML 文本", systemImage: "doc.on.clipboard") {
                        showsTextImporter = true
                    }
                    Button("添加订阅地址", systemImage: "link") {
                        showsRemoteImporter = true
                    }
                    Button("扫描二维码", systemImage: "qrcode.viewfinder") {
                        showsQRCodeScanner = true
                    }
                } label: {
                    Label("添加配置", systemImage: "plus")
                }
            }
        }
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: [.yaml, .plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                Task {
                    await configurationController.importFile(url)
                }
            }
        }
        .sheet(isPresented: $showsTextImporter) {
            TextConfigurationImportView()
        }
        .sheet(isPresented: $showsRemoteImporter) {
            RemoteConfigurationImportView()
        }
        .sheet(isPresented: $showsQRCodeScanner) {
            QRCodeScannerSheet { payload in
                Task {
                    if let url = URL(string: payload),
                       ["http", "https"].contains(url.scheme?.lowercased())
                    {
                        await configurationController.importRemote(
                            name: "",
                            urlString: payload
                        )
                    } else {
                        await configurationController.importText(
                            name: "二维码配置",
                            sourceYAML: payload
                        )
                    }
                }
            }
        }
    }

    private func sourceSymbol(_ sourceKind: ConfigurationProfile.SourceKind) -> String {
        switch sourceKind {
        case .builtIn: "iphone"
        case .localFile: "doc"
        case .clipboard: "doc.on.clipboard"
        case .remote: "cloud"
        }
    }
}

private struct TextConfigurationImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConfigurationController.self) private var configurationController
    @State private var name = ""
    @State private var sourceYAML = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                Section("YAML") {
                    TextEditor(text: $sourceYAML)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 260)
                }
            }
            .navigationTitle("粘贴配置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let importedName = name
                        let importedYAML = sourceYAML
                        dismiss()
                        Task {
                            await configurationController.importText(
                                name: importedName,
                                sourceYAML: importedYAML
                            )
                        }
                    }
                    .disabled(sourceYAML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct RemoteConfigurationImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConfigurationController.self) private var configurationController
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称（可选）", text: $name)
                TextField("https://example.com/config.yaml", text: $url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }
            .navigationTitle("添加订阅")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("下载") {
                        let importedName = name
                        let importedURL = url
                        dismiss()
                        Task {
                            await configurationController.importRemote(
                                name: importedName,
                                urlString: importedURL
                            )
                        }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct ConfigurationEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConfigurationController.self) private var configurationController
    let profile: ConfigurationProfile
    @State private var mergeYAML: String
    @State private var script: String
    @State private var refreshIntervalMinutes: Int
    @State private var previewJSON = ""
    @State private var showsPreview = false
    @State private var pendingRevision: ConfigurationProfileRevision?

    init(profile: ConfigurationProfile) {
        self.profile = profile
        _mergeYAML = State(initialValue: profile.mergeYAML)
        _script = State(initialValue: profile.script)
        _refreshIntervalMinutes = State(initialValue: profile.refreshIntervalMinutes ?? 0)
    }

    var body: some View {
        Form {
            Section("Merge") {
                TextEditor(text: $mergeYAML)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 180)
            }
            Section {
                TextEditor(text: $script)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 240)
            } header: {
                Text("JavaScript")
            } footer: {
                Text("入口为 main(config, profileName)，返回值必须是配置对象。脚本只在主 App 进程运行。")
            }
            if profile.sourceKind == .remote {
                Section("订阅更新") {
                    Picker("自动检查", selection: $refreshIntervalMinutes) {
                        Text("关闭").tag(0)
                        Text("每小时").tag(60)
                        Text("每 6 小时").tag(360)
                        Text("每天").tag(1_440)
                    }
                    if let refreshedAt = profile.lastRefreshedAt {
                        LabeledContent("上次检查") {
                            Text(refreshedAt, style: .relative)
                        }
                    }
                    Button("立即更新") {
                        Task {
                            await configurationController.refresh(profile)
                        }
                    }
                }
            }
            Section("编译结果") {
                Button("预览增强后的配置", systemImage: "doc.text.magnifyingglass") {
                    Task {
                        if let preview = await configurationController.preview(
                            profileID: profile.id,
                            mergeYAML: mergeYAML,
                            script: script
                        ) {
                            previewJSON = preview
                            showsPreview = true
                        }
                    }
                }
                if !configurationController.scriptLogs.isEmpty,
                   profile.id == configurationController.selectedProfileID
                {
                    ForEach(
                        Array(configurationController.scriptLogs.prefix(10).enumerated()),
                        id: \.offset
                    ) { _, entry in
                        LabeledContent(entry.level.uppercased()) {
                            Text(entry.message)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(3)
                        }
                    }
                }
            }
            if let revisions = configurationController.revisions[profile.id],
               !revisions.isEmpty
            {
                Section("历史版本") {
                    ForEach(revisions) { revision in
                        Button {
                            pendingRevision = revision
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(revision.profile.name)
                                        .foregroundStyle(.primary)
                                    Text(revision.createdAt, style: .relative)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.counterclockwise")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存并编译") {
                    let updatedMerge = mergeYAML
                    let updatedScript = script
                    dismiss()
                    Task {
                        await configurationController.updateEnhancements(
                            profileID: profile.id,
                            mergeYAML: updatedMerge,
                            script: updatedScript,
                            refreshIntervalMinutes: refreshIntervalMinutes == 0
                                ? nil
                                : refreshIntervalMinutes
                        )
                    }
                }
            }
        }
        .task {
            configurationController.loadRevisions(profileID: profile.id)
        }
        .sheet(isPresented: $showsPreview) {
            NavigationStack {
                ScrollView {
                    Text(previewJSON)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("配置预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsPreview = false }
                    }
                }
            }
        }
        .confirmationDialog(
            "恢复这个历史版本？",
            isPresented: Binding(
                get: { pendingRevision != nil },
                set: { if !$0 { pendingRevision = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("恢复") {
                guard let revision = pendingRevision else { return }
                pendingRevision = nil
                dismiss()
                Task { await configurationController.restore(revision) }
            }
            Button("取消", role: .cancel) { pendingRevision = nil }
        } message: {
            if let pendingRevision {
                Text("将恢复 \(pendingRevision.createdAt.formatted()) 保存的配置内容与增强链。")
            }
        }
    }
}
