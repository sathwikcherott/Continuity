import CryptoKit
import Foundation

final class IncomingFile {
    private static let storageHeadroom: Int64 = 1_024 * 1_024
    let id: String
    let name: String
    let total: Int64?
    private let directory: URL
    private let limit: Int64
    private let staging: URL
    private var handle: FileHandle?
    private var hash = SHA256()
    private var published = false
    private(set) var size: Int64 = 0

    init(id: String, name: String, total: Int64?, limit: Int64, directory: URL) throws {
        guard Wire.validFilename(name) else { throw WireError.invalidMessage }
        guard total.map({ (0...limit).contains($0) }) ?? true else { throw FileTransferError.tooLarge }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if let total, !Self.hasAvailableSpace(total: total, directory: directory) {
            throw FileTransferError.insufficientStorage
        }
        let temporary = directory.appendingPathComponent(".continuity-\(UUID().uuidString).part")
        try Data().write(to: temporary, options: .withoutOverwriting)
        do {
            handle = try FileHandle(forWritingTo: temporary)
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
        self.id = id
        self.name = name
        self.total = total
        self.limit = limit
        self.directory = directory
        self.staging = temporary
    }

    deinit { discard() }

    func append(_ chunk: Data) throws {
        guard let handle else { throw FileTransferError.closed }
        guard Int64(chunk.count) <= (total ?? limit) - size else { throw FileTransferError.tooLarge }
        try handle.write(contentsOf: chunk)
        hash.update(data: chunk)
        size += Int64(chunk.count)
    }

    func save(digest: String) throws -> String {
        guard let handle else { throw FileTransferError.closed }
        defer { if !published { discard() } }
        try handle.close()
        self.handle = nil
        guard (total == nil || total == size), digest == Wire.hex(hash.finalize()) else {
            throw FileTransferError.checksum
        }
        let manager = FileManager.default
        let filename: String
        do {
            try manager.moveItem(at: staging, to: directory.appendingPathComponent(name))
            filename = name
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let unique = "\(UUID().uuidString.prefix(8))-\(name)"
            try manager.moveItem(at: staging, to: directory.appendingPathComponent(unique))
            filename = unique
        }
        published = true
        return filename
    }

    private func discard() {
        try? handle?.close()
        handle = nil
        if !published { try? FileManager.default.removeItem(at: staging) }
    }

    static func hasAvailableSpace(total: Int64, directory: URL) -> Bool {
        guard let free = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber else {
            return false
        }
        let available = free.int64Value
        return available >= storageHeadroom && total <= available - storageHeadroom
    }
}

enum FileTransferError: Error {
    case tooLarge, insufficientStorage, checksum, closed
}
