import Foundation

public struct ServerInfo: Decodable, Sendable, Equatable {
    public var version: String?
    public var total_archives: Int?
    public var total_pages_read: Int?
}
