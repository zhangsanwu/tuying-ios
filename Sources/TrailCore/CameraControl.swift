import Foundation

enum CaptureMode: UInt8, CaseIterable {
    case video = 1, night = 40, photo = 5, slow = 0, lapse = 2, motion = 10, follow = 52

    var name: String {
        switch self {
        case .video: return "普通录像"
        case .night: return "超级夜景"
        case .photo: return "拍照"
        case .slow: return "慢动作"
        case .lapse: return "静止延时"
        case .motion: return "运动延时"
        case .follow: return "人物跟随"
        }
    }
    var icon: String {
        switch self {
        case .video: return "video"
        case .night: return "moon.stars"
        case .photo: return "camera"
        case .slow: return "slowmo"
        case .lapse: return "clock"
        case .motion: return "forward"
        case .follow: return "person.crop.rectangle"
        }
    }
}

struct CameraReadout: Equatable {
    let mode: CaptureMode?
    let state: UInt8
    let elapsed: Int
    let battery: Int?
    let remaining: Int?
    let capacity: Int?
    let heat: Int
    let format: String
    let frameRate: Int?
    var shooting: Bool { state == 3 }
    var idle: Bool { state == 1 || state == 5 }
    var warning: String? {
        if heat >= 2 { return "相机过热，暂时无法拍摄" }
        if heat == 1 { return "相机温度较高" }
        if let battery, battery <= 20 { return "相机电量仅剩 \(battery)%" }
        if mode != .photo, let remaining, remaining < 600 { return "剩余录像时间不足 10 分钟" }
        return nil
    }
    var time: String {
        guard let remaining else { return "—" }
        if remaining < 60 { return "\(remaining) 秒" }
        return remaining < 3600 ? "\(remaining/60) 分" : "\(remaining/3600) 小时 \(remaining/60%60) 分"
    }

    init?(_ b: [UInt8]) {
        guard b.count >= 7, b.count <= 29 || b[29] == 0 else { return nil }
        func uint(_ i: Int) -> Int? {
            guard b.count >= i+4 else { return nil }
            let n = (0..<4).reduce(0) { $0 | (Int(b[i+$1]) << (8*$1)) }
            return n == 0xffffffff ? nil : n
        }
        mode = CaptureMode(rawValue:b[0])
        state = b[1]
        elapsed = Int(b[5]) | (Int(b[6]) << 8)
        battery = b.count > 37 && b[37] <= 100 ? Int(b[37]) : nil
        heat = b.count > 30 && b[30] <= 3 ? Int(b[30]) : 0
        remaining = uint(23)
        capacity = uint(15)
        if mode == .photo {
            frameRate = nil
            format = [4:"4:3",3:"16:9"][Int(b[2])] ?? "照片"
        } else {
            let size = [10:"1080p",16:"4K",45:"2.7K",66:"1080p 竖屏",67:"2.7K 竖屏",
                        95:"2.7K 4:3",103:"4K 4:3",109:"4K 竖屏"][Int(b[2])]
            let fps = [1:24,2:25,3:30,4:48,5:50,6:60,10:100,7:120,19:200,8:240][Int(b[3])]
            frameRate = mode == .slow ? nil : fps
            let rate = mode == .slow ? (b[3] > 0 ? "\(b[3])×" : nil) : fps.map { "\($0) fps" }
            let text = [size,rate].compactMap { $0 }.joined(separator:" · ")
            format = text.isEmpty ? "—" : text
        }
    }
}

enum CameraCommand: Equatable {
    case start, stop, photo, mode(CaptureMode)
    var label: String {
        switch self {
        case .start: return "正在开录"
        case .stop: return "等待停录"
        case .photo: return "正在拍照"
        case .mode: return "正在切换"
        }
    }
    func frame(identity: [UInt8], sequence: UInt16) -> OsmoFrame {
        let cmd: UInt8
        let value: UInt8
        switch self {
        case .mode(let target): cmd = 4; value = target.rawValue
        case .start, .photo: cmd = 3; value = 0
        case .stop: cmd = 3; value = 1
        }
        var data = Array(identity.prefix(4))
        data.append(value)
        data += [0,0,0,0]
        return OsmoFrame(group:29,command:cmd,type:2,sequence:sequence,body:data)
    }
    func allowed(_ reading: CameraReadout, recording: Bool) -> Bool {
        switch self {
        case .start: return reading.idle && !recording && reading.mode != nil && reading.mode != .photo && reading.heat < 2
        case .stop: return recording && reading.shooting && reading.mode != .photo
        case .photo: return reading.idle && !recording && reading.mode == .photo && reading.heat < 2
        case .mode: return reading.idle && !recording
        }
    }
    func confirmed(_ reading: CameraReadout, recording: Bool) -> Bool {
        switch self {
        case .start: return recording && reading.shooting && reading.mode != .photo
        case .stop: return !recording && reading.idle
        case .photo: return reading.mode == .photo && reading.shooting
        case .mode(let target): return !recording && reading.idle && reading.mode == target
        }
    }
}

// Capture the scope and intent shown to the user, without volatile battery or clock data.
struct ShutterPlan: Equatable {
    struct Device: Equatable, Identifiable {
        let slot: CameraSlot
        let session: UUID
        let mode: CaptureMode?
        let recording: Bool
        let fresh: Bool
        let action: CameraCommand?
        var id: CameraSlot { slot }

        init(slot: CameraSlot, session: UUID, reading: CameraReadout?, recording: Bool) {
            self.slot = slot
            self.session = session
            self.recording = recording
            mode = reading?.mode
            fresh = reading != nil
            let intent: CameraCommand = recording ? .stop : reading?.mode == .photo ? .photo : .start
            action = reading.flatMap { intent.allowed($0,recording:recording) ? intent : nil }
        }
    }

    let devices: [Device]
    var multiple: Bool { devices.count > 1 }
    var recordingCount: Int { devices.filter { $0.fresh && $0.recording }.count }
    var stopping: Bool { devices.contains { $0.recording } }
    var action: CameraCommand? {
        guard multiple else { return devices.first?.action }
        // Never take a photo from a group video command or restart an idle camera on stop.
        let intent: CameraCommand = stopping ? .stop : .start
        return devices.contains { $0.action == intent } ? intent : nil
    }
    var focus: CameraSlot? {
        (devices.first { $0.action == .stop } ?? devices.first { $0.action == .start }
            ?? devices.first { $0.fresh } ?? devices.first)?.slot
    }
    func single(_ slot: CameraSlot) -> ShutterPlan {
        ShutterPlan(devices:devices.filter { $0.slot == slot })
    }
}

struct MovieClock: Equatable {
    private(set) var start: Date?
    private(set) var previous: Int?

    mutating func observe(seconds: Int, at now: Date) {
        let anchor = now.addingTimeInterval(-Double(seconds))
        // Use the device counter. Avoid jitter during repeated notifications.
        if let start, abs(anchor.timeIntervalSince(start)) < 1.25 { return }
        start = anchor
    }

    mutating func stop(seconds: Int) {
        previous = seconds
        start = nil
    }

    mutating func lost() { start = nil }

    func duration(at now: Date) -> Int {
        start.map { max(0, Int(now.timeIntervalSince($0))) } ?? previous ?? 0
    }

    static func text(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return s < 3600 ? String(format:"%02d:%02d",s/60,s%60)
            : String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)
    }
}
