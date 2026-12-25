import ActivityKit
import AppIntents
import Foundation

struct TrailAttributes: ActivityAttributes {
    typealias ContentState = LiveSnapshot
    let tripID: String
}

struct PauseTrailIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "暂停行程"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "行程") var tripID: String

    init() {}
    init(id: String) { tripID = id }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !TRAIL_WIDGET
        let recorder = Recorder.shared
        if recorder.trip?.id.uuidString == tripID, recorder.active,
           !recorder.busy, !recorder.filming {
            recorder.pause()
            await recorder.live.waitForDelivery()
        }
        #endif
        return .result()
    }
}

struct MarkTrailIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "标记当前位置"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "行程") var tripID: String

    init() {}
    init(id: String) { tripID = id }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !TRAIL_WIDGET
        let recorder = Recorder.shared
        if recorder.trip?.id.uuidString == tripID, recorder.active {
            recorder.mark()
            await recorder.live.waitForDelivery()
        }
        #endif
        return .result()
    }
}

struct ResumeTrailIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "继续行程"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "行程") var tripID: String

    init() {}
    init(id: String) { tripID = id }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !TRAIL_WIDGET
        let recorder = Recorder.shared
        if recorder.trip?.id.uuidString == tripID, !recorder.active {
            recorder.resumeFromLive(tripID)
            await recorder.live.waitForDelivery()
        }
        #endif
        return .result()
    }
}

struct CameraTrailIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "控制行程相机"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "行程") var tripID: String
    @Parameter(title: "开始录像") var startVideo: Bool

    init() {}
    @Parameter(title:"机位") var slot: String?
    init(id:String, start:Bool, slot:String?) {
        self.slot = slot
        tripID = id
        startVideo = start
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !TRAIL_WIDGET
        let r = Recorder.shared
        if r.trip?.id.uuidString == tripID, r.active, !r.busy,
           let target = r.cameras.first(where:{ $0.slot.rawValue == (slot ?? "A") }),
           target.fresh, target.recording != startVideo {
        let error = await r.runCamera(startVideo ? .start : .stop, on:target)
        if r.trip?.id.uuidString == tripID {
            r.live.cameraIssue = error == nil ? nil : "请在机身确认"
            r.live.refresh(r)
            await r.live.waitForDelivery()
        }
        }
        #endif
        return .result()
    }
}
