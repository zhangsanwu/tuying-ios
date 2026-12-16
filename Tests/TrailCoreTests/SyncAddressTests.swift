import Foundation
import XCTest
@testable import TrailCore

final class SyncAddressTests: XCTestCase {
    func testOutboxIsBoundToConfirmedAddress() throws {
        let address = "https://example.org/base"
        let id = UUID()
        var queue = TripOutbox()
        queue.enqueue(id, to: address)
        XCTAssertTrue(queue.waiting.isEmpty)
        queue.confirmed = address
        queue.enqueue(id, to: address)
        queue.enqueue(id, to: address)
        queue.enqueue(id, to: "https://different.example")
        var restored = try JSONDecoder().decode(TripOutbox.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(restored.waiting.count, 1)
        let item = try XCTUnwrap(restored.waiting.first)
        let request = try TripUploader.request(item)
        XCTAssertEqual(request.url?.absoluteString, address + "/api/trips/import")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Tuying-Source"), "ios")
        restored.finish(item)
        restored.enqueue(id, to: address)
        XCTAssertTrue(restored.waiting.isEmpty)
        restored.remove(id)
        XCTAssertTrue(restored.delivered.isEmpty)
    }

    func testBaseAddresses() {
        XCTAssertEqual(SyncAddress.normalized(SyncAddress.defaultValue), "http://10.8.0.38:8787")
        XCTAssertEqual(SyncAddress.normalized("  HTTP://10.8.0.38:8787/\n"), SyncAddress.defaultValue)
        XCTAssertEqual(SyncAddress.normalized("https://example.org/tuying///"), "https://example.org/tuying")
        XCTAssertEqual(SyncAddress.normalized("http://home.local:8080"), "http://home.local:8080")
        XCTAssertEqual(SyncAddress.normalized("https://[::1]:8443/"), "https://[::1]:8443")
    }

    func testRejectMalformedAddressesAndCredentials() {
        for address in ["", "10.8.0.38:8787", "file:///path", "ftp://host", "https:///missing",
                        "http://a b", "http://example.org:", "http://host:0", "https://host:65536",
                        "http://host:abc", "https://300.1.2.3", "https://a..b", "https://a\\b",
                        "https://user:pass@example.org", "https://example.org/?key=value",
                        "https://host#link", "https://a%20b"] {
            XCTAssertNil(SyncAddress.normalized(address), address)
        }
    }
}
