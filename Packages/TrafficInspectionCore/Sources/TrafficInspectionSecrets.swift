import Foundation
import Security

public protocol TrafficInspectionSecretStore: Sendable {
    func savePrivateKey(_ data: Data, accessGroup: String) throws
    func loadPrivateKey(accessGroup: String) throws -> Data?
    func deletePrivateKey(accessGroup: String) throws
}

public struct KeychainTrafficInspectionSecretStore: TrafficInspectionSecretStore {
    private static let service = "io.ios-momo.traffic-inspection"
    private static let account = "root-ca-p256"

    public init() {}

    public func savePrivateKey(_ data: Data, accessGroup: String) throws {
        try deletePrivateKey(accessGroup: accessGroup)
        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account,
            kSecAttrAccessGroup: accessGroup,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: data,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw TrafficInspectionKeychainError.operationFailed("保存", status)
        }
    }

    public func loadPrivateKey(accessGroup: String) throws -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account,
            kSecAttrAccessGroup: accessGroup,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw TrafficInspectionKeychainError.operationFailed("读取", status)
        }
        return data
    }

    public func deletePrivateKey(accessGroup: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account,
            kSecAttrAccessGroup: accessGroup,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TrafficInspectionKeychainError.operationFailed("删除", status)
        }
    }
}

public enum TrafficInspectionKeychainError: LocalizedError {
    case operationFailed(String, OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .operationFailed(operation, status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
            return "无法从共享钥匙串\(operation)流量检查私钥：\(message)（\(status)）。"
        }
    }
}
