import Foundation
import Security

public struct SubscriptionSecretStore: Sendable {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    public func saveURL(_ value: String, profileID: UUID) throws {
        let account = profileID.uuidString.lowercased()
        let baseQuery = query(account: account)
        let data = Data(value.utf8)
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SubscriptionSecretStoreError.keychain(updateStatus)
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SubscriptionSecretStoreError.keychain(addStatus)
        }
    }

    public func loadURL(profileID: UUID) throws -> String {
        var lookup = query(account: profileID.uuidString.lowercased())
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        guard status != errSecItemNotFound else {
            throw SubscriptionSecretStoreError.notFound
        }
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else {
            throw SubscriptionSecretStoreError.keychain(status)
        }
        return value
    }

    public func deleteURL(profileID: UUID) throws {
        let status = SecItemDelete(
            query(account: profileID.uuidString.lowercased()) as CFDictionary
        )
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SubscriptionSecretStoreError.keychain(status)
        }
    }

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

public enum SubscriptionSecretStoreError: LocalizedError, Equatable {
    case notFound
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .notFound:
            "没有找到该订阅的私密地址。"
        case let .keychain(status):
            "访问钥匙串失败（OSStatus \(status)）。"
        }
    }
}
