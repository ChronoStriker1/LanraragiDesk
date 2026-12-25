import Foundation

public struct Category: Decodable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var pinned: Bool

    public init(id: String, name: String, pinned: Bool = false) {
        self.id = id
        self.name = name
        self.pinned = pinned
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case pinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        pinned = LossyBool.decode(from: c, forKey: .pinned) ?? false
    }
}

