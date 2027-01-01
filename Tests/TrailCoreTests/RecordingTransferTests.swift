import XCTest
@testable import TrailCore

final class RecordingTransferTests: XCTestCase {
    private func makeFile(_ bytes: Data) throws -> (URL, RecordingFile) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("iPhone_123_TEST.mov")
        try bytes.write(to: url)
        return (folder, try RecordingFile(url: url))
    }

    func testHistorySurvivesRelaunchAndSeparatesDestinations() throws {
        let (folder, file) = try makeFile(Data([1]))
        var log = RecordingHistory()
        log.batch = RecordingBatch(server: "home", slot: "B", files: [file])
        for (server, slot, id) in [("away","B",1),("home","A",1),("home","B",0)] {
            log.finish(.init(file: file, server: server, slot: slot, asset: id, duplicate: false))
        }
        XCTAssertTrue(log.receipts.isEmpty)
        log.finish(.init(file: file, server: "home", slot: "B", asset: 9, duplicate: false))
        let restored = try JSONDecoder().decode(RecordingHistory.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(restored.receipt(file, on: "home")?.asset, 9)
        XCTAssertNil(restored.receipt(file, on: "away"))
        let url = folder.appendingPathComponent(file.name)
        try Data([1,2]).write(to: url)
        XCTAssertNil(restored.receipt(try RecordingFile(url: url), on: "home"))
    }

    func testIgnoreNonVideoAndLinks() throws {
        let (folder, file) = try makeFile(Data([1,2]))
        let other = folder.appendingPathComponent("iPhone_123_TEST.json")
        try Data([1]).write(to: other)
        XCTAssertThrowsError(try RecordingFile(url: other))
        let link = folder.appendingPathComponent("iPhone_link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent(file.name))
        XCTAssertThrowsError(try RecordingFile(url: link))
    }

    #if canImport(CryptoKit)
    func testWebUploadKeyAndPayload() throws {
        let (_, file) = try makeFile(Data("abc".utf8))
        let m = try RecordingManifest(file: file, slot: "B", hashes: [RecordingManifest.digest(Data("abc".utf8))])
        XCTAssertEqual(m.key, "35693bd57a15eab32f9415f3c8085a048440cb0950cfec2bd60a1de0578decda")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as? [String: Any])
        XCTAssertEqual(Set(encoded.keys), Set(["title","slot","size","key"]))
        XCTAssertEqual(encoded["slot"] as? String,"B")
    }

    func testInterruptedTransferResumesOnServerBoundary() async throws {
        let data = Data(repeating: 42, count: RecordingManifest.chunk + 13)
        let (folder, file) = try makeFile(data)
        let mock = UploadMock(failOnce: true)
        do {
            _ = try await RecordingTransfer().send(file: file, folder: folder, slot: "C", using: mock) { _ in }
            XCTFail("Should have paused")
        } catch let error as URLError { XCTAssertEqual(error.code, .networkConnectionLost) }
        let receipt = try await RecordingTransfer().send(file: file, folder: folder, slot: "C", using: mock) { _ in }
        XCTAssertEqual(receipt.id, 42)
        let calls = await mock.written
        XCTAssertEqual(calls, [0,1])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(file.name)), data)
    }

    func testServerAlreadyHasFile() async throws {
        let (folder, file) = try makeFile(Data([1,2,3]))
        let mock = UploadMock(finished: 88)
        let result = try await RecordingTransfer().send(file: file, folder: folder, slot: "", using: mock) { _ in }
        XCTAssertEqual(result.id, 88)
        XCTAssertTrue(result.duplicate)
        let didFinish = await mock.finalized
        XCTAssertFalse(didFinish)
    }

    func testWrongDigestAndInvalidReceiptAreNotSuccess() async throws {
        let (folder, file) = try makeFile(Data([1,2,3]))
        for api in [UploadMock(parts: ["0":"bad"]),UploadMock(finished: 0), UploadMock(result: 0)] {
            do {
                _ = try await RecordingTransfer().send(file: file, folder: folder, slot: "B", using: api) { _ in }
                XCTFail("Invalid response accepted")
            } catch is RecordingError {}
        }
    }
    #endif
}

#if canImport(CryptoKit)
private actor UploadMock: RecordingTransport {
    var written: [Int] = []
    var finalized = false
    var failOnce: Bool
    var parts: [String:String]
    let finished: Int?
    let result: Int
    init(failOnce: Bool = false, parts: [String:String] = [:], finished: Int? = nil, result: Int = 42) {
        self.failOnce = failOnce
        self.parts = parts
        self.finished = finished
        self.result = result
    }
    func begin(_ manifest: RecordingManifest) async throws -> RecordingSession {
        RecordingSession(id: manifest.key, chunk: RecordingManifest.chunk, parts: parts, finished: finished)
    }
    func put(key: String, index: Int, hash: String, data: Data) async throws {
        if index == 1 && failOnce {
            failOnce = false
            throw URLError(.networkConnectionLost)
        }
        XCTAssertNil(parts[String(index)])
        XCTAssertEqual(RecordingManifest.digest(data), hash)
        parts[String(index)] = hash
        written.append(index)
    }
    func finish(_ key: String) async throws -> RecordingResult {
        finalized = true
        return RecordingResult(id: result, duplicate: false)
    }
}
#endif
