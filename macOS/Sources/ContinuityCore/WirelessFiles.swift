import Foundation

public struct StorageEntry: Codable, Sendable {
    public let name: String
    public let isDirectory: Bool
}

public enum StorageResult: Sendable {
    case folder([StorageEntry])
    case saved(String)
    case denied, busy, failed
}

struct StorageRequest: Encodable {
    let action: String
    let path: [String]
}

struct StorageReply: Decodable {
    let status: String
    let entries: [StorageEntry]?
}

// Confined to ContinuityServer's serial queue. Each job owns a single continuation.
final class StorageJob {
    let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let copyName: String?
    let completion: (StorageResult) -> Void
    private var names: Set<Data> = []
    private var entries: [StorageEntry] = []

    init(copyName: String?, completion: @escaping (StorageResult) -> Void) {
        self.copyName = copyName
        self.completion = completion
    }

    func consume(_ reply: StorageReply) -> StorageResult? {
        switch reply.status {
        case "items" where copyName == nil:
            guard let batch = reply.entries, (1...32).contains(batch.count),
                  entries.count + batch.count <= 50_000 else { return .failed }
            for entry in batch {
                guard Wire.validFilename(entry.name), names.insert(Data(entry.name.utf8)).inserted else {
                    return .failed
                }
                entries.append(entry)
            }
            return nil
        case "done" where copyName == nil: return .folder(entries)
        case "denied": return .denied
        case "busy": return .busy
        default: return .failed
        }
    }
}
