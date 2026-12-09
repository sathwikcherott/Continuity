import Foundation

public struct RemotePhoto: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let video: Bool
    public let size: Int64
    public let width: Int
    public let height: Int
}

public struct PhotoRequest: Encodable, Sendable {
    let action: String
    let album: String?
    let offset: Int?
    let item: String?

    public static func list(album: String, offset: Int) -> Self {
        Self(action: "list", album: album, offset: offset, item: nil)
    }

    public static func thumbnail(_ id: String) -> Self {
        Self(action: "thumbnail", album: nil, offset: nil, item: id)
    }

    public static func preview(_ id: String) -> Self {
        Self(action: "preview", album: nil, offset: nil, item: id)
    }

    static func video(_ id: String) -> Self {
        Self(action: "video", album: nil, offset: nil, item: id)
    }

    public static func save(_ id: String) -> Self {
        Self(action: "save", album: nil, offset: nil, item: id)
    }
}

public struct PhotoReply: Decodable, Sendable {
    public let status: String
    public let items: [RemotePhoto]?
    public let next: Int?
    public let thumbnail: Data?
}
