import RuntimeCore
import SwiftUI
import TrafficInspectionCore

struct TrafficInspectionView: View {
    @Environment(TunnelController.self) private var tunnelController
    @Environment(TrafficInspectionController.self) private var inspectionController
    @State private var showsSettings = false
    @State private var confirmsClear = false

    private var sessions: TrafficInspectionSessionsPage {
        if tunnelController.status == .connected {
            tunnelController.inspectionSessions
        } else {
            inspectionController.sessions
        }
    }

    var body: some View {
        Group {
            if !inspectionController.policy.enabled {
                ContentUnavailableView {
                    Label("HTTPS 解密未启用", systemImage: "lock.shield")
                } description: {
                    Text("创建并信任本机 CA 后，可按域名范围查看 HTTP 请求与响应。")
                } actions: {
                    Button("配置解密范围") { showsSettings = true }
                }
            } else if sessions.sessions.isEmpty {
                ContentUnavailableView(
                    "还没有解密会话",
                    systemImage: "network.badge.shield.half.filled",
                    description: Text(emptyDescription)
                )
            } else {
                List(sessions.sessions) { session in
                    NavigationLink {
                        TrafficInspectionSessionDetailView(session: session)
                    } label: {
                        TrafficInspectionSessionRow(session: session)
                    }
                }
            }
        }
        .navigationTitle("HTTPS 解密")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    confirmsClear = true
                } label: {
                    Label("清空会话", systemImage: "trash")
                }
                .disabled(sessions.sessions.isEmpty)

                Button {
                    showsSettings = true
                } label: {
                    Label("解密设置", systemImage: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                TrafficInspectionSettingsView()
            }
        }
        .confirmationDialog("清空全部解密会话？", isPresented: $confirmsClear) {
            Button("清空", role: .destructive) {
                Task {
                    if tunnelController.status == .connected {
                        await tunnelController.clearInspectionSessions()
                    } else {
                        await inspectionController.clearSessions()
                    }
                }
            }
        } message: {
            Text("已保存的请求头、响应头和正文文件会被删除。")
        }
        .refreshable { await refresh() }
        .task(id: tunnelController.status) { await refresh() }
    }

    private var emptyDescription: String {
        switch tunnelController.status {
        case .connected:
            "仅命中允许域名且通过证书校验的 HTTPS 请求会显示在这里。"
        default:
            "连接 VPN 后，新会话会按允许域名写入本机。"
        }
    }

    private func refresh() async {
        if tunnelController.status == .connected {
            await tunnelController.refreshInspection()
        } else {
            try? inspectionController.loadSessions()
        }
    }
}

struct TrafficInspectionSessionRow: View {
    let session: TrafficInspectionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(session.method)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(methodColor)
                Text(session.host)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let statusCode = session.statusCode {
                    Text(String(statusCode))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(statusCode >= 400 ? .red : .secondary)
                }
            }
            Text(session.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Text(session.protocolName)
                Spacer()
                Text("\(session.durationMilliseconds) ms")
                Text(session.startedAt, style: .time)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private var methodColor: Color {
        switch session.method {
        case "GET": .blue
        case "POST", "PUT", "PATCH": .orange
        case "DELETE": .red
        default: .secondary
        }
    }
}

struct TrafficInspectionSessionDetailView: View {
    @Environment(TrafficInspectionController.self) private var inspectionController
    let session: TrafficInspectionSession
    @State private var requestBody: String?
    @State private var responseBody: String?

    var body: some View {
        List {
            Section("请求") {
                LabeledContent("地址", value: "\(session.scheme)://\(session.host)\(session.path)")
                LabeledContent("方法", value: session.method)
                LabeledContent("协议", value: session.protocolName)
                LabeledContent("发送", value: ByteCountFormatter.string(
                    fromByteCount: session.requestBytes,
                    countStyle: .file
                ))
            }
            headerSection("请求头", headers: session.requestHeaders)
            bodySection(
                "请求正文",
                text: requestBody,
                path: session.requestBodyFile,
                truncated: session.requestBodyTruncated
            )
            Section("响应") {
                if let statusCode = session.statusCode {
                    LabeledContent("状态码", value: String(statusCode))
                }
                LabeledContent("接收", value: ByteCountFormatter.string(
                    fromByteCount: session.responseBytes,
                    countStyle: .file
                ))
                LabeledContent("耗时", value: "\(session.durationMilliseconds) ms")
                if let error = session.error {
                    Text(error).foregroundStyle(.red)
                }
            }
            if hasRewriteTrace {
                Section("重写") {
                    if let rules = session.rewriteRules {
                        ForEach(rules, id: \.self) { rule in
                            Label(rule, systemImage: "checkmark.circle")
                        }
                    }
                    if let notes = session.rewriteNotes {
                        ForEach(notes, id: \.self) { note in
                            Label(note, systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let error = session.rewriteError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            headerSection("响应头", headers: session.responseHeaders)
            bodySection(
                "响应正文",
                text: responseBody,
                path: session.responseBodyFile,
                truncated: session.responseBodyTruncated
            )
        }
        .navigationTitle(session.host)
        .navigationBarTitleDisplayMode(.inline)
        .task { loadBodies() }
    }

    @ViewBuilder
    private func headerSection(
        _ title: String,
        headers: [String: [String]]?
    ) -> some View {
        if let headers, !headers.isEmpty {
            Section(title) {
                ForEach(headers.keys.sorted(), id: \.self) { key in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(key).font(.caption.weight(.semibold))
                        Text(headers[key, default: []].joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func bodySection(
        _ title: String,
        text: String?,
        path: String?,
        truncated: Bool
    ) -> some View {
        if path != nil {
            Section(title) {
                if let text {
                    Text(text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                } else {
                    ProgressView()
                }
                if truncated {
                    Label("正文已按单会话上限截断", systemImage: "scissors")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func loadBodies() {
        if let path = session.requestBodyFile {
            requestBody = (try? inspectionController.bodyPreview(relativePath: path))
                ?? "正文文件不可读。"
        }
        if let path = session.responseBodyFile {
            responseBody = (try? inspectionController.bodyPreview(relativePath: path))
                ?? "正文文件不可读。"
        }
    }

    private var hasRewriteTrace: Bool {
        session.rewriteRules?.isEmpty == false ||
            session.rewriteNotes?.isEmpty == false ||
            session.rewriteError?.isEmpty == false
    }
}

private struct TrafficInspectionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConfigurationController.self) private var configurationController
    @Environment(TunnelController.self) private var tunnelController
    @Environment(TrafficInspectionController.self) private var inspectionController
    @AppStorage("proxy-stack") private var selectedStack = ProxyStack.system.rawValue
    @State private var enabled = false
    @State private var includedDomains = ""
    @State private var excludedDomains = ""
    @State private var captureBodies = false
    @State private var blockQUIC = true
    @State private var bodyKiB = 256
    @State private var storageMiB = 32
    @State private var loadedDraft = false
    @State private var confirmsRotation = false
    @State private var confirmsDeletion = false

    var body: some View {
        Form {
            if let error = inspectionController.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

			Section {
                if let authority = inspectionController.authority {
                    LabeledContent("名称", value: authority.commonName)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SHA-256 指纹").font(.caption).foregroundStyle(.secondary)
                        Text(authority.fingerprintSHA256)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                    LabeledContent("有效期至") {
                        Text(authority.expiresAt, format: .dateTime.year().month().day())
                    }
                    if let url = inspectionController.mobileConfigurationURL {
                        ShareLink(item: url) {
                            Label("导出证书安装描述文件", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("重新生成 CA") { confirmsRotation = true }
                    Button("删除本机 CA", role: .destructive) { confirmsDeletion = true }
                } else {
                    Button {
                        Task { _ = await inspectionController.generateAuthority() }
                    } label: {
                        Label("生成本机 CA", systemImage: "key")
                    }
                }
			} header: {
				Text("本机 CA")
			} footer: {
                Text("描述文件只含公钥证书；CA 私钥保存在本机共享钥匙串，不会写入会话目录或导出文件。")
            }

            if inspectionController.authority != nil {
				Section {
                    Text("1. 导出并打开描述文件，在“设置 › 通用 › VPN 与设备管理”完成安装。")
                    Text("2. 前往“设置 › 通用 › 关于本机 › 证书信任设置”，为该根证书开启完全信任。")
				} header: {
					Text("安装与信任")
				} footer: {
                    Text("iOS 不允许应用替你完成根证书安装或完全信任，这两步必须由设备持有人确认。")
                }
            }

			Section {
                Toggle("启用 HTTPS 解密", isOn: $enabled)
                    .disabled(inspectionController.authority == nil)
                domainEditor(
                    "允许域名",
                    text: $includedDomains,
                    prompt: "api.example.com\n*.example.org"
                )
                domainEditor(
                    "排除域名",
                    text: $excludedDomains,
                    prompt: "bank.example.com"
                )
			} header: {
				Text("解密范围")
			} footer: {
                Text("默认不解密任何域名。`*.example.com` 只匹配子域名，`.example.com` 同时匹配根域名与子域名。排除规则优先。")
            }

			Section {
                Toggle("保存请求与响应正文", isOn: $captureBodies)
                Toggle("阻断范围内 QUIC 以回退 TCP", isOn: $blockQUIC)
                Stepper("单份正文：\(bodyKiB) KiB", value: $bodyKiB, in: 0 ... 1_024, step: 64)
                    .disabled(!captureBodies)
                Stepper("会话存储：\(storageMiB) MiB", value: $storageMiB, in: 1 ... 128)
			} header: {
				Text("捕获")
			} footer: {
                Text("40 MiB 内存压力时会自动停止保存正文；45 MiB 时不再建立新的解密会话。")
            }

            Section("兼容性边界") {
                Text("证书固定、双向 TLS、ECH 或不回退 TCP 的 QUIC 应用可能无法解密。遇到连接异常时，把域名加入排除列表。")
            }
        }
        .navigationTitle("HTTPS 解密设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .disabled(enabled && inspectionController.authority == nil)
            }
        }
        .task {
            guard !loadedDraft else { return }
            await inspectionController.load()
            loadDraft()
        }
        .confirmationDialog("重新生成本机 CA？", isPresented: $confirmsRotation) {
            Button("重新生成", role: .destructive) {
                Task {
                    if await inspectionController.generateAuthority() {
                        enabled = false
                        await restartIfRunning()
                    }
                }
            }
        } message: {
            Text("当前私钥会被替换。设备上旧描述文件需由你手动移除，并安装、信任新证书。")
        }
        .confirmationDialog("删除本机 CA？", isPresented: $confirmsDeletion) {
            Button("删除", role: .destructive) {
                Task {
                    await inspectionController.deleteAuthority()
                    enabled = false
                    await restartIfRunning()
                }
            }
        } message: {
            Text("解密会立即关闭；已经安装到系统的描述文件仍需在设置中手动移除。")
        }
    }

    private func domainEditor(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline)
            TextEditor(text: text)
                .frame(minHeight: 74)
                .font(.callout.monospaced())
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(prompt)
                            .font(.callout.monospaced())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func loadDraft() {
        let policy = inspectionController.policy
        enabled = policy.enabled
        includedDomains = policy.includedDomains.joined(separator: "\n")
        excludedDomains = policy.excludedDomains.joined(separator: "\n")
        captureBodies = policy.captureBodies
        blockQUIC = policy.blockQUIC
        bodyKiB = policy.maximumBodyBytes / 1_024
        storageMiB = policy.maximumStorageBytes / 1_048_576
        loadedDraft = true
    }

    private func save() async {
        let policy = TrafficInspectionPolicy(
            enabled: enabled,
            includedDomains: patterns(from: includedDomains),
            excludedDomains: patterns(from: excludedDomains),
            captureBodies: captureBodies,
            blockQUIC: blockQUIC,
            maximumBodyBytes: bodyKiB * 1_024,
            maximumStorageBytes: storageMiB * 1_048_576
        )
        if await inspectionController.savePolicy(policy) {
            dismiss()
            await restartIfRunning()
        }
    }

    private func patterns(from text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func restartIfRunning() async {
        guard tunnelController.status == .connected,
              let generation = configurationController.activeGeneration,
              let stack = ProxyStack(rawValue: selectedStack)
        else {
            return
        }
        await tunnelController.restart(generation: generation, stack: stack)
    }
}
