import AVFoundation
import Network
import SwiftUI

struct LocalRecording: Identifiable {
    let file: RecordingFile
    let date: Date
    let duration: Double
    let format: String
    var id: String { file.name }
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("本机录像", isDirectory: true)
    var url: URL { Self.folder.appendingPathComponent(file.name) }

    static func read() async throws -> [LocalRecording] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var result: [LocalRecording] = []
        for url in urls {
            try Task.checkCancellation()
            guard let file = try? RecordingFile(url: url) else { continue }
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
                  let video = try? await asset.loadTracks(withMediaType: .video).first,
                  let (dimensions, rate) = try? await video.load(.naturalSize, .nominalFrameRate) else { continue }
            let width = max(dimensions.width, dimensions.height)
            let resolution = width >= 3840 ? "4K" : "\(Int(min(dimensions.width, dimensions.height)))p"
            let stamp = file.name.split(separator: "_").dropFirst().first.flatMap { Double($0) }
            let date = stamp.flatMap { (0...4102444800).contains($0) ? Date(timeIntervalSince1970: $0) : nil } ?? file.modified
            result.append(LocalRecording(file: file, date: date, duration: duration,
                                         format: "\(resolution) · \(Int(rate.rounded())) fps"))
        }
        return result.sorted { $0.date > $1.date }
    }
}

private final class RecordingHTTP: NSObject, RecordingTransport, URLSessionTaskDelegate, @unchecked Sendable {
    let base: URL
    private var session: URLSession!
    init(_ address: String) throws {
        guard let valid = SyncAddress.normalized(address), let url = URL(string: valid) else { throw URLError(.badURL) }
        base = url.appendingPathComponent("api")
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    func close() { session.invalidateAndCancel() }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func call(_ path: String, _ body: Data? = nil, hash: String? = nil, timeout: Double = 60) async throws -> Data {
        try Task.checkCancellation()
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.allowsCellularAccess = false
        req.timeoutInterval = timeout
        req.httpMethod = hash != nil ? "PUT" : body == nil ? "GET" : "POST"
        req.setValue(hash, forHTTPHeaderField: "x-part-sha256")
        if body != nil {
            req.setValue(hash == nil ? "application/json" : "application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let result: (Data, URLResponse)
        if let body { result = try await session.upload(for: req, from: body) }
        else { result = try await session.data(for: req) }
        guard let http = result.1 as? HTTPURLResponse else { throw RecordingError.badResponse }
        switch http.statusCode {
        case 200...299: return result.0
        case 507: throw RecordingError.noSpace
        default: throw RecordingError.rejected(http.statusCode)
        }
    }

    func check() async throws {
        struct Status: Decodable { let database: String; let storage: Bool }
        let status = try JSONDecoder().decode(Status.self, from: try await call("system", timeout: 8))
        guard !status.database.isEmpty, status.storage else { throw RecordingError.badResponse }
    }
    func begin(_ manifest: RecordingManifest) async throws -> RecordingSession {
        let data = try await call("uploads", JSONEncoder().encode(manifest))
        return try JSONDecoder().decode(RecordingSession.self, from: data)
    }
    func put(key: String, index: Int, hash: String, data: Data) async throws {
        struct Ack: Decodable { let duplicate: Bool }
        let reply = try await call("uploads/\(key)/parts/\(index)", data, hash: hash)
        _ = try JSONDecoder().decode(Ack.self, from: reply)
    }
    func finish(_ key: String) async throws -> RecordingResult {
        let data = try await call("uploads/\(key)/finish", Data("{}".utf8), timeout: 900)
        return try JSONDecoder().decode(RecordingResult.self, from: data)
    }
}

@MainActor
final class RecordingSync: ObservableObject {
    private static let historyKey = "phone.video.history.v1"
    private static let addressKey = "phone.video.server"
    private let transfer = RecordingTransfer()
    private var monitor: NWPathMonitor?
    private var checkTask: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    @Published private(set) var address: String
    @Published private(set) var wifi = false
    @Published private(set) var online = false
    @Published private(set) var checking = false
    @Published private(set) var clips: [LocalRecording] = []
    @Published private(set) var loading = true
    @Published private(set) var history: RecordingHistory
    private var previousIdle: Bool?
    @Published private(set) var running = false {
        didSet {
            if running && !oldValue {
                previousIdle = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else if !running, let previousIdle {
                UIApplication.shared.isIdleTimerDisabled = previousIdle
                self.previousIdle = nil
            }
        }
    }
    @Published private(set) var current: RecordingFile?
    @Published private(set) var stage = RecordingProgress.checking(0)
    @Published var message = ""
    @Published var slot: String
    @Published var selection = Set<String>()
    @Published var showSent = false
    var job: RecordingBatch? { history.batch }
    var pending: [LocalRecording] { clips.filter { receipt($0.file) == nil } }
    var complete: Bool {
        guard let job else { return false }
        return job.files.allSatisfy { receipt($0) != nil }
    }
    var sentBytes: Int {
        let done = job?.files.filter { receipt($0) != nil }.reduce(0) { $0 + $1.size } ?? 0
        guard current != nil else { return done }
        switch stage {
        case .checking: return done
        case .sending(let n): return done + n
        case .confirming: return done + (current?.size ?? 0)
        }
    }
    init() {
        let prefs = UserDefaults.standard
        let cached = (try? JSONDecoder().decode(RecordingHistory.self, from: prefs.data(forKey: Self.historyKey) ?? Data())) ?? RecordingHistory()
        history = cached
        address = cached.batch?.server ?? prefs.string(forKey: Self.addressKey) ?? prefs.string(forKey: SyncAddress.key) ?? SyncAddress.defaultValue
        slot = cached.batch?.slot ?? prefs.string(forKey: "phone.video.slot") ?? "B"
    }
    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: Self.historyKey)
    }
    func receipt(_ file: RecordingFile) -> RecordingReceipt? { history.receipt(file, on: address) }
    func setAddress(_ value: String) {
        guard !running, job == nil, let valid = SyncAddress.normalized(value) else { return }
        if address != valid { selection.removeAll(); showSent = false }
        address = valid
        UserDefaults.standard.set(valid, forKey: Self.addressKey)
        check()
    }
    func appear() {
        guard monitor == nil else { return }
        let path = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor = path
        path.pathUpdateHandler = { [weak self, weak path] status in
            let up = status.status == .satisfied && status.usesInterfaceType(.wifi)
            Task { @MainActor in
                guard let self, let path, self.monitor === path else { return }
                self.wifi = up
                if !up { self.pause("Wi-Fi 已断开，恢复后可继续同步。") }
                self.check()
            }
        }
        path.start(queue: DispatchQueue(label: "app.tuying.video.wifi"))
    }
    func disappear() {
        monitor?.cancel()
        monitor = nil
        checkTask?.cancel()
        wifi = false
        online = false
        pause("已暂停，回到前台后可继续同步。")
    }
    func refresh() async {
        guard !running else { return }
        loading = true
        defer { loading = false }
        do {
            let newClips = try await LocalRecording.read()
            try Task.checkCancellation()
            clips = newClips
            selection.formIntersection(pending.map(\.id))
        } catch {
            if !Task.isCancelled { message = "读取录像失败，请检查「文件」中的本机录像目录。" }
        }
    }
    func check() {
        checkTask?.cancel()
        checking = wifi
        online = false
        guard wifi else { return }
        checkTask = Task {
            do {
                let api = try RecordingHTTP(address)
                defer { api.close() }
                try await api.check()
                try Task.checkCancellation()
                online = true
            } catch { if Task.isCancelled { return } }
            checking = false
        }
    }
    func toggle(_ item: LocalRecording) {
        guard job == nil, receipt(item.file) == nil else { return }
        if !selection.insert(item.id).inserted { selection.remove(item.id) }
    }
    func start() {
        guard !running, wifi, online, !loading else { return }
        if job == nil {
            let files = pending.filter { selection.contains($0.id) }.map(\.file)
            guard !files.isEmpty else { return }
            history.batch = RecordingBatch(server: address, slot: slot, files: files)
            UserDefaults.standard.set(slot, forKey: "phone.video.slot")
            persist()
            selection.removeAll()
        }
        guard let batch = job, batch.server == address else { return }
        message = ""
        running = true
        let id = UUID()
        generation = id
        worker = Task {
            defer {
                if generation == id { running = false; current = nil; worker = nil }
            }
            do {
                let api = try RecordingHTTP(batch.server)
                defer { api.close() }
                try await api.check()
                for file in batch.files where receipt(file) == nil {
                    try Task.checkCancellation()
                    guard clips.contains(where: { $0.file == file }) else { throw RecordingError.changed }
                    current = file
                    stage = .checking(0)
                    let result = try await transfer.send(file: file, folder: LocalRecording.folder,
                                                         slot: batch.slot, using: api) { [weak self] value in
                        await self?.update(value, id: id)
                    }
                    guard generation == id else { return }
                    history.finish(RecordingReceipt(file: file, server: batch.server, slot: batch.slot,
                                                    asset: result.id, duplicate: result.duplicate))
                    current = nil
                    persist()
                }
            } catch {
                guard generation == id else { return }
                message = (error as? RecordingError)?.errorDescription ?? "同步中断，请检查 Wi-Fi、局域网权限和服务器地址后继续。"
                check()
            }
        }
    }
    private func update(_ value: RecordingProgress, id: UUID) {
        if generation == id { stage = value }
    }
    func pause(_ reason: String = "已暂停，继续时会核对服务器已收到的分片。") {
        guard running else { return }
        generation = UUID()
        worker?.cancel()
        worker = nil
        running = false
        message = reason
    }
    func leaveBatch() {
        guard !running else { return }
        showSent = complete
        history.batch = nil
        current = nil
        message = ""
        persist()
    }
}
