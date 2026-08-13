import Foundation

public enum SurgeModuleCompiler {
    public static let maximumSourceBytes = 512 * 1_024
    public static let maximumRules = 512
    public static let maximumScriptBytes = 128 * 1_024

    public static func compile(
        _ source: String,
        groupID: String = UUID().uuidString.lowercased()
    ) -> TrafficRewriteCompilation {
        var compiler = Compiler(source: source, groupID: groupID)
        return compiler.compile()
    }
}

private struct Compiler {
    private enum Section: String {
        case mitm = "mitm"
        case urlRewrite = "url rewrite"
        case headerRewrite = "header rewrite"
        case bodyRewrite = "body rewrite"
        case mapLocal = "map local"
        case script = "script"
        case unsupported
    }

    let source: String
    let groupID: String
    var name = "未命名重写组"
    var summary = ""
    private var section = Section.unsupported
    var includedDomains: [String] = []
    var excludedDomains: [String] = []
    var rules: [TrafficRewriteRule] = []
    var diagnostics: [TrafficRewriteDiagnostic] = []
    var warnedUnsupportedSections = Set<String>()

    init(source: String, groupID: String) {
        self.source = source
        self.groupID = groupID
    }

    mutating func compile() -> TrafficRewriteCompilation {
        guard source.lengthOfBytes(using: .utf8) <= SurgeModuleCompiler.maximumSourceBytes else {
            diagnostics.append(.init(
                line: 1,
                severity: .error,
                message: "Module 超过 512 KiB 源码上限。"
            ))
            return result()
        }

        for (index, rawLine) in source.components(separatedBy: .newlines).enumerated() {
            let lineNumber = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix(";") {
                continue
            }
            if line.hasPrefix("#!") {
                parseMetadata(line, lineNumber: lineNumber)
                continue
            }
            if line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("["), line.hasSuffix("]") {
                selectSection(String(line.dropFirst().dropLast()), lineNumber: lineNumber)
                continue
            }
            guard rules.count < SurgeModuleCompiler.maximumRules else {
                addError(lineNumber, "重写规则超过 512 条上限。")
                break
            }
            switch section {
            case .mitm:
                parseMITM(line, lineNumber: lineNumber)
            case .urlRewrite:
                parseURLRewrite(line, lineNumber: lineNumber)
            case .headerRewrite:
                parseHeaderRewrite(line, lineNumber: lineNumber)
            case .bodyRewrite:
                parseBodyRewrite(line, lineNumber: lineNumber)
            case .mapLocal:
                parseMapLocal(line, lineNumber: lineNumber)
            case .script:
                parseScript(line, lineNumber: lineNumber)
            case .unsupported:
                continue
            }
        }
        includedDomains = orderedUnique(includedDomains)
        excludedDomains = orderedUnique(excludedDomains)
        return result()
    }

    private func result() -> TrafficRewriteCompilation {
        TrafficRewriteCompilation(
            name: name,
            summary: summary,
            includedDomains: includedDomains,
            excludedDomains: excludedDomains,
            rules: rules,
            diagnostics: diagnostics
        )
    }

    private mutating func parseMetadata(_ line: String, lineNumber: Int) {
        let payload = String(line.dropFirst(2))
        guard let separator = payload.firstIndex(of: "=") else { return }
        let key = payload[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
        let value = payload[payload.index(after: separator)...]
            .trimmingCharacters(in: .whitespaces)
        switch key {
        case "name":
            if !value.isEmpty { name = value }
        case "desc":
            summary = value
        case "system":
            if !value.lowercased().contains("ios") {
                diagnostics.append(.init(
                    line: lineNumber,
                    severity: .warning,
                    message: "Module 的 system 元数据不包含 iOS。"
                ))
            }
        case "arguments":
            diagnostics.append(.init(
                line: lineNumber,
                severity: .error,
                message: "暂不展开 #!arguments；请先把占位参数替换为确定值。"
            ))
        case "requirement":
            diagnostics.append(.init(
                line: lineNumber,
                severity: .warning,
                message: "暂不验证 #!requirement，请自行确认运行条件。"
            ))
        default:
            break
        }
    }

    private mutating func selectSection(_ rawName: String, lineNumber: Int) {
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        section = Section(rawValue: normalized) ?? .unsupported
        if section == .unsupported, warnedUnsupportedSections.insert(normalized).inserted {
            diagnostics.append(.init(
                line: lineNumber,
                severity: .warning,
                message: "未导入 [\(rawName)]，该段不会进入流量重写运行时。"
            ))
        }
    }

    private mutating func parseMITM(_ line: String, lineNumber: Int) {
        guard let assignment = assignment(line), assignment.key.lowercased() == "hostname" else {
            diagnostics.append(.init(
                line: lineNumber,
                severity: .warning,
                message: "[MITM] 中只导入 hostname。"
            ))
            return
        }
        for rawPattern in assignment.value.split(separator: ",", omittingEmptySubsequences: true) {
            var pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let excluded = pattern.hasPrefix("-")
            if excluded { pattern.removeFirst() }
            pattern = normalizeHostPattern(pattern, lineNumber: lineNumber)
            guard !pattern.isEmpty else { continue }
            if excluded {
                excludedDomains.append(pattern)
            } else {
                includedDomains.append(pattern)
            }
        }
    }

    private mutating func parseURLRewrite(_ line: String, lineNumber: Int) {
        let fields = splitArguments(line)
        guard fields.count == 3 else {
            addError(lineNumber, "URL Rewrite 需要“URL正则 替换值 header|302|307|reject”。")
            return
        }
        guard validateRegex(fields[0], lineNumber: lineNumber) else { return }
        guard validateByteLimit(fields[1], maximum: 64 * 1_024, label: "URL 替换值", lineNumber: lineNumber) else {
            return
        }
        let operation = fields[2].lowercased()
        guard ["header", "302", "307", "reject"].contains(operation) else {
            addError(lineNumber, "不支持的 URL Rewrite 操作：\(fields[2])。")
            return
        }
        rules.append(TrafficRewriteRule(
            id: ruleID(lineNumber),
            name: "URL Rewrite · 第 \(lineNumber) 行",
            kind: .url,
            urlPattern: fields[0],
            operation: operation,
            replacement: fields[1]
        ))
    }

    private mutating func parseHeaderRewrite(_ line: String, lineNumber: Int) {
        var fields = splitArguments(line)
        var direction = "http-request"
        if let first = fields.first?.lowercased(), first == "http-request" || first == "http-response" {
            direction = first
            fields.removeFirst()
        }
        guard fields.count >= 3 else {
            addError(lineNumber, "Header Rewrite 缺少 URL、操作或字段名。")
            return
        }
        let pattern = fields.removeFirst()
        let operation = fields.removeFirst().lowercased()
        let header = fields.removeFirst()
        guard validateRegex(pattern, lineNumber: lineNumber) else { return }
        guard isValidHeaderName(header) else {
            addError(lineNumber, "Header 字段名无效或超过 256 字节。")
            return
        }
        guard ["header-add", "header-del", "header-replace", "header-replace-regex"].contains(operation) else {
            addError(lineNumber, "不支持的 Header Rewrite 操作：\(operation)。")
            return
        }
        var value: String?
        var replacement: String?
        switch operation {
        case "header-del":
            guard fields.isEmpty else {
                addError(lineNumber, "header-del 后不能包含值。")
                return
            }
        case "header-replace-regex":
            guard fields.count == 2 else {
                addError(lineNumber, "header-replace-regex 需要匹配正则和替换模板。")
                return
            }
            guard validateRegex(fields[0], lineNumber: lineNumber) else { return }
            guard validateHeaderValue(fields[1], lineNumber: lineNumber) else { return }
            value = fields[0]
            replacement = fields[1]
        default:
            guard fields.count == 1 else {
                addError(lineNumber, "\(operation) 需要一个字段值。")
                return
            }
            guard validateHeaderValue(fields[0], lineNumber: lineNumber) else { return }
            value = fields[0]
        }
        rules.append(TrafficRewriteRule(
            id: ruleID(lineNumber),
            name: "Header Rewrite · 第 \(lineNumber) 行",
            kind: direction == "http-response" ? .responseHeader : .requestHeader,
            urlPattern: pattern,
            operation: operation,
            target: header,
            value: value,
            replacement: replacement
        ))
    }

    private mutating func parseBodyRewrite(_ line: String, lineNumber: Int) {
        var fields = splitArguments(line)
        guard fields.count >= 4 else {
            addError(lineNumber, "Body Rewrite 需要方向、URL 正则及至少一组替换。")
            return
        }
        let direction = fields.removeFirst().lowercased()
        guard direction == "http-request" || direction == "http-response" else {
            addError(lineNumber, "Body Rewrite 方向必须是 http-request 或 http-response。")
            return
        }
        let pattern = fields.removeFirst()
        guard validateRegex(pattern, lineNumber: lineNumber), fields.count.isMultiple(of: 2) else {
            if !fields.count.isMultiple(of: 2) {
                addError(lineNumber, "Body Rewrite 的匹配和替换必须成对出现。")
            }
            return
        }
        var replacements: [TrafficRewriteReplacement] = []
        while !fields.isEmpty {
            let search = fields.removeFirst()
            let replacement = fields.removeFirst()
            guard validateRegex(search, lineNumber: lineNumber) else { return }
            guard validateByteLimit(
                replacement,
                maximum: 64 * 1_024,
                label: "正文替换值",
                lineNumber: lineNumber
            ) else { return }
            replacements.append(.init(pattern: search, replacement: replacement))
        }
        rules.append(TrafficRewriteRule(
            id: ruleID(lineNumber),
            name: "Body Rewrite · 第 \(lineNumber) 行",
            kind: direction == "http-response" ? .responseBody : .requestBody,
            urlPattern: pattern,
            replacements: replacements,
            requiresBody: true
        ))
    }

    private mutating func parseMapLocal(_ line: String, lineNumber: Int) {
        var fields = splitArguments(line)
        guard let pattern = fields.first else {
            addError(lineNumber, "Map Local 缺少 URL 正则。")
            return
        }
        fields.removeFirst()
        guard validateRegex(pattern, lineNumber: lineNumber) else { return }
        let parameters = keyValueParameters(fields, lineNumber: lineNumber)
        let type = parameters["data-type"]?.lowercased() ?? "base64"
        let status = Int(parameters["status-code"] ?? "200") ?? 200
        guard (100 ... 599).contains(status) else {
            addError(lineNumber, "Map Local 状态码必须在 100...599。")
            return
        }
        let body: Data
        switch type {
        case "text":
            body = Data((parameters["data"] ?? "").utf8)
        case "base64":
            guard let data = Data(base64Encoded: parameters["data"] ?? "") else {
                addError(lineNumber, "Map Local 的 Base64 数据无效。")
                return
            }
            body = data
        case "tiny-gif":
            body = Data(base64Encoded: "R0lGODlhAQABAAD/ACwAAAAAAQABAAACADs=") ?? Data()
        case "file":
            addError(lineNumber, "为避免扩展读取任意路径，暂不导入 data-type=file；请改用 text 或 base64。")
            return
        default:
            addError(lineNumber, "不支持的 Map Local data-type：\(type)。")
            return
        }
        guard body.count <= 1_048_576 else {
            addError(lineNumber, "单条 Mock 正文超过 1 MiB。")
            return
        }
        var headers: [String: String] = [:]
        if let headerText = parameters["header"] {
            for item in headerText.split(separator: "|") {
                guard let separator = item.firstIndex(of: ":") else { continue }
                let key = String(item[..<separator])
                let value = String(item[item.index(after: separator)...])
                guard isValidHeaderName(key), validateHeaderValue(value, lineNumber: lineNumber) else {
                    if !isValidHeaderName(key) {
                        addError(lineNumber, "Map Local Header 字段名无效或超过 256 字节。")
                    }
                    return
                }
                headers[key] = value
            }
        }
        guard headers.count <= 128,
              headers.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 64 * 1_024
        else {
            addError(lineNumber, "Map Local Header 超过 128 个或 64 KiB。")
            return
        }
        rules.append(TrafficRewriteRule(
            id: ruleID(lineNumber),
            name: "Map Local · 第 \(lineNumber) 行",
            kind: .mock,
            urlPattern: pattern,
            statusCode: status,
            headers: headers,
            bodyBase64: body.base64EncodedString()
        ))
    }

    private mutating func parseScript(_ line: String, lineNumber: Int) {
        guard let assignment = assignment(line) else {
            addError(lineNumber, "Script 规则需要名称和参数。")
            return
        }
        let parameters = keyValueParameters(
            splitArguments(assignment.value, commaSeparates: true),
            lineNumber: lineNumber
        )
        guard let type = parameters["type"]?.lowercased(),
              type == "http-request" || type == "http-response",
              let pattern = parameters["pattern"],
              validateRegex(pattern, lineNumber: lineNumber)
        else {
            addError(lineNumber, "只支持带 pattern 的 http-request/http-response 脚本。")
            return
        }
        let script: String
        if let encoded = parameters["script-text-base64"],
           let data = Data(base64Encoded: encoded),
           let decoded = String(data: data, encoding: .utf8)
        {
            script = decoded
        } else {
            addError(
                lineNumber,
                "脚本必须内嵌为 script-text-base64；不会静默下载 script-path。"
            )
            return
        }
        guard script.lengthOfBytes(using: .utf8) <= SurgeModuleCompiler.maximumScriptBytes else {
            addError(lineNumber, "单个 JavaScript 超过 128 KiB。")
            return
        }
        let requiresBody = parseBoolean(parameters["requires-body"])
        let maximumBodyBytes = min(
            max(Int(parameters["max-size"] ?? "131072") ?? 131_072, 1_024),
            1_048_576
        )
        rules.append(TrafficRewriteRule(
            id: ruleID(lineNumber),
            name: assignment.key,
            kind: type == "http-response" ? .responseScript : .requestScript,
            urlPattern: pattern,
            script: script,
            requiresBody: requiresBody,
            maximumBodyBytes: maximumBodyBytes,
            argument: parameters["argument"]
        ))
    }

    private mutating func keyValueParameters(
        _ fields: [String],
        lineNumber: Int
    ) -> [String: String] {
        var result: [String: String] = [:]
        for field in fields {
            guard let separator = field.firstIndex(of: "=") else {
                diagnostics.append(.init(
                    line: lineNumber,
                    severity: .warning,
                    message: "忽略没有等号的参数：\(field)。"
                ))
                continue
            }
            let key = field[..<separator].lowercased()
            let value = field[field.index(after: separator)...]
            result[String(key)] = String(value)
        }
        return result
    }

    private func assignment(_ line: String) -> (key: String, value: String)? {
        guard let separator = line.firstIndex(of: "=") else { return nil }
        return (
            line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines),
            line[line.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func splitArguments(_ line: String, commaSeparates: Bool = false) -> [String] {
        var fields: [String] = []
        var current = ""
        var quote: Character?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else if character == "\\" {
                    let next = line.index(after: index)
                    if next < line.endIndex, line[next] == activeQuote || line[next] == "\\" {
                        current.append(line[next])
                        index = next
                    } else {
                        current.append(character)
                    }
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace || (commaSeparates && character == ",") {
                if !current.isEmpty {
                    fields.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
            index = line.index(after: index)
        }
        if !current.isEmpty { fields.append(current) }
        return fields
    }

    private mutating func validateRegex(_ pattern: String, lineNumber: Int) -> Bool {
        guard pattern.lengthOfBytes(using: .utf8) <= 4_096 else {
            addError(lineNumber, "正则表达式超过 4 KiB。")
            return false
        }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            return true
        } catch {
            addError(lineNumber, "正则表达式无效：\(error.localizedDescription)")
            return false
        }
    }

    private mutating func normalizeHostPattern(_ raw: String, lineNumber: Int) -> String {
        var pattern = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if pattern.hasPrefix("<"), pattern.hasSuffix(">") {
            pattern = String(pattern.dropFirst().dropLast())
        }
        if let separator = pattern.lastIndex(of: ":"), !pattern.contains("]") {
            let port = pattern[pattern.index(after: separator)...]
            if !port.isEmpty, port.allSatisfy(\.isNumber) {
                if port != "443" && port != "0" {
                    diagnostics.append(.init(
                        line: lineNumber,
                        severity: .warning,
                        message: "当前按主机名匹配，已忽略端口 :\(port)。"
                    ))
                }
                pattern = String(pattern[..<separator])
            }
        }
        if pattern.lengthOfBytes(using: .utf8) > 512 {
            addError(lineNumber, "MITM 主机名模式超过 512 字节。")
            return ""
        }
        return pattern
    }

    private mutating func validateByteLimit(
        _ value: String,
        maximum: Int,
        label: String,
        lineNumber: Int
    ) -> Bool {
        guard value.lengthOfBytes(using: .utf8) <= maximum else {
            addError(lineNumber, "\(label)超过 \(maximum / 1_024) KiB。")
            return false
        }
        return true
    }

    private mutating func validateHeaderValue(_ value: String, lineNumber: Int) -> Bool {
        guard validateByteLimit(value, maximum: 64 * 1_024, label: "Header 值", lineNumber: lineNumber),
              !value.contains("\r"), !value.contains("\n")
        else {
            if value.contains("\r") || value.contains("\n") {
                addError(lineNumber, "Header 值不能包含换行符。")
            }
            return false
        }
        return true
    }

    private func isValidHeaderName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 256 else { return false }
        let allowed = Set("!#$%&'*+-.^_`|~".utf8)
        return value.utf8.allSatisfy { byte in
            (byte >= 65 && byte <= 90) ||
                (byte >= 97 && byte <= 122) ||
                (byte >= 48 && byte <= 57) ||
                allowed.contains(byte)
        }
    }

    private func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func parseBoolean(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["true", "1", "yes"].contains(value.lowercased())
    }

    private func ruleID(_ lineNumber: Int) -> String {
        "\(groupID):\(lineNumber):\(rules.count)"
    }

    private mutating func addError(_ line: Int, _ message: String) {
        diagnostics.append(.init(line: line, severity: .error, message: message))
    }
}
