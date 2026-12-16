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
        if recorder.trip?.id.uuidString == tripID, recorder.active {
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
