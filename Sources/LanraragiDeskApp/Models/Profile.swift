import Foundation

struct Profile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var baseURL: URL
    var language: String

    init(id: UUID = UUID(), name: String, baseURL: URL, language: String = "en-US") {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.language = language
    }

    func readerURL(for arcid: String) -> URL? {
        let trimmed = arcid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        var basePath = comps.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        comps.path = basePath + "/reader"
        comps.queryItems = [URLQueryItem(name: "id", value: trimmed)]
        return comps.url
    }
}
