import Darwin
import Foundation

struct Pairing {
    struct Offer {
        let token: Data
        let expires: Date

        func url(pin: String, address: String? = nil, port: UInt16? = nil) -> String {
            let base = "privcont://pair/1/\(pin)/\(Wire.hex(token))"
            guard let address, let port, port != 0 else { return base }
            return "\(base)/\(address)/\(port)"
        }
    }

    var offer: Offer?
    var peerPin: String?

    mutating func createOffer(now: Date = Date()) throws -> Offer {
        let newOffer = Offer(token: try randomBytes(count: 32), expires: now.addingTimeInterval(120))
        offer = newOffer
        return newOffer
    }

    func allowsHandshake(pin: String, now: Date = Date()) -> Bool {
        if let peerPin { return peerPin == pin }
        return offer.map { now < $0.expires } == true
    }

    mutating func authorize(_ message: Wire.Message, pin: String, now: Date = Date()) -> Bool {
        guard message.isValid else { return false }
        switch message.type {
        case "resume":
            return peerPin == pin
        case "pair":
            // Recover if the Mac committed trust but the pairing reply was lost.
            if let peerPin { return peerPin == pin }
            guard let offer, now < offer.expires, let token = message.token,
                  let decoded = Wire.parseHex(token, bytes: 32),
                  Wire.equalSecret(offer.token, decoded) else { return false }
            peerPin = pin
            self.offer = nil
            return true
        default:
            return false
        }
    }

    static func localIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        for entry in sequence(first: interfaces, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard String(cString: interface.ifa_name).hasPrefix("en"),
                  interface.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  let address = interface.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let bits = UInt32(bigEndian: ipv4.s_addr)
            let a = bits >> 24, b = (bits >> 16) & 255
            guard a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) else { continue }
            return "\(a).\(b).\((bits >> 8) & 255).\(bits & 255)"
        }
        return nil
    }
}
