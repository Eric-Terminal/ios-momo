import CryptoKit
import Foundation
import RuntimeCore

public struct PreparedRuntimeConfiguration: Sendable {
    public let canonicalJSON: Data
    public let resources: [RuntimeBundlePayload]

    public init(canonicalJSON: Data, resources: [RuntimeBundlePayload]) {
        self.canonicalJSON = canonicalJSON
        self.resources = resources
    }
}

public enum RuntimeConfigurationPreparer {
    public static let maximumProviderBytes = 32 * 1_048_576
    public static let maximumTotalProviderBytes = 128 * 1_048_576

    public static func prepare(
        canonicalJSON: Data,
        session: URLSession = .shared
    ) async throws -> PreparedRuntimeConfiguration {
        guard var configuration = try JSONSerialization.jsonObject(
            with: canonicalJSON
        ) as? [String: Any] else {
            throw RuntimeConfigurationPreparerError.rootMustBeMapping
        }

        var resources: [RuntimeBundlePayload] = []
        var totalBytes = 0
        for section in ["proxy-providers", "rule-providers"] {
            guard var providers = configuration[section] as? [String: Any] else { continue }
            for name in providers.keys.sorted() {
                guard var provider = providers[name] as? [String: Any],
                      (provider["type"] as? String)?.lowercased() == "http"
                else {
                    continue
                }
                guard let urlString = provider["url"] as? String,
                      let url = URL(string: urlString),
                      ["http", "https"].contains(url.scheme?.lowercased())
                else {
                    throw RuntimeConfigurationPreparerError.invalidProviderURL(
                        section: section,
                        name: name
                    )
                }

                var request = URLRequest(url: url)
                request.timeoutInterval = 30
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("ClashVergeIOS/1", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse,
                      200 ..< 300 ~= response.statusCode
                else {
                    throw RuntimeConfigurationPreparerError.providerResponseInvalid(
                        section: section,
                        name: name
                    )
                }
                guard data.count <= maximumProviderBytes else {
                    throw RuntimeConfigurationPreparerError.providerTooLarge(
                        section: section,
                        name: name,
                        maximumBytes: maximumProviderBytes
                    )
                }
                totalBytes += data.count
                guard totalBytes <= maximumTotalProviderBytes else {
                    throw RuntimeConfigurationPreparerError.totalProvidersTooLarge(
                        maximumBytes: maximumTotalProviderBytes
                    )
                }

                let relativePath = resourcePath(
                    section: section,
                    name: name,
                    url: url,
                    format: provider["format"] as? String
                )
                resources.append(RuntimeBundlePayload(relativePath: relativePath, data: data))
                provider["type"] = "file"
                provider["path"] = "./\(relativePath)"
                provider.removeValue(forKey: "url")
                provider.removeValue(forKey: "interval")
                providers[name] = provider
            }
            configuration[section] = providers
        }

        let rewrittenJSON = try JSONSerialization.data(
            withJSONObject: configuration,
            options: [.sortedKeys]
        )
        guard rewrittenJSON.count <= ConfigurationCompiler.maximumConfigurationBytes else {
            throw ConfigurationCompilerError.sizeLimitExceeded(
                subject: "Provider 本地化后的配置",
                maximumBytes: ConfigurationCompiler.maximumConfigurationBytes
            )
        }
        return PreparedRuntimeConfiguration(
            canonicalJSON: rewrittenJSON,
            resources: resources.sorted { $0.relativePath < $1.relativePath }
        )
    }

    private static func resourcePath(
        section: String,
        name: String,
        url: URL,
        format: String?
    ) -> String {
        let identity = Data("\(section)\u{0}\(name)\u{0}\(url.absoluteString)".utf8)
        let digest = SHA256.hash(data: identity)
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
        let normalizedFormat = format?.lowercased()
        let fileExtension: String
        if let normalizedFormat,
           ["mrs", "text", "yaml", "json"].contains(normalizedFormat)
        {
            fileExtension = normalizedFormat
        } else {
            fileExtension = "yaml"
        }
        return "resources/\(digest).\(fileExtension)"
    }
}

public enum RuntimeConfigurationPreparerError: LocalizedError, Equatable {
    case rootMustBeMapping
    case invalidProviderURL(section: String, name: String)
    case providerResponseInvalid(section: String, name: String)
    case providerTooLarge(section: String, name: String, maximumBytes: Int)
    case totalProvidersTooLarge(maximumBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .rootMustBeMapping:
            "运行配置的根节点必须是映射。"
        case let .invalidProviderURL(section, name):
            "\(section) 中的 \(name) 没有有效的 HTTP 或 HTTPS 地址。"
        case let .providerResponseInvalid(section, name):
            "下载 \(section) 中的 \(name) 时服务器没有返回成功响应。"
        case let .providerTooLarge(section, name, maximumBytes):
            "\(section) 中的 \(name) 超过大小限制（\(maximumBytes) 字节）。"
        case let .totalProvidersTooLarge(maximumBytes):
            "远程 Provider 总大小超过限制（\(maximumBytes) 字节）。"
        }
    }
}
