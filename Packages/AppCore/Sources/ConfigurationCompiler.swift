import Foundation
import JavaScriptCore
import JavaScriptCoreLimit
import Yams

public struct ConfigurationEnhancement: Equatable, Sendable {
    public let name: String
    public let mergeYAML: String?
    public let script: String?

    public init(name: String, mergeYAML: String? = nil, script: String? = nil) {
        self.name = name
        self.mergeYAML = mergeYAML
        self.script = script
    }
}

public struct ConfigurationScriptLog: Equatable, Sendable {
    public let level: String
    public let message: String

    public init(level: String, message: String) {
        self.level = level
        self.message = message
    }
}

public struct CompiledConfiguration: Sendable {
    public let canonicalJSON: Data
    public let scriptLogs: [ConfigurationScriptLog]

    public init(canonicalJSON: Data, scriptLogs: [ConfigurationScriptLog]) {
        self.canonicalJSON = canonicalJSON
        self.scriptLogs = scriptLogs
    }
}

public struct ConfigurationCompiler: Sendable {
    public static let maximumConfigurationBytes = 10 * 1_048_576
    public static let maximumEnhancementBytes = 1 * 1_048_576
    public static let maximumScriptExecutionSeconds = 5.0

    public init() {}

    public func compile(
        sourceYAML: String,
        profileName: String,
        enhancements: [ConfigurationEnhancement] = []
    ) throws -> CompiledConfiguration {
        try Self.validateSize(
            sourceYAML,
            maximumBytes: Self.maximumConfigurationBytes,
            subject: "源配置"
        )
        var configuration = try Self.parseYAMLMapping(sourceYAML)
        configuration = Self.lowercasedTopLevelKeys(configuration)
        var logs: [ConfigurationScriptLog] = []

        for enhancement in enhancements {
            if let mergeYAML = enhancement.mergeYAML,
               !mergeYAML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                try Self.validateSize(
                    mergeYAML,
                    maximumBytes: Self.maximumEnhancementBytes,
                    subject: "Merge 增强 \(enhancement.name)"
                )
                let merge = Self.lowercasedTopLevelKeys(try Self.parseYAMLMapping(mergeYAML))
                configuration = Self.deepMerge(base: configuration, patch: merge)
            }

            if let script = enhancement.script,
               !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                try Self.validateSize(
                    script,
                    maximumBytes: Self.maximumEnhancementBytes,
                    subject: "Script 增强 \(enhancement.name)"
                )
                let result = try Self.runScript(
                    script,
                    configuration: configuration,
                    profileName: profileName
                )
                configuration = Self.lowercasedTopLevelKeys(result.configuration)
                logs.append(contentsOf: result.logs)
            }
        }

        configuration = Self.normalizeMihomoJSONCompatibility(configuration)

        guard JSONSerialization.isValidJSONObject(configuration) else {
            throw ConfigurationCompilerError.nonJSONValue("最终配置")
        }
        let data = try JSONSerialization.data(
            withJSONObject: configuration,
            options: [.sortedKeys]
        )
        guard data.count <= Self.maximumConfigurationBytes else {
            throw ConfigurationCompilerError.sizeLimitExceeded(
                subject: "编译结果",
                maximumBytes: Self.maximumConfigurationBytes
            )
        }
        return CompiledConfiguration(canonicalJSON: data, scriptLogs: logs)
    }

    private static func parseYAMLMapping(_ yaml: String) throws -> [String: Any] {
        do {
            guard let value = try Yams.load(yaml: yaml) else {
                throw ConfigurationCompilerError.rootMustBeMapping
            }
            guard let mapping = try normalize(value, path: "$root") as? [String: Any] else {
                throw ConfigurationCompilerError.rootMustBeMapping
            }
            return mapping
        } catch let error as ConfigurationCompilerError {
            throw error
        } catch {
            throw ConfigurationCompilerError.yaml(error.localizedDescription)
        }
    }

    private static func normalize(_ value: Any, path: String) throws -> Any {
        if let mapping = value as? [AnyHashable: Any] {
            var result: [String: Any] = [:]
            result.reserveCapacity(mapping.count)
            for (key, child) in mapping {
                guard let key = key as? String else {
                    throw ConfigurationCompilerError.mappingKeyMustBeString(path)
                }
                result[key] = try normalize(child, path: "\(path).\(key)")
            }
            return result
        }
        if let sequence = value as? [Any] {
            return try sequence.enumerated().map { index, child in
                try normalize(child, path: "\(path)[\(index)]")
            }
        }
        switch value {
        case is NSNull, is String, is NSNumber:
            return value
        case let value as Int:
            return value
        case let value as Double:
            return value
        case let value as Bool:
            return value
        default:
            throw ConfigurationCompilerError.nonJSONValue(path)
        }
    }

    private static func lowercasedTopLevelKeys(_ mapping: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        result.reserveCapacity(mapping.count)
        for (key, value) in mapping {
            result[key.lowercased()] = value
        }
        return result
    }

    private static func deepMerge(base: [String: Any], patch: [String: Any]) -> [String: Any] {
        var result = base
        for (key, patchValue) in patch {
            if let baseMapping = result[key] as? [String: Any],
               let patchMapping = patchValue as? [String: Any]
            {
                result[key] = deepMerge(base: baseMapping, patch: patchMapping)
            } else {
                result[key] = patchValue
            }
        }
        return result
    }

    private static func normalizeMihomoJSONCompatibility(
        _ configuration: [String: Any]
    ) -> [String: Any] {
        var configuration = configuration
        guard var sniffer = configuration["sniffer"] as? [String: Any],
              var sniff = sniffer["sniff"] as? [String: Any]
        else {
            return configuration
        }
        for (protocolName, value) in sniff {
            guard var protocolConfiguration = value as? [String: Any],
                  let ports = protocolConfiguration["ports"] as? [Any]
            else {
                continue
            }
            protocolConfiguration["ports"] = ports.map { port in
                if let port = port as? String {
                    return port
                }
                if let port = port as? NSNumber {
                    return port.stringValue
                }
                return String(describing: port)
            }
            sniff[protocolName] = protocolConfiguration
        }
        sniffer["sniff"] = sniff
        configuration["sniffer"] = sniffer
        return configuration
    }

    private static func runScript(
        _ script: String,
        configuration: [String: Any],
        profileName: String
    ) throws -> (configuration: [String: Any], logs: [ConfigurationScriptLog]) {
        let inputData = try JSONSerialization.data(withJSONObject: configuration, options: [.sortedKeys])
        let profileNameData = try JSONSerialization.data(withJSONObject: [profileName])
        guard let inputJSON = String(data: inputData, encoding: .utf8),
              let profileNameJSON = String(data: profileNameData, encoding: .utf8)
        else {
            throw ConfigurationCompilerError.script("无法编码脚本输入。")
        }
        let profileNameLiteral = String(profileNameJSON.dropFirst().dropLast())

        guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
            throw ConfigurationCompilerError.script("无法创建 JavaScriptCore 上下文。")
        }
        var exceptionMessage: String?
        context.exceptionHandler = { _, exception in
            exceptionMessage = exception?.toString() ?? "未知 JavaScript 异常"
        }
        let bootstrap = """
        "use strict";
        const __vergeLogs = [];
        let __vergeLogBytes = { value: 0 };
        function __vergeLog(level, value) {
          const text = JSON.stringify(value, null, 2) ?? String(value);
          __vergeLogBytes.value += text.length;
          if (__vergeLogs.length >= 1000 || __vergeLogBytes.value > 1048576) {
            throw new Error("脚本日志超过限制");
          }
          __vergeLogs.push([level, text]);
        }
        const console = Object.freeze({
          log(value) { __vergeLog("log", value); },
          info(value) { __vergeLog("info", value); },
          error(value) { __vergeLog("error", value); },
          debug(value) { __vergeLog("debug", value); },
          warn(value) { __vergeLog("warn", value); },
          table(value) { __vergeLog("table", value); }
        });
        """
        let source = """
        \(bootstrap)
        \(script)
        if (typeof main !== "function") { throw new Error("脚本必须定义 main(config, profileName)"); }
        const __vergeResult = main(\(inputJSON), \(profileNameLiteral));
        JSON.stringify({ result: __vergeResult, logs: __vergeLogs });
        """
        var didTimeOut = false
        let value = withUnsafeMutablePointer(to: &didTimeOut) { timeoutPointer in
            cv_set_js_execution_time_limit(
                context.jsGlobalContextRef,
                Self.maximumScriptExecutionSeconds,
                timeoutPointer
            )
            defer { cv_clear_js_execution_time_limit(context.jsGlobalContextRef) }
            return context.evaluateScript(source)
        }
        if didTimeOut {
            throw ConfigurationCompilerError.script(
                "执行超过 \(Int(Self.maximumScriptExecutionSeconds)) 秒，已终止。"
            )
        }
        if let exceptionMessage {
            throw ConfigurationCompilerError.script(exceptionMessage)
        }
        guard let output = value?.toString(),
              let outputData = output.data(using: .utf8),
              outputData.count <= Self.maximumConfigurationBytes + Self.maximumEnhancementBytes
        else {
            throw ConfigurationCompilerError.script("脚本没有返回可用对象，或结果超过大小限制。")
        }
        let envelope = try JSONSerialization.jsonObject(with: outputData)
        guard let envelope = envelope as? [String: Any],
              let result = envelope["result"] as? [String: Any]
        else {
            throw ConfigurationCompilerError.script("main 必须返回配置对象。")
        }
        let logValues = envelope["logs"] as? [[Any]] ?? []
        let logs = logValues.compactMap { entry -> ConfigurationScriptLog? in
            guard entry.count == 2,
                  let level = entry[0] as? String,
                  let message = entry[1] as? String
            else {
                return nil
            }
            return ConfigurationScriptLog(level: level, message: message)
        }
        return (result, logs)
    }

    private static func validateSize(
        _ value: String,
        maximumBytes: Int,
        subject: String
    ) throws {
        guard value.utf8.count <= maximumBytes else {
            throw ConfigurationCompilerError.sizeLimitExceeded(
                subject: subject,
                maximumBytes: maximumBytes
            )
        }
    }
}

public enum ConfigurationCompilerError: LocalizedError, Equatable {
    case yaml(String)
    case rootMustBeMapping
    case mappingKeyMustBeString(String)
    case nonJSONValue(String)
    case sizeLimitExceeded(subject: String, maximumBytes: Int)
    case script(String)

    public var errorDescription: String? {
        switch self {
        case let .yaml(message): "YAML 解析失败：\(message)"
        case .rootMustBeMapping: "Clash 配置的根节点必须是映射。"
        case let .mappingKeyMustBeString(path): "YAML 映射键必须是字符串：\(path)"
        case let .nonJSONValue(path): "配置包含无法交给 Core 的值：\(path)"
        case let .sizeLimitExceeded(subject, maximumBytes):
            "\(subject)超过大小限制（\(maximumBytes) 字节）。"
        case let .script(message): "JavaScript 增强失败：\(message)"
        }
    }
}
