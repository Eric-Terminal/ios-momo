import RuntimeCore
import SwiftUI
import TrafficInspectionCore
import UniformTypeIdentifiers

struct TrafficRewriteGroupsView: View {
    private static let surgeModuleType = UTType(filenameExtension: "sgmodule") ?? .plainText

    @Environment(ConfigurationController.self) private var configurationController
    @Environment(TunnelController.self) private var tunnelController
    @Environment(TrafficInspectionController.self) private var inspectionController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue
    @State private var editedGroup: TrafficRewriteGroup?
    @State private var createsGroup = false
    @State private var importsGroup = false
    @State private var deletesGroup: TrafficRewriteGroup?
    @State private var importError: String?

    var body: some View {
        Group {
            if inspectionController.rewriteGroups.isEmpty {
                ContentUnavailableView {
                    Label("还没有重写组", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                } description: {
                    Text("可以新建或粘贴 Surge Module，规则只在本机处理。")
                } actions: {
                    Button("新建重写组") { createsGroup = true }
                    Button("导入 .sgmodule") { importsGroup = true }
                }
            } else {
                List {
                    if let error = inspectionController.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                    if let importError {
                        Label(importError, systemImage: "doc.badge.ellipsis")
                            .foregroundStyle(.red)
                    }
                    ForEach(inspectionController.rewriteGroups) { group in
                        HStack(spacing: 12) {
                            Button {
                                editedGroup = group
                            } label: {
                                TrafficRewriteGroupLabel(group: group)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button {
                                Task {
                                    if await inspectionController.setRewriteGroupEnabled(
                                        id: group.id,
                                        enabled: !group.enabled
                                    ) {
                                        await restartIfRunning()
                                    }
                                }
                            } label: {
                                Image(systemName: group.enabled ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(group.enabled ? .green : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!group.canEnable)
                            .accessibilityLabel(group.enabled ? "停用 \(group.name)" : "启用 \(group.name)")
                        }
                        .contentShape(.rect)
                        .padding(.vertical, 3)
                        .swipeActions {
                            Button("删除", role: .destructive) { deletesGroup = group }
                        }
                    }
                    .onMove { offsets, destination in
                        Task {
                            if await inspectionController.moveRewriteGroups(
                                fromOffsets: offsets,
                                toOffset: destination
                            ) {
                                await restartIfRunning()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("流量重写")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    TrafficRewriteSessionsView()
                } label: {
                    Label("重写记录", systemImage: "clock.arrow.circlepath")
                }
                EditButton()
                    .disabled(inspectionController.rewriteGroups.count < 2)
                Button {
                    importsGroup = true
                } label: {
                    Label("导入 Surge Module", systemImage: "doc.badge.plus")
                }
                Button {
                    createsGroup = true
                } label: {
                    Label("新建重写组", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $createsGroup) {
            NavigationStack {
                TrafficRewriteEditorView(group: nil, onSaved: restartIfRunning)
            }
        }
        .sheet(item: $editedGroup) { group in
            NavigationStack {
                TrafficRewriteEditorView(group: group, onSaved: restartIfRunning)
            }
        }
        .fileImporter(
            isPresented: $importsGroup,
            allowedContentTypes: [Self.surgeModuleType, .plainText]
        ) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                guard data.count <= SurgeModuleCompiler.maximumSourceBytes else {
                    throw TrafficRewriteImportError.sourceTooLarge
                }
                guard let source = String(data: data, encoding: .utf8) else {
                    throw TrafficRewriteImportError.invalidUTF8
                }
                let id = UUID().uuidString.lowercased()
                let compilation = SurgeModuleCompiler.compile(source, groupID: id)
                let name = compilation.name == "未命名重写组"
                    ? url.deletingPathExtension().lastPathComponent
                    : compilation.name
                editedGroup = TrafficRewriteGroup(
                    id: id,
                    name: name,
                    summary: compilation.summary,
                    source: source,
                    includedDomains: compilation.includedDomains,
                    excludedDomains: compilation.excludedDomains,
                    rules: compilation.rules,
                    diagnostics: compilation.diagnostics
                )
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
        .confirmationDialog(
            "删除“\(deletesGroup?.name ?? "")”？",
            isPresented: Binding(
                get: { deletesGroup != nil },
                set: { if !$0 { deletesGroup = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                guard let group = deletesGroup else { return }
                deletesGroup = nil
                Task {
                    if await inspectionController.deleteRewriteGroup(id: group.id) {
                        await restartIfRunning()
                    }
                }
            }
        } message: {
            Text("规则源码和编译结果会从本机删除。")
        }
        .alert(
            "导入失败",
            isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "无法读取这个 Module。")
        }
        .task {
            await inspectionController.load()
            if tunnelController.status == .connected {
                await tunnelController.refreshInspection()
            }
        }
    }

    private func restartIfRunning() async {
        guard tunnelController.status == .connected,
              let generation = configurationController.activeGeneration,
              let stack = ProxyStack(rawValue: selectedStack)
        else { return }
        await tunnelController.restart(generation: generation, stack: stack)
    }
}

private struct TrafficRewriteSessionsView: View {
    @Environment(TunnelController.self) private var tunnelController
    @Environment(TrafficInspectionController.self) private var inspectionController

    private var page: TrafficInspectionSessionsPage {
        tunnelController.status == .connected
            ? tunnelController.inspectionSessions
            : inspectionController.sessions
    }

    private var sessions: [TrafficInspectionSession] {
        page.sessions.filter { session in
            session.rewriteRules?.isEmpty == false ||
                session.rewriteNotes?.isEmpty == false ||
                session.rewriteError?.isEmpty == false
        }
    }

    var body: some View {
        Group {
            if let error = tunnelController.inspectionStatus.rewriteError {
                ContentUnavailableView(
                    "重写配置未载入",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if sessions.isEmpty {
                ContentUnavailableView(
                    "还没有重写记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("命中规则、跳过原因和脚本错误会保存在本机。")
                )
            } else {
                List(sessions) { session in
                    NavigationLink {
                        TrafficInspectionSessionDetailView(session: session)
                    } label: {
                        TrafficInspectionSessionRow(session: session)
                    }
                }
            }
        }
        .navigationTitle("重写记录")
        .refreshable { await refresh() }
        .task { await refresh() }
    }

    private func refresh() async {
        if tunnelController.status == .connected {
            await tunnelController.refreshInspection()
        } else {
            try? inspectionController.loadSessions()
        }
    }
}

private enum TrafficRewriteImportError: LocalizedError {
    case sourceTooLarge
    case invalidUTF8

    var errorDescription: String? {
        switch self {
        case .sourceTooLarge:
            "Module 超过 512 KiB，无法导入。"
        case .invalidUTF8:
            "Module 不是有效的 UTF-8 文本。"
        }
    }
}

private struct TrafficRewriteGroupLabel: View {
    let group: TrafficRewriteGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(group.name).font(.body.weight(.medium))
                if group.containsScripts {
                    Image(systemName: "curlybraces")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Text("\(group.rules.count) 条规则 · \(group.includedDomains.count) 个 HTTPS 范围")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let diagnostic = group.diagnostics.first {
                Text("第 \(diagnostic.line) 行：\(diagnostic.message)")
                    .font(.caption2)
                    .foregroundStyle(diagnostic.severity == .error ? .red : .orange)
                    .lineLimit(1)
            } else if !group.summary.isEmpty {
                Text(group.summary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct TrafficRewriteEditorView: View {
    private static let starterModule = """
    #!name=新重写组
    #!desc=按需修改并启用

    [MITM]
    hostname = api.example.com

    [Header Rewrite]
    http-request ^https://api\\.example\\.com/ header-add X-Debug 1
    """

    @Environment(\.dismiss) private var dismiss
    @Environment(TrafficInspectionController.self) private var inspectionController
    let group: TrafficRewriteGroup?
    let onSaved: () async -> Void
    @State private var name: String
    @State private var source: String
    @State private var enabled: Bool

    init(group: TrafficRewriteGroup?, onSaved: @escaping () async -> Void) {
        self.group = group
        self.onSaved = onSaved
        _name = State(initialValue: group?.name ?? "新重写组")
        _source = State(initialValue: group?.source ?? Self.starterModule)
        _enabled = State(initialValue: group?.enabled ?? false)
    }

    private var compilation: TrafficRewriteCompilation {
        SurgeModuleCompiler.compile(
            source,
            groupID: group?.id ?? "preview"
        )
    }

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("名称", text: $name)
                Toggle("启用这个重写组", isOn: $enabled)
                    .disabled(compilation.rules.isEmpty || hasErrors)
            }

            Section {
                TextEditor(text: $source)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 340)
            } header: {
                Text("Surge Module")
            } footer: {
                Text("支持 MITM、URL/Header/Body Rewrite、Map Local，以及内嵌 Base64 的 HTTP Script。远程 script-path 不会自动下载。")
            }

            Section("编译结果") {
                LabeledContent("可运行规则", value: String(compilation.rules.count))
                LabeledContent("HTTPS 范围", value: String(compilation.includedDomains.count))
                if compilation.diagnostics.isEmpty {
                    Label("没有发现语法问题", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } else {
                    ForEach(compilation.diagnostics) { diagnostic in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("第 \(diagnostic.line) 行")
                                .font(.caption.weight(.semibold))
                            Text(diagnostic.message).font(.caption)
                        }
                        .foregroundStyle(diagnostic.severity == .error ? .red : .orange)
                    }
                }
            }

            if compilation.rules.contains(where: {
                $0.kind == .requestScript || $0.kind == .responseScript
            }) {
                Section("脚本权限") {
                    Text("JavaScript 可以读取并修改命中请求的 URL、Header 和已授权正文。脚本运行在扩展内的受限解释器中，没有文件系统、钥匙串或隐式网络权限。")
                }
            }
        }
        .navigationTitle(group == nil ? "新建重写组" : "编辑重写组")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onChange(of: source) {
            if hasErrors { enabled = false }
        }
    }

    private var hasErrors: Bool {
        compilation.diagnostics.contains { $0.severity == .error }
    }

    private func save() async {
        if await inspectionController.saveRewriteGroup(
            id: group?.id,
            name: name,
            source: source,
            enabled: enabled
        ) {
            dismiss()
            await onSaved()
        }
    }
}
