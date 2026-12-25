import SwiftUI
import CoreLocation
import UIKit

struct Export: Identifiable {
    let id = UUID()
    let files: [URL]
    let directory: URL
}

@MainActor
final class Recorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = Recorder()
    let live = LiveCoordinator()
    private var pendingResume: String?

    func resumeFromLive(_ id: String) {
        tab = 0
        pendingResume = id
        resumeIfReady()
    }

    func resumeIfReady() {
        guard let pendingResume, UIApplication.shared.applicationState == .active else { return }
        self.pendingResume = nil
        if trip?.id.uuidString == pendingResume, !blocked, !active { request() }
    }

    let cameras = CameraSlot.allCases.map { CameraLink(slot:$0) }
    var camera: CameraLink { cameras[0] }
    var shutterPlan: ShutterPlan {
        ShutterPlan(devices:cameras.filter { $0.ready }.map {
            ShutterPlan.Device(slot:$0.slot,session:$0.session,reading:$0.fresh ? $0.reading : nil,recording:$0.recording)
        })
    }
    var boundCameras: [CameraLink] { cameras.filter { $0.bound != nil } }
    private(set) var session = CameraSession()
    var filming: Bool { cameras.contains { $0.ready && $0.recording } }
    var uncertain: Bool {
        cameras.contains { device in
            (session.open.contains(device.slot) || device.recording || device.reading?.shooting == true)
                && (!device.fresh || !device.recording)
        }
    }
    var liveCamera: CameraLink {
        cameras.first { $0.fresh && $0.recording } ?? cameras.first { $0.fresh } ?? camera
    }

    func reserved(_ id: UUID, except local: CameraLink) -> Bool {
        cameras.contains { $0 !== local && $0.reservedID == id }
    }
    @Published private(set) var standby: Trip?
    @Published private(set) var cameraStatus: String?
    var linked: Bool { cameraStatus != nil }

    @Published private(set) var busy = false
    private var physicalTrigger: CameraEvent?

    func opened() {
        guard !blocked else { return }
        for link in boundCameras { link.reconnectBound(self) }
    }

    // A camera that was already filming on connection does not start sharing location.
    func physicalStart(_ event: CameraEvent) {
        if linked { cameraEvent(event); return }
        if active && !requesting {
            cameraStatus = "已连接"
            cameraEvent(event)
            return
        }
        guard !blocked, !requesting, trip == nil,
              UIApplication.shared.applicationState == .active else { return }
        physicalTrigger = event
        standby = Trip(id: UUID())
        cameraStatus = "相机待命"
        request()
    }

    func prepareCameraGPS(_ source: CameraLink) {
        guard source.preflight, source.canSwitch, source.fresh, !source.sessionOptOut,
              !requesting, !blocked, UIApplication.shared.applicationState == .active else { return }
        if active || standby != nil {
            if !linked { cameraStatus = "已连接" }
            source.shareGPS(true)
        } else if trip == nil && !busy {
            arm(source)
        }
    }

    func arm(_ source: CameraLink) {
        guard source.ready, !source.recording, !blocked, !requesting, trip == nil, standby == nil,
              UIApplication.shared.applicationState == .active else { return }
        standby = Trip(id: UUID())
        cameraStatus = "相机待命"
        request()
    }

    func cameraUnavailable(_ source: CameraLink? = nil) {
        guard linked else { return }
        if let source {
            if source.gpsSharing { source.shareGPS(false) }
            if trip != nil || cameras.contains(where:{ $0 !== source && $0.ready }) {
                updateCameraStatus()
                live.refresh(self)
                return
            }
        }
        physicalTrigger = nil
        for link in cameras where link.gpsSharing { link.shareGPS(false) }
        cameraStatus = nil
        if standby != nil {
            standby = nil
            stopGPS()
            live.stop()
        } else { live.refresh(self) }
    }

    private func updateCameraStatus() {
        let recording = cameras.filter { $0.fresh && $0.recording }.count
        if recording > 0 { cameraStatus = recording == 1 ? "录像中" : "\(recording) 台录像中" }
        else if !cameras.contains(where:{ $0.fresh }) { cameraStatus = "蓝牙断连" }
        else if standby != nil { cameraStatus = "相机待命" }
        else { cameraStatus = session.started.isEmpty ? "已连接" : "已停录" }
    }

    func cameraEvent(_ event: CameraEvent) {
        guard linked, !blocked, let storage,
              let source = cameras.first(where:{ $0.slot == event.channel }) else { return }
        do {
            live.cameraIssue = nil
            switch event.kind {
            case .start:
                if let pending = standby {
                    guard !requesting, !denied else {
                        cameraUnavailable()
                        message = "请先完成定位授权，再重新待命。"
                        return
                    }
                    trip = try storage.start(event.date, id: pending.id, places: draft)
                    if !draft.empty { namedTrips[pending.id] = draft }
                    draft = TripPlaces()
                    standby = nil
                }
                if active && !source.gpsSharing && !source.sessionOptOut && !session.started.contains(source.slot) {
                    source.shareGPS(source.pushOnRecord)
                }
            case .stop, .lost, .restored: break
            }
            if trip != nil && session.tracks(event) {
                try storage.append(.camera(event), to: &trip!)
                session.observe(event)
            }
            updateCameraStatus()
            live.refresh(self)
        } catch { fail(error) }
    }

    private let gps = CLLocationManager()
    private var drive = DriveFilter()
    private var walking = false
    private var mode: LocationMode = .smart
    private var priorBatteryMonitoring: Bool?
    var isParked: Bool { drive.parked }
    private var storage: Journal?
    private(set) var trip: Trip?
    @Published private(set) var history: [Summary] = []
    @Published private(set) var latest: Fix?
    @Published private(set) var requesting = false
    @Published private(set) var denied = false
    @Published private(set) var preparing = false
    @Published private(set) var blocked = false
    @Published var message: String?
    @Published var share: Export?
    @Published var tab = 0
    @Published private(set) var draft = TripPlaces()
    @Published private(set) var namedTrips: [UUID: TripPlaces] = [:]

    func savePlaces(_ places: TripPlaces, for id: UUID?) throws {
        guard let id else {
            draft = places
            return
        }
        guard let storage, trip?.id == id || history.contains(where: { $0.id == id }) else {
            throw TrailError.conflict
        }
        try storage.savePlaces(places, for: id)
        namedTrips[id] = places.empty ? nil : places
        if trip?.id == id { live.refresh(self) }
    }
    @Published var recenter = 0
    @Published private(set) var outbox: TripOutbox = {
        let data = UserDefaults.standard.data(forKey: "trips.outbox") ?? Data()
        return (try? JSONDecoder().decode(TripOutbox.self, from: data)) ?? TripOutbox()
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(outbox), forKey: "trips.outbox") }
    }
    @Published private(set) var sending: UUID?
    @Published private(set) var syncMessage = ""
    @Published private(set) var transferProgress: Double = 0
    @Published private(set) var lastUploadFailed = false
    private var upload: Task<Void, Never>?
    private var server: String { UserDefaults.standard.string(forKey: SyncAddress.key) ?? SyncAddress.defaultValue }

    func confirmServer(_ address: String?) {
        upload?.cancel()
        lastUploadFailed = false
        outbox.confirmed = address
        syncMessage = ""
        sendWaiting()
    }

    func queue(_ item: Summary) {
        guard item.meters >= 0.02 else { return }
        outbox.enqueue(item.id, to: server)
        sendWaiting()
    }

    func sendOnce(_ summary:Summary, to address:String) {
        guard address == server, upload == nil, summary.meters >= 0.02,
              let storage, history.contains(where:{ $0.id == summary.id }) else { return }
        let item = TripTransfer(id:summary.id,server:address)
        if outbox.needsQueue(item) { queue(summary); return }
        let resend = outbox.delivered.contains(item)
        sending = item.id
        upload = Task {
            defer {
                sending = nil
                upload = nil
                // A new trip may have finished during the manual transfer.
                if !Task.isCancelled { sendWaiting() }
            }
            do {
                let duplicate = try await transmit(item,storage:storage)
                if !Task.isCancelled && address == server {
                    outbox.finish(item)
                    if duplicate {
                        syncMessage = "服务器已有相同轨迹，未重复添加。"
                    } else {
                        syncMessage = resend ? "已重新推送，可在网页行程管理中查看。" : "行程已同步，本机保留原轨迹。"
                    }
                }
            } catch {
                if !Task.isCancelled {
                    lastUploadFailed = true
                    syncMessage = resend ? "重新推送失败，已保留本机行程和上次同步记录。请检查网络后重试。" : "本次上传失败，请检查网络并手动重试。"
                    message = syncMessage
                }
            }
        }
    }

    private func transmit(_ item:TripTransfer,storage:Journal) async throws -> Bool {
        sending = item.id
        transferProgress = 0
        lastUploadFailed = false
        syncMessage = ""
        return try await TripUploader.send(item,storage:storage) { [weak self] value in
            Task { @MainActor in
                guard let self, self.sending == item.id else { return }
                self.transferProgress = min(1,max(self.transferProgress,value))
            }
        }
    }

    func sendWaiting() {
        guard upload == nil, let storage, let address = outbox.confirmed, address == server,
              UIApplication.shared.applicationState == .active else { return }
        let batch = outbox.waiting.filter { $0.server == address }
        guard !batch.isEmpty else { return }
        upload = Task {
            defer { sending = nil; upload = nil }
            var failed = false
            for item in batch {
                guard !Task.isCancelled, outbox.confirmed == server, address == server else { return }
                guard outbox.waiting.contains(item) else { continue }
                do {
                    _ = try await transmit(item,storage:storage)
                    outbox.finish(item)
                } catch {
                    if Task.isCancelled { return }
                    failed = true
                }
            }
            lastUploadFailed = failed
            syncMessage = failed ? "传输未完成，请检查 VPN 和服务器，将自动重试。" : "已传到行程管理，本机保留原轨迹。"
        }
    }

    var active: Bool { trip?.active == true && !blocked }

    override init() {
        super.init()
        gps.delegate = self
        for name in [UIDevice.batteryStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
        restore()
    }

    func restore() {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                                   in: .userDomainMask, appropriateFor: nil, create: true)
            let journal:Journal
            #if DEBUG && targetEnvironment(simulator)
            if let page = ProcessInfo.processInfo.environment["TRAIL_CAPTURE"] {
                journal = try Journal(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
                tab = ["history":1,"detail":1,"detailMenu":1,"sync":2,"settings":3][page] ?? 0
                if tab == 1 {
                    let date = Date().addingTimeInterval(-1200)
                    var demo = try journal.start(date,places:TripPlaces(start:"滨江公园",end:"城市音乐厅"))
                    for i in 0...12 {
                        let p = Fix(lat:0.01+Double(i)*0.001,lon:0.01+Double(i)*0.0017,date:date.addingTimeInterval(Double(i)*10),accuracy:4)
                        try journal.append(.sample(p),to:&demo)
                        if i == 3 || i == 8 { try journal.append(.mark(p),to:&demo) }
                    }
                    try journal.append(.end(date.addingTimeInterval(120)),to:&demo)
                }
            } else {
                journal = try Journal(root:base.appendingPathComponent("Trips",isDirectory:true))
            }
            #else
            journal = try Journal(root:base.appendingPathComponent("Trips",isDirectory:true))
            #endif
            let result = try journal.open()
            storage = journal
            trip = result.0
            history = result.1
            var names: [UUID: TripPlaces] = [:]
            var ids = history.map(\.id)
            if let trip { ids.append(trip.id) }
            for id in ids {
                let places = journal.places(id)
                if !places.empty { names[id] = places }
            }
            namedTrips = names
            if trip != nil { draft = TripPlaces() }
            blocked = false
            live.restore(self)
            if trip != nil { message = "上次行程已恢复并暂停。继续记录会开启新的一段。" }
        } catch { fail(error) }
    }

    @objc nonisolated private func powerChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.updateAccuracy() }
    }

    private func updateAccuracy() {
        guard priorBatteryMonitoring != nil else { return }
        let power = UIDevice.current.batteryState
        let effective = mode.effective(powered: power == .charging || power == .full,
                                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                       walking: walking, longStop: drive.longStop)
        let target: CLLocationAccuracy
        switch effective {
        case .navigation: target = kCLLocationAccuracyBestForNavigation
        case .economy: target = kCLLocationAccuracyNearestTenMeters
        case .smart, .high: target = kCLLocationAccuracyBest
        }
        if gps.desiredAccuracy != target { gps.desiredAccuracy = target }
    }

    private func stopGPS() {
        drive = DriveFilter()
        if let previous = priorBatteryMonitoring {
            priorBatteryMonitoring = nil
            UIDevice.current.isBatteryMonitoringEnabled = previous
        }
        if linked { for link in cameras { link.suspendGPS() } }
        gps.stopUpdatingLocation()
        gps.allowsBackgroundLocationUpdates = false
        latest = nil
        requesting = false
    }

    private func fail(_ error: Error) {
        stopGPS()
        blocked = true
        if linked { closeJourneyLinks() }
        live.stop()
        message = "已停止定位。\(error.localizedDescription) 请检查存储后重试恢复。"
    }

    func request() {
        guard !active, !blocked, UIApplication.shared.applicationState == .active else { return }
        justSaved = nil
        requesting = true
        if gps.authorizationStatus == .notDetermined {
            gps.requestWhenInUseAuthorization()
        } else {
            checkPermission()
        }
    }

    func checkPermission() {
        switch gps.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            denied = gps.accuracyAuthorization != .fullAccuracy
            if denied {
                let notify = requesting || active
                if active { pause() }
                requesting = false
                if standby != nil { cameraUnavailable() }
                if notify { message = "记录路线需要精确位置，请在系统设置中开启。" }
                return
            }
            guard requesting, UIApplication.shared.applicationState == .active else { return }
            requesting = false
            guard let storage, !blocked, !active else { return }
            do {
                if standby != nil {
                    // Keep the location session warm. Only a confirmed video starts a journal.
                } else if trip == nil {
                    let newTrip = try storage.start(Date(), places: draft)
                    trip = newTrip
                    if !draft.empty {
                        namedTrips[newTrip.id] = draft
                        draft = TripPlaces()
                    }
                } else {
                    try storage.append(.resume(Date()), to: &trip!)
                }
                let defaults = UserDefaults.standard
                drive = DriveFilter()
                walking = defaults.bool(forKey: "walking")
                mode = LocationMode.preference(defaults)
                if priorBatteryMonitoring == nil {
                    priorBatteryMonitoring = UIDevice.current.isBatteryMonitoringEnabled
                    UIDevice.current.isBatteryMonitoringEnabled = true
                }
                updateAccuracy()
                gps.activityType = walking ? .fitness : .automotiveNavigation
                gps.distanceFilter = kCLDistanceFilterNone
                gps.pausesLocationUpdatesAutomatically = false
                gps.showsBackgroundLocationIndicator = true
                gps.allowsBackgroundLocationUpdates = true
                gps.startUpdatingLocation()
                for link in cameras where linked {
                    if standby != nil && link.ready && link.preflight && !link.sessionOptOut {
                        link.shareGPS(true)
                    } else if link.gpsSharing { link.refreshGPS() }
                }
                recenter += 1
                live.refresh(self, start: true)
                if let event = physicalTrigger {
                    physicalTrigger = nil
                    if cameras.contains(where:{ $0.slot == event.channel && $0.ready && $0.recording }) { cameraEvent(event) }
                    else { cameraUnavailable() }
                }
            } catch { fail(error) }
        case .denied, .restricted:
            if standby != nil { cameraUnavailable() }
            if active { pause() }
            denied = true
            if requesting { message = "未获得定位授权。请在系统设置中允许使用期间访问位置，并开启精确位置。" }
            requesting = false
        default:
            if active { pause() }
        }
    }

    private func closeJourneyLinks() {
        cameraStatus = nil
        session = CameraSession()
        physicalTrigger = nil
        standby = nil
        for device in cameras where device.ready || device.connecting || device.gpsSharing { device.close() }
    }

    func runCamera(_ action: CameraCommand, on device: CameraLink? = nil) async -> String? {
        await command(action, targets:[device ?? camera])
    }

    func group(_ start: Bool) async -> String? {
        await command(start ? .start : .stop, targets:boundCameras)
    }

    private func command(_ action: CameraCommand, targets: [CameraLink]) async -> String? {
        guard !targets.isEmpty else { return "请先绑定相机" }
        guard !busy, !blocked, !requesting else { return "请先完成当前操作" }
        busy = true
        live.cameraIssue = nil
        defer { busy = false }
        var failures = [CameraSlot:String]()
        var candidates = [(device:CameraLink, session:UUID)]()
        for device in targets {
            guard device.fresh, let reading = device.reading else {
                failures[device.slot] = "未连接或状态过期"
                continue
            }
            if action == .start && device.recording && reading.shooting {
                if !session.open.contains(device.slot) { failures[device.slot] = "已在录像，未启动新录制" }
                continue
            }
            if action == .stop && reading.idle && !device.recording {
                if session.open.contains(device.slot) { failures[device.slot] = "停录时间未知，请检查机身" }
                continue
            }
            if action.allowed(reading,recording:device.recording) {
                candidates.append((device, device.session))
            } else {
                failures[device.slot] = reading.warning ?? "当前模式或状态不支持"
            }
        }
        var armedHere = false
        if action == .start, let first = candidates.first?.device {
            guard trip == nil || active else { return "请先恢复行程" }
            if standby == nil && trip == nil {
                guard UIApplication.shared.applicationState == .active else { return "请打开途影轨迹以开启定位" }
                arm(first)
                armedHere = true
                while requesting && standby != nil {
                    do { try await Task.sleep(for:.milliseconds(120)) }
                    catch { cameraUnavailable(); return "已取消开录" }
                }
                guard !denied && linked && !blocked else { return "请检查精确定位权限和相机连接" }
            }
        }
        // Launch all writes before waiting for any one camera to report its new state.
        let commands = candidates.map { device, session in
            Task { @MainActor () -> String? in
                guard device.session == session else { return "连接已变化，请重新操作" }
                if action == .start && (!device.ready || (self.standby == nil && !self.active)) { return "无法开录" }
                return await device.issue(action)
            }
        }
        for (candidate, task) in zip(candidates, commands) {
            let device = candidate.device
            if let reason = await task.value { failures[device.slot] = reason }
            else if action == .start && !(active && session.open.contains(device.slot)) {
                failures[device.slot] = "请检查录像及行程状态"
            }
        }
        if armedHere && standby != nil { cameraUnavailable() }
        guard !failures.isEmpty else { return nil }
        let details = targets.compactMap { device in
            failures[device.slot].map { device.slot.rawValue + " · " + $0 }
        }.joined(separator:"，")
        return targets.count == 1 ? details : "已确认 \(targets.count - failures.count)/\(targets.count) 台。\(details)"
    }

    func controlShutter(_ displayed: ShutterPlan, only slot: CameraSlot? = nil) {
        guard !busy, !requesting else { return }
        let selected = slot.map { displayed.single($0) } ?? displayed
        guard let action = selected.action else { return }
        Task {
            let current = shutterPlan
            guard selected == (slot.map { current.single($0) } ?? current) else {
                message = "机位连接或拍摄状态已变化，请确认后再操作。"
                return
            }
            let slots = Set(selected.devices.map(\.slot))
            let targets = cameras.filter { slots.contains($0.slot) }
            if let error = await command(action,targets:targets) { message = error }
            else if action == .photo { message = "相机已接受拍照指令" }
        }
    }

    func endJourney() async -> String? {
        guard !busy, trip != nil, !blocked else { return "当前无法结束行程" }
        let running = cameras.filter { $0.ready && $0.recording }
        if !running.isEmpty, let error = await command(.stop, targets:running) {
            return error + "，行程已保留"
        }
        guard !uncertain, !filming, session.open.isEmpty else {
            return "仍有机位未确认停录，行程已保留。请检查机身或选择仅保存手机行程。"
        }
        finish()
        return trip == nil ? nil : "行程未保存，请检查本地存储"
    }

    func pause() {
        guard active, let storage else { return }
        stopGPS()
        do {
            try storage.append(.pause(Date()), to: &trip!)
            live.refresh(self)
        }
        catch { fail(error) }
    }

    @Published var justSaved: Summary?
    @Published var detailID: UUID?

    func readTrip(_ id: UUID) async throws -> Trip {
        guard let storage else { throw TrailError.conflict }
        return try await Task.detached { try storage.read(id) }.value
    }

    func finish() {
        guard let storage, trip != nil, !blocked else { return }
        stopGPS()
        do {
            try storage.append(.end(Date()), to: &trip!)
            if let completed = trip {
                try? storage.cache(completed)
                let summary = completed.summary
                history.insert(summary, at: 0)
                justSaved = summary
                queue(summary)
            }
            trip = nil
            if linked { closeJourneyLinks() }
            live.stop()
            tab = 0
        } catch { fail(error) }
    }

    func labelMarker(_ index: Int, name: String) {
        guard !active, !blocked, let storage, trip?.markers.indices.contains(index) == true else { return }
        do {
            try storage.append(.label(index, name), to: &trip!)
            objectWillChange.send()
        } catch { fail(error) }
    }

    func mark() {
        guard active, let storage, var point = latest, Date().timeIntervalSince(point.date) < 10 else {
            message = "请等定位稳定后再标记。"
            return
        }
        do {
            // Align the highlight to the tap, even if the stationary GPS fix is older.
            point.date = Date()
            try storage.append(.mark(point), to: &trip!)
            live.refresh(self)
            objectWillChange.send()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch { fail(error) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { checkPermission() }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if linked && (error as? CLError)?.code == .locationUnknown { for link in cameras where link.gpsSharing { link.refreshGPS() } }
        if standby != nil {
            if (error as? CLError)?.code != .locationUnknown {
                cameraUnavailable()
                message = "定位中断，已退出待命。"
            }
            return
        }
        guard active else { return }
        if let reason = error as? CLError, reason.code == .locationUnknown {
            drive = DriveFilter()
            updateAccuracy()
            latest = nil
            live.refresh(self, sample: true)
            return
        }
        pause()
        message = "定位中断，行程已暂停。\(error.localizedDescription)"
    }

    private func recordable(_ raw: Fix, speedAccuracy: Double, now: Date) -> Fix? {
        guard let trip else { return nil }
        if walking { return trip.accept(raw, received: now) }
        return drive.sample(raw, speedAccuracy: speedAccuracy, received: now, trip: trip)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active || standby != nil, !requesting, !denied, let storage else { return }
        let now = Date()
        do {
            for location in locations {
                let c = location.coordinate
                let raw = Fix(lat: c.latitude, lon: c.longitude, date: location.timestamp,
                              accuracy: location.horizontalAccuracy,
                              altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
                              speed: location.speed >= 0 ? location.speed : nil,
                              course: location.course >= 0 ? location.course : nil)
                for link in cameras where linked && link.gpsSharing {
                    link.observe(raw, verticalAccuracy: location.verticalAccuracy,
                                   speedAccuracy: location.speedAccuracy, now: now)
                }
                // Warm-up fixes and repeated BLE packets never enter the journal.
                guard active else { continue }
                guard let p = recordable(raw, speedAccuracy: location.speedAccuracy, now: now) else {
                    if walking, let p = trip?.displayFix(raw, received: now, previous: latest) {
                        latest = p
                    }
                    continue
                }
                try storage.append(.sample(p), to: &trip!)
                latest = p
            }
            if active {
                updateAccuracy()
                live.refresh(self, sample: true)
            }
        } catch { fail(error) }
    }

    func remove(_ item: Summary) {
        guard let storage, !preparing else { return }
        if sending == item.id { message = "请等待该行程传输完成。"; return }
        do {
            try storage.remove(item.id)
            outbox.remove(item.id)
            namedTrips[item.id] = nil
            history.removeAll { $0.id == item.id }
            if justSaved?.id == item.id { justSaved = nil }
        } catch { message = error.localizedDescription }
    }

    func export(_ item: Summary, separate: Bool = false) {
        guard let storage, !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                share = try await Task.detached(priority: .userInitiated) {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    let trip = try storage.read(item.id)
                    let chunks = try GPX.encode(trip, separate: separate, places: storage.places(item.id))
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    do {
                        var urls: [URL] = []
                        for (index, data) in chunks.enumerated() {
                            let name = "Tuying-\(Int(item.date.timeIntervalSince1970))-\(index+1).gpx"
                            let file = folder.appendingPathComponent(name)
                            try data.write(to: file, options: [.atomic, .completeFileProtection])
                            urls.append(file)
                        }
                        return Export(files: urls, directory: folder)
                    } catch {
                        try? FileManager.default.removeItem(at: folder)
                        throw error
                    }
                }.value
            } catch { message = error.localizedDescription }
        }
    }
}
