import ActivityKit
import UIKit

@MainActor
final class LiveCoordinator: ObservableObject {
    private typealias Session = Activity<TrailAttributes>
    var cameraIssue: String?
    private var session: Session?
    private var delivery: Task<Void, Never>?
    private var lastSent = Date.distantPast
    private var hadFix = false
    private let authorization = ActivityAuthorizationInfo()
    private let installed = Bundle.main.builtInPlugInsURL.map {
        FileManager.default.fileExists(atPath: $0.appendingPathComponent("TripLive.appex/TripLive").path)
    } ?? false

    @Published private(set) var issue: String?
    @Published var enabled = UserDefaults.standard.object(forKey: "live.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "live.enabled") }
    }
    @Published var showRoute = UserDefaults.standard.bool(forKey: "live.route") {
        didSet { UserDefaults.standard.set(showRoute, forKey: "live.route") }
    }

    func checkAvailability() {
        if !installed { issue = "未检测到实时活动扩展。请在签名时保留 App 扩展并重新安装。" }
        else if !authorization.areActivitiesEnabled { issue = "请在 iPhone 设置中允许途影轨迹使用实时活动。" }
        else { issue = nil }
    }

    func restore(_ recorder: Recorder) {
        checkAvailability()
        let id = recorder.trip?.id.uuidString
        for existing in Session.activities {
            if enabled, existing.attributes.tripID == id, session == nil {
                session = existing
            } else {
                Task { await existing.end(nil, dismissalPolicy: .immediate) }
            }
        }
        refresh(recorder)
    }

    func refresh(_ recorder: Recorder, start: Bool = false, sample: Bool = false) {
        guard enabled, !recorder.blocked, let trip = recorder.trip ?? recorder.standby else {
            stop()
            return
        }
        if session?.attributes.tripID != trip.id.uuidString { stop() }
        if let current = session, current.activityState == .dismissed || current.activityState == .ended {
            session = nil
        }
        guard session != nil || start else { return }
        let now = Date()
        var state = trip.liveSnapshot(at: now, latest: recorder.latest,
                                      places: showRoute ? recorder.namedTrips[trip.id] : nil)
        state.camera = recorder.cameraStatus
        let camera = recorder.liveCamera
        state.slot = camera.slot.rawValue
        let hasStatus = camera.fresh && recorder.cameraStatus != "蓝牙断连"
        state.lostLink = !hasStatus && (recorder.linked || camera.connecting)
        state.cameraIssue = cameraIssue
        if hasStatus, let reading = camera.reading {
            state.battery = reading.battery
            if camera.recording {
                state.movieStart = camera.movie.start
            } else {
                state.previousMovie = camera.movie.previous
                state.canFilm = recorder.active && CameraCommand.start.allowed(reading, recording:false)
            }
        }
        if recorder.standby != nil { state.waiting = true }
        if sample && hadFix == state.canMark && now.timeIntervalSince(lastSent) < 5 { return }
        hadFix = state.canMark
        lastSent = now
        let expiration = state.paused ? nil : now.addingTimeInterval(15)
        let content = ActivityContent(state: state, staleDate: expiration)
        if let session {
            // Keep a pending GPS refresh from overwriting a newer pause or marker.
            let previous = delivery
            delivery = Task {
                await previous?.value
                await session.update(content)
            }
        } else if UIApplication.shared.applicationState == .active {
            checkAvailability()
            guard issue == nil else { return }
            do {
                session = try Session.request(attributes: TrailAttributes(tripID: trip.id.uuidString),
                                              content: content, pushType: nil)
            } catch {
                issue = "实时活动启动失败，轨迹记录不受影响。可关闭后重新开启。"
            }
        }
    }

    func waitForDelivery() async { await delivery?.value }

    func stop() {
        cameraIssue = nil
        guard let current = session else { return }
        session = nil
        let previous = delivery
        delivery = Task {
            await previous?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
