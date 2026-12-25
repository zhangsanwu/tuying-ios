import AppIntents
import UIKit

enum VoiceMode: String, AppEnum {
    case video, night, photo, slow, lapse, motion, follow
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "拍摄模式"
    static var caseDisplayRepresentations: [VoiceMode:DisplayRepresentation] = [
        .video:"普通录像", .night:"超级夜景", .photo:"拍照", .slow:"慢动作",
        .lapse:"静止延时", .motion:"运动延时", .follow:"人物跟随"
    ]
    var capture: CaptureMode {
        switch self {
        case .video: return .video
        case .night: return .night
        case .photo: return .photo
        case .slow: return .slow
        case .lapse: return .lapse
        case .motion: return .motion
        case .follow: return .follow
        }
    }
}

@MainActor
private func voiceCamera(_ action: CameraCommand) async -> String {
    let r = Recorder.shared
    let camera = r.camera
    r.tab = 0
    for _ in 0..<25 {
        if UIApplication.shared.applicationState == .active { break }
        if Task.isCancelled { return "已取消" }
        try? await Task.sleep(for:.milliseconds(100))
    }
    guard UIApplication.shared.applicationState == .active else { return "请解锁手机并打开途影轨迹" }
    guard camera.bound != nil else { return "请先在相机联动中绑定大疆相机" }
    camera.reconnectBound(r,explicit:true)
    for _ in 0..<60 {
        if camera.fresh || !camera.connecting { break }
        if Task.isCancelled { return "已取消" }
        try? await Task.sleep(for:.milliseconds(100))
    }
    guard camera.fresh, !Task.isCancelled else { return "未连接相机，请检查蓝牙" }
    if case .mode(let mode) = action, mode == camera.reading?.mode {
        return "当前已是\(mode.name)"
    }
    if let error = await r.runCamera(action) { return error }
    switch action {
    case .start: return "已开始录像，正在记录行程"
    case .stop: return r.active ? "已停止录像，行程继续记录" : "已停止录像"
    case .mode(let mode): return "已切换到\(mode.name)"
    case .photo: return "相机已接受拍照指令"
    }
}

@MainActor
private func voiceGroup(_ start: Bool) async -> String {
    let r = Recorder.shared
    r.tab = 0
    for _ in 0..<25 {
        if UIApplication.shared.applicationState == .active { break }
        do { try await Task.sleep(for:.milliseconds(100)) } catch { return "已取消" }
    }
    guard UIApplication.shared.applicationState == .active else { return "请先解锁手机" }
    let links = r.boundCameras
    guard !links.isEmpty else { return "请先在多机位面板绑定相机" }
    // A stop must reach online cameras immediately, even if another camera is offline.
    if start {
        for link in links { link.reconnectBound(r,explicit:true) }
        for _ in 0..<60 {
            if !links.contains(where:{ !$0.fresh && $0.connecting }) { break }
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return "已取消" }
        }
    }
    guard !Task.isCancelled else { return "已取消" }
    if let issue = await r.group(start) { return issue }
    return start ? "\(links.count) 台相机已确认录像，行程记录中" : "\(links.count) 台相机已确认停录"
}

struct StartAllFilmingIntent: AppIntent {
    static var title: LocalizedStringResource = "全部开始录像"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await voiceGroup(true)
        return .result(dialog:"\(reply)")
    }
}

struct StopAllFilmingIntent: AppIntent {
    static var title: LocalizedStringResource = "全部停止录像"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await voiceGroup(false)
        return .result(dialog:"\(reply)")
    }
}

struct StartFilmingIntent: AppIntent {
    static var title: LocalizedStringResource = "开始录像"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await voiceCamera(.start)
        return .result(dialog:"\(reply)")
    }
}
struct StopFilmingIntent: AppIntent {
    static var title: LocalizedStringResource = "停止录像"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await voiceCamera(.stop)
        return .result(dialog:"\(reply)")
    }
}
struct SwitchCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "切换拍摄模式"
    static var openAppWhenRun: Bool { true }
    @Parameter(title:"拍摄模式") var mode: VoiceMode
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await voiceCamera(.mode(mode.capture))
        return .result(dialog:"\(reply)")
    }
}
struct HighlightIntent: AppIntent {
    static var title: LocalizedStringResource = "标记精彩片段"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let r = Recorder.shared
        let count = r.trip?.markers.count ?? 0
        guard r.active else { return .result(dialog:"当前没有正在记录的行程") }
        r.mark()
        let reply = (r.trip?.markers.count ?? 0) > count ? "已添加精彩标记" : "暂时无法标记，请检查定位"
        return .result(dialog:"\(reply)")
    }
}
struct ReportCameraIntent: AppIntent {
    static var title: LocalizedStringResource = "查询相机状态"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let links = Recorder.shared.boundCameras
        if links.count > 1 {
            let reply = links.map { link in
                let status = link.fresh ? (link.recording ? "录像中" : "已连接") : "状态未知"
                return link.slot.rawValue + " 机位" + status
            }.joined(separator:"，")
            return .result(dialog:"\(reply)")
        }
        let camera = links.first ?? Recorder.shared.camera
        guard camera.fresh, let readout = camera.reading else { return .result(dialog:"未收到相机状态，请打开途影轨迹连接相机") }
        var reply = camera.recording ? "正在录像" : (readout.idle ? "未录像" : "正在确认相机状态")
        if let mode = readout.mode { reply += "，\(mode.name)" }
        if let battery = readout.battery { reply += "，电量百分之\(battery)" }
        if readout.remaining != nil { reply += "，剩余录像时间\(readout.time)" }
        return .result(dialog:"\(reply)")
    }
}
struct FinishJourneyIntent: AppIntent {
    static var title: LocalizedStringResource = "结束行程"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let r = Recorder.shared
        let distance = km(r.trip?.meters ?? 0)
        let error = await r.endJourney()
        let reply = error ?? "已保存行程，共\(distance)公里"
        return .result(dialog:"\(reply)")
    }
}

struct TrailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:StartAllFilmingIntent(),phrases:["用\(.applicationName)全部开始录像"],
                    shortTitle:"全部开录",systemImageName:"video.badge.plus")
        AppShortcut(intent:StopAllFilmingIntent(),phrases:["用\(.applicationName)全部停止录像"],
                    shortTitle:"全部停录",systemImageName:"stop.circle")
        AppShortcut(intent:StartFilmingIntent(), phrases:[
            "用\(.applicationName)开始录像", "用\(.applicationName)继续录像"
        ],shortTitle:"开始录像",systemImageName:"video.fill")
        AppShortcut(intent:StopFilmingIntent(),phrases:["用\(.applicationName)停止录像"],
                    shortTitle:"停止录像",systemImageName:"stop.fill")
        AppShortcut(intent:HighlightIntent(),phrases:["用\(.applicationName)标记精彩片段"],
                    shortTitle:"标记精彩片段",systemImageName:"flag.fill")
        AppShortcut(intent:ReportCameraIntent(),phrases:["查询\(.applicationName)相机状态"],
                    shortTitle:"相机状态",systemImageName:"camera")
        AppShortcut(intent:FinishJourneyIntent(),phrases:["用\(.applicationName)结束行程"],
                    shortTitle:"结束行程",systemImageName:"checkmark.circle")
        AppShortcut(intent:SwitchCaptureIntent(),phrases:["让\(.applicationName)切换到\(\.$mode)"],
                    shortTitle:"切换拍摄模式",systemImageName:"camera.rotate")
    }
}
