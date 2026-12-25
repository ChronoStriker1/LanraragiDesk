import Foundation

public struct ArchiveMetadata: Decodable, Sendable, Equatable {
    public var arcid: String
    public var title: String?
    public var tags: String?
    public var summary: String?
    public var pagecount: Int?
    public var size: Int?
    public var filename: String?
    public var fileExtension: String?
    public var isnew: Bool?
    public var dateAdded: Date?

    public init(
        arcid: String,
        title: String? = nil,
        tags: String? = nil,
        summary: String? = nil,
        pagecount: Int? = nil,
        size: Int? = nil,
        filename: String? = nil,
        fileExtension: String? = nil,
        isnew: Bool? = nil,
        dateAdded: Date? = nil
    ) {
        self.arcid = arcid
        self.title = title
        self.tags = tags
        self.summary = summary
        self.pagecount = pagecount
        self.size = size
        self.filename = filename
        self.fileExtension = fileExtension
        self.isnew = isnew
        self.dateAdded = dateAdded
    }

    private enum CodingKeys: String, CodingKey {
        case arcid
        case title
        case tags
        case summary
        case pagecount
        case size
        case filename
        case `extension`
        case isnew
        case date_added
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        arcid = (try? c.decode(String.self, forKey: .arcid)) ?? ""
        title = try? c.decode(String.self, forKey: .title)
        tags = try? c.decode(String.self, forKey: .tags)
        summary = try? c.decode(String.self, forKey: .summary)
        filename = try? c.decode(String.self, forKey: .filename)
        fileExtension = try? c.decode(String.self, forKey: .extension)

        pagecount = LossyInt.decode(from: c, forKey: .pagecount)
        size = LossyInt.decode(from: c, forKey: .size)
        isnew = LossyBool.decode(from: c, forKey: .isnew)

        if let raw = LossyInt.decode(from: c, forKey: .date_added) {
            // LRR is typically seconds-since-epoch; tolerate ms-since-epoch.
            let seconds: TimeInterval
            if raw > 1_000_000_000_000 {
                seconds = TimeInterval(raw) / 1000.0
            } else {
                seconds = TimeInterval(raw)
            }
            dateAdded = Date(timeIntervalSince1970: seconds)
        } else {
            dateAdded = nil
        }
    }
}

enum LossyBool {
    static func decode<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) -> Bool? {
        if let b = try? c.decode(Bool.self, forKey: key) { return b }
        if let s = try? c.decode(String.self, forKey: key) {
            switch s.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        if let i = try? c.decode(Int.self, forKey: key) {
            return i != 0
        }
        return nil
    }
}

enum LossyInt {
    static func decode<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) -> Int? {
        if let i = try? c.decode(Int.self, forKey: key) { return i }
        if let s = try? c.decode(String.self, forKey: key), let i = Int(s) { return i }
        if let d = try? c.decode(Double.self, forKey: key) { return Int(d) }
        return nil
    }
}
