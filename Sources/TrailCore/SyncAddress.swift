import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SyncAddress {
    static let key = "sync.serverAddress"
    static let defaultValue = "http://10.8.0.38:8787"

    // Save a server base URL only. Never persist credentials or signed links.
    static func normalized(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"),
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { return nil }

        let authority = text.dropFirst(scheme.count + 3).prefix { $0 != "/" }
        guard !authority.isEmpty, !authority.hasSuffix(":"), !authority.contains("%") else { return nil }
        if let port = parts.port, !(1...65535).contains(port) { return nil }
        if authority.contains(":"), !authority.hasSuffix("]"), parts.port == nil { return nil }

        if !host.contains(":") {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.count <= 253, labels.allSatisfy({ label in
                (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }) else { return nil }
            if host.allSatisfy({ $0.isNumber || $0 == "." }) {
                guard labels.count == 4, labels.allSatisfy({ UInt8($0) != nil }) else { return nil }
            }
        }
        parts.scheme = scheme
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.url?.absoluteString
    }
}

struct TripTransfer: Codable, Equatable {
    let id: UUID
    let server: String
}

struct TripOutbox: Codable {
    var confirmed: String?
    var waiting: [TripTransfer] = []
    var delivered: [TripTransfer] = []

    mutating func enqueue(_ id: UUID, to server: String) {
        guard confirmed == server else { return }
        let item = TripTransfer(id: id, server: server)
        if !waiting.contains(item) && !delivered.contains(item) { waiting.append(item) }
    }

    // A manual resend never clears a prior receipt or creates an automatic retry.
    func needsQueue(_ item: TripTransfer) -> Bool {
        confirmed == item.server && !delivered.contains(item)
    }

    mutating func finish(_ item: TripTransfer) {
        waiting.removeAll { $0 == item }
        if !delivered.contains(item) { delivered.append(item) }
    }

    mutating func remove(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        delivered.removeAll { $0.id == id }
    }
}

enum TripUploader {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        let update: @Sendable (Double) -> Void
        init(update: @escaping @Sendable (Double) -> Void) { self.update = update }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if totalBytesExpectedToSend > 0 {
                update(Double(totalBytesSent)/Double(totalBytesExpectedToSend))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func request(_ item: TripTransfer) throws -> URLRequest {
        guard let address = SyncAddress.normalized(item.server), let url = URL(string: address) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url.appendingPathComponent("api/trips/import"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/gpx+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("ios", forHTTPHeaderField: "X-Tuying-Source")
        return request
    }

    static func send(_ item: TripTransfer, storage: Journal,
                     progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Bool {
        struct Receipt: Decodable { let id: Int; let duplicate: Bool? }
        var allDuplicates = true
        let request = try request(item)
        let trip = try storage.read(item.id)
        let files = try GPX.encode(trip, places: storage.places(item.id))
        for (index,data) in files.enumerated() {
            let delegate = NoRedirect { part in progress((Double(index)+part)/Double(files.count)) }
            let session = URLSession(configuration:.ephemeral,delegate:delegate,delegateQueue:nil)
            defer { session.invalidateAndCancel() }
            try Task.checkCancellation()
            let (body, response) = try await session.upload(for: request, from: data)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let receipt = try? JSONDecoder().decode(Receipt.self, from: body), receipt.id > 0
            else { throw URLError(.badServerResponse) }
            if receipt.duplicate != true { allDuplicates = false }
        }
        return allDuplicates
    }
}
