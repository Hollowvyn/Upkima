import CryptoKit
import Foundation
import RuleApplication

enum RecordKind: String, CaseIterable {
    case identity = "store-identity-v1"
    case configuration = "configuration-v1"
    case activity = "activity-v1"
    case intent = "intent-v1"
    case exclusions = "exclusions-v1"
    case checkpoints = "watch-checkpoints-v1"
    case work = "file-work-v1"
    case workPage = "file-work-page-v1"
    case appUpdates = "app-updates-v1"
    case applicationManagement = "application-management-v1"
}

struct StoreCodec {
    let key: SymmetricKey

    func seal(_ value: some Encodable, kind: RecordKind, generation: UUID? = nil, ordinal: Int = 0,
              recordName: String? = nil) throws -> Data {
        let plaintext = try JSONEncoder().encode(value)
        let box = try AES.GCM.seal(plaintext, using: key,
                                  authenticating: associatedData(recordName ?? kind.rawValue, generation, ordinal))
        guard let data = box.combined else { throw StorageError("Could not encrypt the local record.") }
        return data
    }

    func unseal(_ record: Data, kind: RecordKind, generation: UUID? = nil, ordinal: Int = 0,
                recordName: String? = nil) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: record)
            return try AES.GCM.open(box, using: key, authenticating: associatedData(recordName ?? kind.rawValue, generation, ordinal))
        } catch {
            throw StorageError("Could not read saved data. Check the database backup and matching Keychain entry.")
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from record: Data, kind: RecordKind,
                              generation: UUID? = nil, ordinal: Int = 0, recordName: String? = nil) throws -> T {
        let plaintext = try unseal(record, kind: kind, generation: generation, ordinal: ordinal, recordName: recordName)
        do { return try JSONDecoder().decode(type, from: plaintext) }
        catch { throw StorageError("A saved Upkima record has an unsupported format.") }
    }

    private func associatedData(_ name: String, _ generation: UUID?, _ ordinal: Int) -> Data {
        if let generation {
            return Data("FolderRules.SwiftData.v1|\(generation.uuidString)|\(name)|\(ordinal)".utf8)
        }
        return Data(name.utf8)
    }
}
