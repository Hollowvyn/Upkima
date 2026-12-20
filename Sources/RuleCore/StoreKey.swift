import CryptoKit
import Foundation
import Security

enum StoreKey {
    // Keep tests isolated from the user's Keychain. Never store a test secret in the repo.
    static let testKey = SymmetricKey(size: .bits256)

    static func local(createIfMissing: Bool) throws -> SymmetricKey {
        // The local file-based login Keychain supports ad-hoc signing without
        // provisioning entitlements. Never opt into iCloud Keychain sync.
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.FolderRules.storage",
            kSecAttrAccount as String: "database-key-v1"
        ]
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 32 else {
                throw StorageError("Invalid Folder Rules database key. Restore your original Keychain entry.")
            }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw accessError(status) }
        guard createIfMissing else {
            throw StorageError("The database key is missing. Restore the original Folder Rules Keychain entry, then retry.")
        }

        let key = SymmetricKey(size: .bits256)
        var newItem = item
        newItem[kSecAttrLabel as String] = "Folder Rules database key"
        newItem[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let added = SecItemAdd(newItem as CFDictionary, nil)
        guard added == errSecSuccess else { throw accessError(added) }
        return key
    }

    private static func accessError(_ status: OSStatus) -> StorageError {
        StorageError("Cannot access the Folder Rules database key (\(status)). Unlock your login Keychain and allow access, then retry.")
    }
}
