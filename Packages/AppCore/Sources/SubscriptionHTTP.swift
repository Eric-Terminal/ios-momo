import Foundation

public struct SubscriptionValidators: Equatable, Sendable {
    public let entityTag: String?
    public let lastModified: String?

    public init(entityTag: String? = nil, lastModified: String? = nil) {
        self.entityTag = entityTag
        self.lastModified = lastModified
    }
}

public enum SubscriptionFetchResult: Equatable, Sendable {
    case notModified
    case updated(sourceYAML: String, validators: SubscriptionValidators)
}

public enum SubscriptionHTTP {
    public static func makeRequest(
        url: URL,
        validators: SubscriptionValidators = SubscriptionValidators()
    ) throws -> URLRequest {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw SubscriptionHTTPError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("ClashVergeIOS/1", forHTTPHeaderField: "User-Agent")
        if let entityTag = validators.entityTag, !entityTag.isEmpty {
            request.setValue(entityTag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = validators.lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        return request
    }

    public static func interpret(
        data: Data,
        response: URLResponse,
        maximumBytes: Int = ConfigurationCompiler.maximumConfigurationBytes
    ) throws -> SubscriptionFetchResult {
        guard let response = response as? HTTPURLResponse else {
            throw SubscriptionHTTPError.nonHTTPResponse
        }
        if response.statusCode == 304 {
            return .notModified
        }
        guard 200 ..< 300 ~= response.statusCode else {
            throw SubscriptionHTTPError.httpStatus(response.statusCode)
        }
        guard data.count <= maximumBytes else {
            throw SubscriptionHTTPError.responseTooLarge(maximumBytes)
        }
        guard let sourceYAML = String(data: data, encoding: .utf8) else {
            throw SubscriptionHTTPError.responseIsNotUTF8
        }
        return .updated(
            sourceYAML: sourceYAML,
            validators: SubscriptionValidators(
                entityTag: response.value(forHTTPHeaderField: "ETag"),
                lastModified: response.value(forHTTPHeaderField: "Last-Modified")
            )
        )
    }
}

public enum SubscriptionHTTPError: LocalizedError, Equatable {
    case invalidURL
    case nonHTTPResponse
    case httpStatus(Int)
    case responseTooLarge(Int)
    case responseIsNotUTF8

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "订阅地址必须是有效的 HTTP 或 HTTPS URL。"
        case .nonHTTPResponse:
            "订阅请求没有收到 HTTP 响应。"
        case let .httpStatus(status):
            "订阅服务器返回 HTTP \(status)。"
        case let .responseTooLarge(maximumBytes):
            "订阅内容超过大小限制（\(maximumBytes) 字节）。"
        case .responseIsNotUTF8:
            "订阅内容不是 UTF-8 文本。"
        }
    }
}
