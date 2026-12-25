import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import TrailCore

final class PlaceTests: XCTestCase {
    private func journal() throws -> Journal {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try Journal(root: url)
    }

    func testOptionalNamesAndOldTrip() throws {
        let j = try journal()
        var t = try j.start(Date())
        try j.append(.end(Date()), to: &t)
        try j.cache(t)
        XCTAssertTrue(j.places(t.id).empty)
        let original = try Data(contentsOf: j.url(t.id))
        let edit = TripPlaces(start: "   ", end: "  车站\n")
        XCTAssertEqual(edit.title, "前往 车站")
        try j.savePlaces(edit, for: t.id)
        let reopened = try Journal(root: j.root)
        let id = try XCTUnwrap(reopened.open().1.first?.id)
        XCTAssertEqual(reopened.places(id), edit)
        XCTAssertEqual(try Data(contentsOf: j.url(id)), original)
        try j.savePlaces(TripPlaces(), for: id)
        XCTAssertTrue(j.places(id).empty)
        try j.savePlaces(edit, for: id)
        try j.remove(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: j.url(id, "places").path))
    }

    func testRecoveryAndIndependentTrips() throws {
        let j = try journal()
        let names = TripPlaces(start: "起点")
        let trip = try j.start(Date(), places: names)
        var recovered = try XCTUnwrap(j.open().0)
        XCTAssertEqual(trip.id, recovered.id)
        XCTAssertEqual(j.places(recovered.id), names)
        try j.append(.end(Date()), to: &recovered)
        let next = try j.start(Date())
        XCTAssertTrue(j.places(next.id).empty)
        XCTAssertEqual(j.places(trip.id), names)
    }

    func testGPXEscapingEndpointPlacementAndUnchangedTrack() throws {
        var t = Trip(id: UUID())
        let time = Date(timeIntervalSince1970: 100)
        t.apply(.begin(time))
        for i in 0..<30 {
            t.apply(.sample(Fix(lat: 0, lon: Double(i) / 10000, date: time.addingTimeInterval(Double(i)), accuracy: 5)))
        }
        let places = TripPlaces(start: "A & <B>\u{0}", end: "终点")
        let plain = String(decoding: try GPX.encode(t)[0], as: UTF8.self)
        let named = String(decoding: try GPX.encode(t, places: places)[0], as: UTF8.self)
        XCTAssertEqual(plain.components(separatedBy: "<trkseg>").last, named.components(separatedBy: "<trkseg>").last)
        XCTAssertTrue(named.contains("<name>A &amp; &lt;B&gt; → 终点</name>"))
        let chunks = try GPX.encode(t, limit: 1100, places: places)
        XCTAssertTrue(chunks.count > 1 && chunks.allSatisfy { $0.count <= 1100 })
        let parts = chunks.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertTrue(parts[0].contains("<name>A &amp; &lt;B&gt;</name></wpt>"))
        XCTAssertTrue(parts[parts.count-1].contains("<name>终点</name></wpt>"))
        XCTAssertEqual(parts.joined().components(separatedBy: "<wpt ").count, 3)
    }

    func testSearchContractAndOfflineInput() throws {
        XCTAssertNil(try PlaceSearch.request(server: "", keyword: " \n"))
        XCTAssertThrowsError(try PlaceSearch.request(server: "invalid", keyword: "车站"))
        let request = try XCTUnwrap(PlaceSearch.request(server: "https://example.org/base/", keyword: " 车站 "))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://example.org/base/api/amap/places")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: body), ["keyword":"车站"])
        let data = Data(#"[{"name":"车站","address":"新区","lon":10,"lat":1}]"#.utf8)
        XCTAssertEqual(try PlaceSearch.decode(data), [PlaceSuggestion(name: "车站", address: "新区")])
    }
}
