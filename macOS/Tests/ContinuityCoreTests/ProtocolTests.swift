import Foundation
import CryptoKit
import Security
import Testing
import Vision
@testable import ContinuityCore

struct ProtocolTests {
    @Test func clipboardSettingConflicts() {
        let off = ClipboardSetting(enabled: false, revision: 2)
        let on = ClipboardSetting(enabled: true, revision: 2)
        #expect(off.supersedes(on))
        #expect(!on.supersedes(off))
        #expect(!off.supersedes(off))
        #expect(ClipboardSetting(enabled: true, revision: 3).supersedes(off))
        #expect(!ClipboardSetting(enabled: false, revision: 1).supersedes(on))
    }

    @Test func incompleteAndInvalidFilesNeverPublish() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let bytes = Data("test content".utf8)
        func incoming(total: Int64? = nil) throws -> IncomingFile {
            try IncomingFile(id: "test", name: "test.png", total: total,
                             limit: Wire.fileLimit, directory: directory)
        }
        var partial: IncomingFile? = try incoming()
        try partial?.append(Data(bytes.prefix(4)))
        partial = nil
        #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)

        let invalid = try incoming()
        try invalid.append(bytes)
        #expect(throws: FileTransferError.self) {
            try invalid.save(digest: String(repeating: "0", count: 64))
        }
        #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)

        let digest = Wire.hex(SHA256.hash(data: bytes))
        let short = try incoming(total: Int64(bytes.count) + 1)
        try short.append(bytes)
        #expect(throws: FileTransferError.self) { try short.save(digest: digest) }
        #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)

        let firstFile = try incoming()
        try firstFile.append(bytes)
        let first = try firstFile.save(digest: digest)
        let nextFile = try incoming()
        try nextFile.append(bytes)
        let next = try nextFile.save(digest: digest)
        #expect(first == "test.png")
        #expect(first != next)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).sorted() == [first, next].sorted())
        #expect(try Data(contentsOf: directory.appendingPathComponent(first)) == bytes)
        #expect(try Data(contentsOf: directory.appendingPathComponent(next)) == bytes)
    }

    @Test func streamsLargeFileChunksToDisk() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let chunk = Data(repeating: 0x5a, count: Wire.binaryChunkLimit)
        let testFourGiB = ProcessInfo.processInfo.environment["CONTINUITY_TEST_4GIB"] == "1"
        let length: Int64 = testFourGiB ? 4 * 1_024 * 1_024 * 1_024 : 32 * 1_024 * 1_024
        let repetitions = Int(length / Int64(chunk.count))
        let incoming = try IncomingFile(id: "test", name: "large.bin", total: length,
                                        limit: Wire.fileLimit, directory: directory)
        var hash = SHA256()
        for _ in 0..<repetitions {
            try incoming.append(chunk)
            hash.update(data: chunk)
        }
        let name = try incoming.save(digest: Wire.hex(hash.finalize()))
        let size = try directory.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize
        #expect(size.map { Int64($0) } == length)
        let frame = Wire.binaryFrame(chunk)
        #expect(Wire.binaryPayloadSize(Data(frame.prefix(4))) == Wire.binaryChunkLimit)
        #expect(Data(frame.dropFirst(4)) == chunk)
        #expect(Wire.binaryPayloadSize(Data([0x80, 0, 0, 0])) == nil)
        #expect(Wire.binaryPayloadSize(Data([0x80, 4, 0, 1])) == nil)
    }

    @Test func readsSharedWireFixtures() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/v1-fixtures.json")
        let data = try Data(contentsOf: fixtureURL)
        let fixture = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(fixture["messages"] as? [[String: Any]])
        for raw in messages {
            let message = try Wire.decode(JSONSerialization.data(withJSONObject: raw))
            #expect(message.type == raw["type"] as? String)
            let encoded = try Wire.frame(message)
            #expect(Wire.payloadSize(Data(encoded.prefix(4))) == encoded.count - 4)
            #expect(try Wire.decode(Data(encoded.dropFirst(4))) == message)
        }
        let invalid = try #require(fixture["invalidMessages"] as? [[String: Any]])
        for raw in invalid {
            let payload = try JSONSerialization.data(withJSONObject: raw)
            #expect(throws: (any Error).self) { try Wire.decode(payload) }
        }
        let offer = try #require(fixture["offer"] as? String)
        let parts = offer.split(separator: "/")
        let pin = String(parts[3])
        let token = try #require(Wire.parseHex(String(parts[4]), bytes: 32))
        #expect(Pairing.Offer(token: token, expires: .distantFuture).url(pin: pin) == offer)
        #expect(Wire.serviceName(for: pin) == fixture["serviceName"] as? String)
    }

    @Test func enforcesFrameAndUtf8Limits() throws {
        #expect(Wire.payloadSize(Data([0, 0, 0, 0])) == nil)
        #expect(Wire.payloadSize(Data([0xff, 0xff, 0xff, 0xff])) == nil)
        #expect(Wire.payloadSize(Data([0, 0, 0x80, 1])) == nil)
        #expect(Wire.payloadSize(Data([0, 0, 0x80, 0])) == Wire.frameLimit)
        let controls = Wire.Message("text", text: String(repeating: "\u{0000}", count: Wire.textLimit))
        #expect(try Wire.decode(Data(Wire.frame(controls).dropFirst(4))) == controls)
        #expect(!Wire.Message("text", text: String(repeating: "あ", count: 1366)).isValid)
        #expect(Wire.Message("file-start", text: "archive.bin",
                             fileId: "1234567890abcdef1234567890abcdef", fileSize: .max).isValid)
    }

    @Test func pairingTransitionsAndReconnect() throws {
        var state = Pairing()
        let clock = Date()
        func authorize(_ message: Wire.Message, pin: String, now: Date) -> Bool {
            state.authorize(message, pin: pin, now: now)
        }
        let first = try state.createOffer(now: clock)
        let current = try state.createOffer(now: clock)
        let oldMessage = Wire.Message("pair", token: Wire.hex(first.token))
        let message = Wire.Message("pair", token: Wire.hex(current.token))
        #expect(!authorize(oldMessage, pin: "phone", now: clock))
        #expect(!authorize(message, pin: "phone", now: clock.addingTimeInterval(120)))
        #expect(!authorize(Wire.Message("resume"), pin: "phone", now: clock))
        #expect(authorize(message, pin: "phone", now: clock))
        #expect(state.offer == nil)
        #expect(!state.allowsHandshake(pin: "other", now: clock))
        #expect(!authorize(message, pin: "other", now: clock))
        #expect(authorize(message, pin: "phone", now: clock))
        #expect(authorize(Wire.Message("resume"), pin: "phone", now: clock))
        state = Pairing()
        #expect(!authorize(Wire.Message("resume"), pin: "phone", now: clock))
    }

    @Test func qrRendersAnOfferWithAQuietZone() throws {
        var pairing = Pairing()
        let pin = String(repeating: "ab", count: 32)
        let first = try pairing.createOffer().url(pin: pin, address: "192.168.1.2", port: 50_000)
        let next = try pairing.createOffer().url(pin: pin)
        let code = try #require(PairingQRCode.image(for: first))
        let replacement = try #require(PairingQRCode.image(for: next))
        let pixels = try #require(code.dataProvider?.data as Data?)
        let replacementPixels = try #require(replacement.dataProvider?.data as Data?)
        #expect(code.width == code.height)
        #expect(code.width >= 116)
        #expect(pixels != replacementPixels)
        #expect(pixels.contains(0))
        let detectQR = VNDetectBarcodesRequest()
        detectQR.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: code).perform([detectQR])
        #expect(detectQR.results?.first?.payloadStringValue == first)
        #expect(first.hasSuffix("/192.168.1.2/50000"))
        for row in 0..<16 {
            let start = row * code.bytesPerRow
            for column in 0..<code.width {
                let pixel = start + column * (code.bitsPerPixel / 8)
                #expect(Array(pixels[pixel..<(pixel + 3)]) == [255, 255, 255])
            }
        }
    }

    @Test func certificateBindsToSigningKey() throws {
        let key = try MacIdentity.makeKey()
        let differentKey = try MacIdentity.makeKey()
        let certificateData = try LocalCertificate.make(key: key)
        let certificate = try #require(SecCertificateCreateWithData(nil, certificateData as CFData))
        let publicKey = try #require(SecCertificateCopyKey(certificate))
        #expect(Wire.pin(certificate).count == 64)
        #expect(SecIdentityCreate(nil, certificate, key) != nil)
        #expect(SecIdentityCreate(nil, certificate, differentKey) == nil)
        let sample = Data("identity proof".utf8)
        let signature = try #require(SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256,
                                                          sample as CFData, nil))
        #expect(SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256,
                                      sample as CFData, signature, nil))
    }
}
