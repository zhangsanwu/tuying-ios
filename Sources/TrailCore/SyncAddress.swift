import Foundation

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
