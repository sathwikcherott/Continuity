import Foundation
import Security

public struct MacIdentity {
    let identity: SecIdentity
    public let pin: String

    public static func load(defaults: UserDefaults = .standard) throws -> Self {
        let tag = Data("local.continuity.mac.tls-key.v1".utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        let key: SecKey
        switch status {
        case errSecSuccess:
            guard let item, CFGetTypeID(item) == SecKeyGetTypeID() else { throw IdentityError.invalid }
            key = item as! SecKey
        case errSecItemNotFound:
            key = try makeKey(permanentTag: tag)
        default:
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        let certKey = "identityCertificateV1"
        if let data = defaults.data(forKey: certKey),
           let certificate = SecCertificateCreateWithData(nil, data as CFData),
           let identity = SecIdentityCreate(nil, certificate, key) {
            return Self(identity: identity, pin: Wire.pin(certificate))
        }
        let data = try LocalCertificate.make(key: key)
        guard let certificate = SecCertificateCreateWithData(nil, data as CFData),
              let identity = SecIdentityCreate(nil, certificate, key) else { throw IdentityError.invalid }
        defaults.set(data, forKey: certKey)
        return Self(identity: identity, pin: Wire.pin(certificate))
    }

    /// Signs a small probe payload with the stored private key so macOS Keychain
    /// prompts for access immediately if this build's signature is not yet trusted.
    @discardableResult
    public func unlockKey() -> Bool {
        var privateKey: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess,
              let key = privateKey else { return false }
        var failure: Unmanaged<CFError>?
        let probe = Data("continuity-keychain-probe".utf8) as CFData
        guard SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, probe, &failure) != nil else {
            _ = failure?.takeRetainedValue()
            return false
        }
        return true
    }

    static func makeKey(permanentTag: Data? = nil) throws -> SecKey {
        var options: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256
        ]
        if let permanentTag {
            options[kSecPrivateKeyAttrs as String] = [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: permanentTag,
                kSecAttrIsExtractable as String: false
            ]
        } else {
            // In-memory key generation can use the modern Security implementation
            // without a signed keychain access group or persisted items.
            options[kSecUseDataProtectionKeychain as String] = true
        }
        var failure: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(options as CFDictionary, &failure) else {
            if let failure { throw failure.takeRetainedValue() }
            throw IdentityError.invalid
        }
        return key
    }
}

enum IdentityError: LocalizedError {
    case invalid

    var errorDescription: String? { "Could not load or create the Mac’s TLS identity." }
}

// Encodes one fixed X.509 certificate profile. Security generates the key and signs the certificate.
enum LocalCertificate {
    static func make(key: SecKey, now: Date = Date()) throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              point.count == 65 else { throw IdentityError.invalid }
        let signature = der(0x30, der(0x06, Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02])))
        let curve = der(0x30,
            der(0x06, Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01])),
            der(0x06, Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07])))
        let subject = der(0x30, der(0x31, der(0x30,
            der(0x06, Data([0x55, 0x04, 0x03])),
            der(0x0c, Data("Continuity Local Device".utf8)))))
        var serial = try randomBytes(count: 16)
        serial[0] = (serial[0] & 0x3f) | 0x40
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(secondsFromGMT: 0)
        clock.calendar = Calendar(identifier: .gregorian)
        func certificateTime(_ date: Date) -> Data {
            let year = clock.calendar.component(.year, from: date)
            let format: UInt8 = (1950..<2050).contains(year) ? 0x17 : 0x18
            clock.dateFormat = format == 0x17 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
            return der(format, Data(clock.string(from: date).utf8))
        }
        let validity = der(0x30, certificateTime(now.addingTimeInterval(-86_400)),
                           certificateTime(now.addingTimeInterval(10 * 365 * 86_400)))
        let info = der(0x30, der(0xa0, der(0x02, Data([2]))), der(0x02, serial),
            signature, subject, validity, subject, der(0x30, curve, der(0x03, Data([0]) + point)))
        var failure: Unmanaged<CFError>?
        guard let signed = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256,
                                                info as CFData, &failure) as Data? else {
            if let failure { throw failure.takeRetainedValue() }
            throw IdentityError.invalid
        }
        return der(0x30, info, signature, der(0x03, Data([0]) + signed))
    }

    private static func der(_ tag: UInt8, _ parts: Data...) -> Data {
        let body = parts.reduce(into: Data()) { $0.append($1) }
        let count = body.count
        if count < 128 { return Data([tag, UInt8(count)]) + body }
        if count < 256 { return Data([tag, 0x81, UInt8(count)]) + body }
        return Data([tag, 0x82, UInt8(count >> 8), UInt8(count & 255)]) + body
    }
}

func randomBytes(count: Int) throws -> Data {
    var bytes = Data(count: count)
    let status = bytes.withUnsafeMutableBytes { buffer in
        SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
    }
    guard status == errSecSuccess else { throw IdentityError.invalid }
    return bytes
}
