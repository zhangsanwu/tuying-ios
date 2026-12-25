import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TripPlaces: Codable, Equatable {
    let start: String
    let end: String

    static func clean(_ value: String) -> String {
        let valid: String.UnicodeScalarView = value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.value != 0xFFFE && $0.value != 0xFFFF
        }
        return String(valid).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(start: String = "", end: String = "") {
        self.start = Self.clean(start)
        self.end = Self.clean(end)
    }

    var empty: Bool { start.isEmpty && end.isEmpty }
    var title: String {
        if empty { return "途影轨迹" }
        if start.isEmpty { return "前往 \(end)" }
        if end.isEmpty { return "从\(start)出发" }
        return "\(start) → \(end)"
    }
}

struct PlaceSuggestion: Decodable, Equatable {
    let name: String
    let address: String
}

enum PlaceSearch {
    static func request(server: String, keyword: String) throws -> URLRequest? {
        let text = TripPlaces.clean(keyword)
        guard (1...80).contains(text.unicodeScalars.count) else { return nil }
        guard let address = SyncAddress.normalized(server), let base = URL(string: address) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: base.appendingPathComponent("api/amap/places"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["keyword": text])
        return request
    }

    static func decode(_ data: Data) throws -> [PlaceSuggestion] {
        try JSONDecoder().decode([PlaceSuggestion].self, from: data).filter { !$0.name.isEmpty }
    }

    static func search(server: String, keyword: String) async throws -> [PlaceSuggestion] {
        guard let request = try request(server: server, keyword: keyword) else { return [] }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
    }
}
