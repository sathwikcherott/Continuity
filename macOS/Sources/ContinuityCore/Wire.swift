import CryptoKit
import Foundation
import Security

public struct ClipboardSetting: Equatable {
    public let enabled: Bool
    public let revision: Int

    public init(enabled: Bool, revision: Int) {
        self.enabled = enabled
        self.revision = revision
    }

    // Independent of service readiness. Concurrent edits at the same revision favor privacy.
    public func supersedes(_ other: Self) -> Bool {
        revision > other.revision || (revision == other.revision && !enabled && other.enabled)
    }
}

public enum Wire {
    public static let version = 1
    public static let serviceType = "_privcont._tcp"
    public static let frameLimit = 32_768
    public static let textLimit = 4_096
    public static let legacyFileLimit: Int64 = 16 * 1024 * 1024
    // The wire format uses signed 64-bit byte counts, not a product-specific cap.
    // Available space and the destination filesystem remain the practical limits.
    public static let fileLimit = Int64.max
    static let binaryChunkLimit = 256 * 1024
    static let chunkLimit = 12 * 1024

    public struct MirroredNotification: Codable, Equatable, Identifiable {
        public let id: String
        public let app: String
        public let title: String?
        public let body: String?
        public let icon: Data?

        var isValid: Bool {
            Wire.parseHex(id, bytes: 16) != nil && Wire.validDeviceName(app) &&
                (title.map { (1...640).contains($0.utf8.count) } ?? true) &&
                (body.map { (1...2_048).contains($0.utf8.count) } ?? true) &&
                (icon.map { (1...8192).contains($0.count) } ?? true)
        }
    }

    public struct Contact: Codable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let phones: [String]
        public let emails: [String]

        public init(id: String, name: String, phones: [String], emails: [String]) {
            self.id = id
            self.name = name
            self.phones = phones
            self.emails = emails
        }

        var isValid: Bool {
            Wire.parseHex(id, bytes: 32) != nil && name.utf8.count <= 512 &&
                phones.count + emails.count <= 32 &&
                (phones + emails).allSatisfy { (1...256).contains($0.utf8.count) } &&
                (phones + emails).reduce(0) { $0 + $1.utf8.count } <= 4_096
        }
    }

    public struct SMS: Decodable, Identifiable {
        public let id: Int64
        public let thread: Int64
        public let address: String
        public let body: String
        public let date: Int64
        public let outgoing: Bool

        var valid: Bool {
            id > 0 && thread > 0 && date >= 0 && (1...255).contains(address.utf8.count) &&
                !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
                (1...4096).contains(body.utf8.count)
        }
    }

    public static func smsDraft(address: String, body: String) -> String? {
        guard address.utf8.count <= 40,
              address.utf8.contains(where: { (48...57).contains($0) }),
              address.utf8.allSatisfy({ (48...57).contains($0) || [32, 40, 41, 43, 45].contains($0) }),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= textLimit else { return nil }
        return address + "\n" + body
    }

    static func splitSMSFrame(_ text: String?) -> (String, String)? {
        guard let text, let separator = text.firstIndex(of: "\n") else { return nil }
        return (String(text[..<separator]), String(text[text.index(after: separator)...]))
    }

    private static func validSMSDraft(_ text: String?) -> Bool {
        guard let (address, body) = splitSMSFrame(text) else { return false }
        return smsDraft(address: address, body: body) != nil
    }

    public struct PhoneState: Codable, Equatable {
        public let batteryLevel: Int?
        public let usbPowered: Bool
        public let charging: Bool
        public let batteryFull: Bool
        public let dndEnabled: Bool?
        public let dndAllowed: Bool
        public let soundMode: String?

        var isValid: Bool {
            let validBattery = batteryLevel.map { (0...100).contains($0) } ?? true
            let validSound = soundMode.map { ["sound", "vibrate", "mute"].contains($0) } ?? true
            return validBattery && validSound
        }

        public func withSoundMode(_ soundMode: String?) -> PhoneState {
            PhoneState(
                batteryLevel: batteryLevel,
                usbPowered: usbPowered,
                charging: charging,
                batteryFull: batteryFull,
                dndEnabled: dndEnabled,
                dndAllowed: dndAllowed,
                soundMode: soundMode
            )
        }
    }

    public struct Message: Codable, Equatable {
        public let v: Int
        public let type: String
        public let token: String?
        public let text: String?
        let fileId: String?
        let files: Bool?
        let fileCancel: Bool?
        let fileSize: Int64?
        let clipboard: Bool?
        let clipboardUpload: Bool?
        let clipboardSync: Bool?
        let largeFiles: Bool?
        let macName: String?
        let galaxyM34: Bool?
        let phoneName: String?
        let notifications: Bool?
        let notification: MirroredNotification?
        let deviceControls: Bool?
        let phoneState: PhoneState?
        let contacts: Bool?
        let contact: Contact?
        let sms: Bool?
        let smsDirect: Bool?
        let storage: Bool?
        let photos: Bool?
        let filePreview: Bool?
        let mirror: Bool?

        public init(_ type: String, token: String? = nil, text: String? = nil,
                    fileId: String? = nil, files: Bool? = nil, fileCancel: Bool? = nil, fileSize: Int64? = nil,
                    clipboard: Bool? = nil, largeFiles: Bool? = nil, macName: String? = nil,
                    galaxyM34: Bool? = nil, phoneName: String? = nil, notifications: Bool? = nil,
                    notification: MirroredNotification? = nil, deviceControls: Bool? = nil, phoneState: PhoneState? = nil,
                    contacts: Bool? = nil, contact: Contact? = nil, sms: Bool? = nil, smsDirect: Bool? = nil, photos: Bool? = nil, filePreview: Bool? = nil, mirror: Bool? = nil,
                    clipboardUpload: Bool? = nil, clipboardSync: Bool? = nil, storage: Bool? = nil) {
            self.v = Wire.version
            self.type = type
            self.token = token
            self.text = text
            self.fileId = fileId
            self.files = files
            self.fileCancel = fileCancel
            self.fileSize = fileSize
            self.clipboard = clipboard
            self.clipboardUpload = clipboardUpload
            self.clipboardSync = clipboardSync
            self.largeFiles = largeFiles
            self.macName = macName
            self.galaxyM34 = galaxyM34
            self.phoneName = phoneName
            self.notifications = notifications
            self.notification = notification
            self.deviceControls = deviceControls
            self.phoneState = phoneState
            self.contacts = contacts
            self.contact = contact
            self.sms = sms
            self.smsDirect = smsDirect
            self.storage = storage
            self.photos = photos
            self.filePreview = filePreview
            self.mirror = mirror
        }

        public var isValid: Bool {
            guard v == Wire.version else { return false }
            if clipboardSync != nil, clipboard != true || !["pair", "resume", "ready"].contains(type) { return false }
            if clipboardUpload != nil, clipboard != true || !["pair", "resume", "ready"].contains(type) { return false }
            if deviceControls != nil, !["pair", "resume", "ready"].contains(type) { return false }
            if sms != nil, !["pair", "resume", "ready"].contains(type) { return false }
            if smsDirect != nil, sms != true { return false }
            if mirror != nil && !["pair", "resume", "ready"].contains(type) { return false }
            if storage != nil, files != true || !["pair", "resume", "ready"].contains(type) { return false }
            if photos != nil, !["pair", "resume", "ready"].contains(type) { return false }
            if contacts != nil, !["pair", "resume", "ready"].contains(type) { return false }
            if contact != nil, type != "contact" { return false }
            if phoneState != nil, type != "phone-state" { return false }
            if notifications != nil, !["pair", "resume", "ready", "notification-state"].contains(type) { return false }
            if notification != nil, type != "notification" { return false }
            if let macName, type != "ready" || !Wire.validDeviceName(macName) { return false }
            if let phoneName, (type != "pair" && type != "resume") || !Wire.validDeviceName(phoneName) { return false }
            if galaxyM34 != nil, type != "pair", type != "resume" { return false }
            if filePreview != nil, type != "file-start" || filePreview != true { return false }
            if type.hasPrefix("file-") {
                guard token == nil, files == nil, fileCancel == nil, clipboard == nil, largeFiles == nil, let fileId, Wire.parseHex(fileId, bytes: 16) != nil,
                      let text else { return false }
                if let fileSize, type != "file-start" || !(0...Wire.fileLimit).contains(fileSize) { return false }
                switch type {
                case "file-start": return Wire.validFilename(text)
                case "file-chunk": return Wire.chunk(text) != nil
                case "file-end": return Wire.parseHex(text, bytes: 32) != nil
                case "file-cancel": return text == "cancelled"
                case "file-result": return ["saved", "failed", "cancelled"].contains(text)
                default: return false
                }
            }
            if ["clipboard-start", "clipboard-chunk", "clipboard-end"].contains(type) {
                guard token == nil, files == nil, fileCancel == nil, clipboard == nil, largeFiles == nil,
                      fileSize == nil, let fileId, Wire.parseHex(fileId, bytes: 16) != nil else { return false }
                switch type {
                case "clipboard-start", "clipboard-end": return text == nil
                case "clipboard-chunk": return text.map { Wire.chunk($0) != nil } == true
                default: return false
                }
            }
            guard fileId == nil, fileSize == nil, fileCancel != true || files == true, largeFiles != true || files == true,
                  (files == nil && fileCancel == nil && largeFiles == nil) || ["pair", "resume", "ready"].contains(type) else { return false }
            guard clipboard == nil || ["pair", "resume", "ready", "clipboard-state", "clipboard-setting"].contains(type) else { return false }
            switch type {
            case "mirror-status":
                return token == nil && ["sharing", "stopped"].contains(text ?? "")
            case "mirror-stop":
                return token == nil && text == nil
            case "mirror-input":
                return token == nil && (1...1024).contains(text?.utf8.count ?? 0)
            case "photos-cancel-video":
                return token == nil && text.map { Wire.parseHex($0, bytes: 16) != nil } == true
            case "photos-access":
                return token == nil && ["allowed", "denied"].contains(text ?? "")
            case "storage-request", "storage-result":
                guard token == nil, let (id, payload) = Wire.splitSMSFrame(text),
                      Wire.parseHex(id, bytes: 16) != nil else { return false }
                return (1...16_000).contains(payload.utf8.count)
            case "photos-request", "photos-result":
                guard token == nil, let (id, payload) = Wire.splitSMSFrame(text),
                      Wire.parseHex(id, bytes: 16) != nil else { return false }
                return (1...(type == "photos-request" ? 512 : 24_000)).contains(payload.utf8.count)
            case "sms-request", "sms-end", "sms-denied", "sms-error":
                return token == nil && text == nil
            case "sms-send-access":
                return token == nil && ["allowed", "denied"].contains(text ?? "")
            case "sms-send", "sms-result":
                guard token == nil, let (id, payload) = Wire.splitSMSFrame(text),
                      Wire.parseHex(id, bytes: 16) != nil else { return false }
                if type == "sms-result" {
                    return ["sent", "denied", "no-sim", "failed", "partial", "unknown", "busy"].contains(payload)
                }
                return Wire.validSMSDraft(payload)
            case "sms-compose":
                return token == nil && Wire.validSMSDraft(text)
            case "sms-item":
                return token == nil && text.map { (1...8192).contains($0.utf8.count) } == true
            case "contact":
                return contact?.isValid == true && token == nil && text == nil
            case "contacts-access":
                return token == nil && (text == "allowed" || text == "denied")
            case "contacts-request", "contacts-begin", "contacts-end", "contacts-error":
                return token == nil && text == nil
            case "phone-state":
                return phoneState?.isValid == true && token == nil && text == nil
            case "dnd-set":
                return token == nil && (text == "on" || text == "off")
            case "dnd-result":
                return token == nil && ["on", "off", "denied", "failed"].contains(text ?? "")
            case "sound-set":
                return token == nil && ["sound", "vibrate", "mute"].contains(text ?? "")
            case "sound-result":
                return token == nil && ["sound", "vibrate", "mute", "denied", "failed"].contains(text ?? "")
            case "notification-state":
                return notifications != nil && token == nil && text == nil
            case "notification":
                return notification?.isValid == true && token == nil && text == nil
            case "clipboard-setting":
                guard clipboard != nil, token == nil, let text else { return false }
                return (1...15).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
            case "clipboard-state":
                return clipboard != nil && token == nil && text == nil && files == nil && fileCancel == nil
            case "clipboard-result":
                return token == nil && ["copied", "disabled", "failed"].contains(text ?? "")
            case "pair":
                return token.map { Wire.parseHex($0, bytes: 32) != nil } == true && text == nil
            case "resume", "ready", "ping", "pong":
                return token == nil && text == nil
            case "text", "clipboard":
                return token == nil && text.map { (1...Wire.textLimit).contains($0.utf8.count) } == true
            default:
                return false
            }
        }
    }

    static func validDeviceName(_ name: String) -> Bool {
        (1...255).contains(name.utf8.count) &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            name.unicodeScalars.allSatisfy {
                !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .control
            }
    }

    static func validFilename(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !name.hasPrefix(".") &&
            (1...180).contains(name.utf8.count) && name.unicodeScalars.allSatisfy {
                !"/\\:".unicodeScalars.contains($0) &&
                $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
            }
    }

    static func chunk(_ value: String) -> Data? {
        guard (4...(chunkLimit * 4 / 3)).contains(value.utf8.count),
              let bytes = Data(base64Encoded: value), (1...chunkLimit).contains(bytes.count),
              bytes.base64EncodedString() == value else { return nil }
        return bytes
    }

    public static func frame(_ message: Message) throws -> Data {
        guard message.isValid else { throw WireError.invalidMessage }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let payload = try encoder.encode(message)
        guard payload.count <= frameLimit else { throw WireError.invalidMessage }
        var size = UInt32(payload.count).bigEndian
        return withUnsafeBytes(of: &size) { Data($0) } + payload
    }

    static func payloadSize(_ prefix: Data) -> Int? {
        guard prefix.count == 4 else { return nil }
        let size = prefix.reduce(0) { ($0 << 8) | Int($1) }
        return (1...frameLimit).contains(size) ? size : nil
    }

    static func binaryFrame(_ bytes: Data) -> Data {
        precondition((1...binaryChunkLimit).contains(bytes.count))
        var header = (UInt32(bytes.count) | 0x8000_0000).bigEndian
        return withUnsafeBytes(of: &header) { Data($0) } + bytes
    }

    static func mirrorPayloadSize(_ prefix: Data) -> Int? {
        guard prefix.count == 4 else { return nil }
        let header = prefix.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard header & 0xc000_0000 == 0xc000_0000 else { return nil }
        let size = Int(header & 0x3fff_ffff)
        return (1...256 * 1024).contains(size) ? size : nil
    }

    static func binaryPayloadSize(_ prefix: Data) -> Int? {
        guard prefix.count == 4, let first = prefix.first, first & 0x80 != 0 else { return nil }
        let size = prefix.dropFirst().reduce(Int(first & 0x7f)) { ($0 << 8) | Int($1) }
        return (1...binaryChunkLimit).contains(size) ? size : nil
    }

    static func decode(_ payload: Data) throws -> Message {
        let message = try JSONDecoder().decode(Message.self, from: payload)
        guard message.isValid else { throw WireError.invalidMessage }
        return message
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func parseHex(_ value: String, bytes: Int) -> Data? {
        let ascii = Array(value.utf8)
        guard ascii.count == bytes * 2 else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var result = Data()
        for index in stride(from: 0, to: ascii.count, by: 2) {
            guard let high = nibble(ascii[index]), let low = nibble(ascii[index + 1]) else { return nil }
            result.append(high << 4 | low)
        }
        return result
    }

    static func equalSecret(_ left: Data, _ right: Data) -> Bool {
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func pin(_ certificate: SecCertificate) -> String {
        hex(SHA256.hash(data: SecCertificateCopyData(certificate) as Data))
    }

    public static func serviceName(for pin: String) -> String {
        "continuity-" + String(pin.prefix(32))
    }
}

enum WireError: Error {
    case invalidMessage
}
