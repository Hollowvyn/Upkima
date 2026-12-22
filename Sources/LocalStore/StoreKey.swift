import CryptoKit
import Foundation
import RuleApplication
import Security

enum StoreKey {
    // Keep tests isolated from the user's Keychain. Never store a test secret in the repo.
    static let testKey = SymmetricKey(size: .bits256)

    #if DEBUG
    private static let service = "local.FolderRules.debug.storage"
    private static let label = "Folder Rules Debug database key"
    #else
    private static let service = "local.FolderRules.storage"
    private static let label = "Folder Rules database key"
    #endif

    private static var item: [String: Any] {
        // The local file-based login Keychain supports ad-hoc signing without
        // provisioning entitlements. Never opt into iCloud Keychain sync.
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "database-key-v1"
        ]
    }

    static func verifyFreshInstallation() throws {
        if try existing() != nil {
            throw StorageError("The database is missing but its Keychain entry remains. Restore the saved Upkima data before continuing.")
        }
    }

    private static func existing() throws -> SymmetricKey? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 32 else {
                throw StorageError("Invalid Upkima database key. Restore your original Keychain entry.")
            }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw accessError(status) }
        return nil
    }

    static func local(createIfMissing: Bool) throws -> SymmetricKey {
        if let existing = try existing() { return existing }
        guard createIfMissing else {
            throw StorageError("The database key is missing. Restore the original Upkima Keychain entry, then retry.")
        }

        let key = SymmetricKey(size: .bits256)
        var newItem = item
        newItem[kSecAttrLabel as String] = label
        newItem[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let added = SecItemAdd(newItem as CFDictionary, nil)
        guard added == errSecSuccess else { throw accessError(added) }
        return key
    }

    private static func accessError(_ status: OSStatus) -> StorageError {
        StorageError("Cannot access the Upkima database key (\(status)). Unlock your login Keychain and allow access, then retry.")
    }
}
