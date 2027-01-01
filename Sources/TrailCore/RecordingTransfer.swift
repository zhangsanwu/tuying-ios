import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

struct RecordingFile: Codable, Hashable, Sendable {
    let name: String
    let size: Int
    let modified: Date

    init(url: URL) throws {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard url.pathExtension.lowercased() == "mov", url.lastPathComponent.hasPrefix("iPhone_"),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let bytes = attributes.fileSize, bytes > 0, let date = attributes.contentModificationDate
        else { throw RecordingError.changed }
        name = url.lastPathComponent
        size = bytes
        modified = date
    }
}

struct RecordingReceipt: Codable, Sendable {
    let file: RecordingFile
    let server: String
    let slot: String
    let asset: Int
    let duplicate: Bool
}

struct RecordingBatch: Codable {
    var server: String
    var slot: String
    var files: [RecordingFile]
}

struct RecordingHistory: Codable {
    var receipts: [RecordingReceipt] = []
    var batch: RecordingBatch?

    func receipt(_ file: RecordingFile, on server: String) -> RecordingReceipt? {
        receipts.first { $0.file == file && $0.server == server }
    }

    mutating func finish(_ receipt: RecordingReceipt) {
        guard let job = batch, job.server == receipt.server, job.files.contains(receipt.file),
              receipt.asset > 0, receipt.slot == job.slot else { return }
        receipts.removeAll { $0.server == job.server && $0.file.name == receipt.file.name }
        receipts.append(receipt)
    }
}

enum RecordingError: LocalizedError {
    case changed, badResponse, noSpace, mismatch, rejected(Int)
    var errorDescription: String? {
        switch self {
        case .changed: return "录像已变动或无法读取，请返回列表重新选择。"
        case .badResponse: return "未收到途影的有效回执，请检查服务器地址。"
        case .noSpace: return "途影服务器空间不足，清理空间后可继续。"
        case .mismatch: return "分片校验不一致，请检查原片后重试。"
        case .rejected(let code): return "服务器未接受上传（\(code)），请检查录像和服务状态。"
        }
    }
}

#if canImport(CryptoKit)
struct RecordingManifest: Encodable, Sendable {
    static let chunk = 8 * 1024 * 1024
    let title: String
    let size: Int
    let slot: String
    let key: String
    let hashes: [String]
    enum CodingKeys: CodingKey { case title, size, slot, key }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    init(file: RecordingFile, slot: String, hashes: [String]) throws {
        self.title = file.name
        self.size = file.size
        self.slot = slot
        self.hashes = hashes
        // Match the web client byte-for-byte. The server deduplicates the final content.
        let payload = try JSONSerialization.data(withJSONObject: [file.name, file.size, hashes], options: [.withoutEscapingSlashes])
        key = Self.digest(payload)
    }
}

struct RecordingSession: Decodable, Sendable {
    let id: String
    let chunk: Int
    let parts: [String:String]
    let finished: Int?
}

struct RecordingResult: Decodable, Sendable {
    let id: Int
    let duplicate: Bool
}

protocol RecordingTransport: Sendable {
    func begin(_ manifest: RecordingManifest) async throws -> RecordingSession
    func put(key: String, index: Int, hash: String, data: Data) async throws
    func finish(_ key: String) async throws -> RecordingResult
}

enum RecordingProgress: Sendable, Equatable {
    case checking(Int), sending(Int), confirming
}

actor RecordingTransfer {
    private var cached: (RecordingFile, RecordingManifest)?

    private func block(_ handle: FileHandle, _ count: Int) throws -> Data {
        guard let data = try handle.read(upToCount: count), data.count == count else { throw RecordingError.changed }
        return data
    }

    func send(file: RecordingFile, folder: URL, slot: String, using api: any RecordingTransport,
              progress: @Sendable (RecordingProgress) async -> Void) async throws -> RecordingResult {
        let url = folder.appendingPathComponent(file.name)
        guard try RecordingFile(url: url) == file else { throw RecordingError.changed }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let chunk = RecordingManifest.chunk
        let manifest: RecordingManifest
        if let (stamp, saved) = cached, stamp == file, saved.slot == slot {
            manifest = saved
        } else {
            var hashes: [String] = []
            for offset in stride(from: 0, to: file.size, by: chunk) {
                try Task.checkCancellation()
                let length = min(chunk, file.size - offset)
                hashes.append(RecordingManifest.digest(try block(handle, length)))
                await progress(.checking(offset + length))
            }
            guard try RecordingFile(url: url) == file else { throw RecordingError.changed }
            manifest = try RecordingManifest(file: file, slot: slot, hashes: hashes)
            cached = (file, manifest)
        }
        try Task.checkCancellation()
        let session = try await api.begin(manifest)
        guard session.id == manifest.key, session.chunk == chunk else { throw RecordingError.badResponse }
        if let id = session.finished {
            // Do not issue finish again. It can restore a trashed asset on the server.
            guard id > 0 else { throw RecordingError.badResponse }
            return RecordingResult(id: id, duplicate: true)
        }
        for (index, hash) in manifest.hashes.enumerated() {
            try Task.checkCancellation()
            let offset = index * chunk
            let length = min(chunk, file.size - offset)
            if let remote = session.parts[String(index)] {
                guard remote == hash else { throw RecordingError.mismatch }
            } else {
                try handle.seek(toOffset: UInt64(offset))
                let bytes = try block(handle, length)
                try Task.checkCancellation()
                try await api.put(key: manifest.key, index: index, hash: hash, data: bytes)
            }
            await progress(.sending(offset + length))
        }
        try Task.checkCancellation()
        guard try RecordingFile(url: url) == file else { throw RecordingError.changed }
        await progress(.confirming)
        try Task.checkCancellation()
        let receipt = try await api.finish(manifest.key)
        guard receipt.id > 0 else { throw RecordingError.badResponse }
        cached = nil
        return receipt
    }
}
#endif
