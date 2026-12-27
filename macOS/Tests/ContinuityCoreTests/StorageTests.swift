import Foundation
import Testing
@testable import ContinuityCore

struct StorageTests {
    @Test func negotiatedAndBounded() {
        #expect(Wire.Message("resume", files: true, storage: true).isValid)
        #expect(!Wire.Message("resume", storage: true).isValid)
        let header = String(repeating: "a", count: 32) + "\n"
        #expect(Wire.Message("storage-request", text: header + "{}").isValid)
        #expect(!Wire.Message("storage-result", text: header + String(repeating: "a", count: 16001)).isValid)
        #expect(!Wire.Message("storage-request", text: "invalid").isValid)
    }

    @Test func validateFolderBatches() {
        let job = StorageJob(copyName: nil) { _ in }
        func batch(_ name: String) -> StorageReply {
            StorageReply(status: "items", entries: [StorageEntry(name: name, isDirectory: false)])
        }
        guard case .none = job.consume(batch("hello.txt")),
              case .folder(let entries) = job.consume(StorageReply(status: "done", entries: nil)),
              case .failed = job.consume(batch("hello.txt")),
              case .failed = job.consume(batch("../outside")),
              case .denied = job.consume(StorageReply(status: "denied", entries: nil))
        else { Issue.record("Unexpected storage response"); return }
        #expect(entries.map(\.name) == ["hello.txt"])
    }
}
