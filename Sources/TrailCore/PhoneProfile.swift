import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Keep ownership until the camera queue has actually finished stopRunning().
struct PhoneSessionSlot<Camera: AnyObject> {
    private(set) var current: Camera?
    private(set) var closing = false

    mutating func open(_ camera:Camera) -> Bool {
        guard current == nil else { return false }
        current = camera
        return true
    }

    mutating func beginClose() -> Camera? {
        guard let current, !closing else { return nil }
        closing = true
        return current
    }

    mutating func finishClose(_ camera:Camera) -> Bool {
        guard closing, current === camera else { return false }
        current = nil
        closing = false
        return true
    }
}

// Center the preview in the physical screen, with controls inside its safe area.
struct PhoneFinderLayout {
    let preview: CGRect
    let toolbarInset: CGFloat
    let landscape: Bool

    init(safeSize: CGSize, top: CGFloat, bottom: CGFloat, fill: Bool,
         leading: CGFloat = 0, trailing: CGFloat = 0) {
        let width = safeSize.width + leading + trailing
        let height = safeSize.height + top + bottom
        landscape = width > height
        let ratio: CGFloat = landscape ? 16.0/9 : 9.0/16
        let w = fill ? width : min(width, height * ratio)
        let h = fill ? height : w / ratio
        let x = (width - w) / 2 - leading
        let y = (height - h) / 2 - top
        preview = CGRect(x:x,y:y,width:w,height:h)
        toolbarInset = fill ? 0 : max(0, y) + 12
    }
}

struct PhoneProfile: Codable, Equatable {
    enum Scene: String, Codable, CaseIterable {
        case day = "日间道路", night = "夜间道路", film = "电影质感", trip = "长途记录", custom = "自定义"
    }
    enum Stabilizer: String, Codable, CaseIterable {
        case off = "关闭", standard = "标准", cinema = "电影级"
    }
    var scene: Scene = .day
    var ultra = false
    var zoom = 1.0
    var height = 2160
    var fps = 30
    var follow = false
    var hevc = true
    // Missing on pre-1.17 profiles. Keep custom settings when reading them.
    private var hdrEnabled: Bool?
    var hdr: Bool {
        get { hdrEnabled == true }
        set {
            hdrEnabled = newValue ? true : nil
            if newValue { hevc = true }
        }
    }
    var updatedPreset: Self {
        var copy = self
        if scene == .night && bias == -0.7 && !manualExposure { copy.bias = -0.3 }
        return copy
    }
    var mic = false
    var stabilization: Stabilizer = .standard
    var bias = 0.0
    var kelvin = 0.0
    var fixedFocus = false
    var manualExposure = false
    var iso = 200.0
    var shutter = 100

    static func preset(_ scene:Scene) -> Self {
        var p = Self()
        p.scene = scene
        switch scene {
        case .night: p.bias = -0.3
        case .trip: p.stabilization = .off
        case .film: p.stabilization = .cinema
        case .day, .custom: break
        }
        return p
    }

    func rate(_ linkedFPS:Int?) -> Int {
        guard follow, let linkedFPS, [24,25,30,48,50,60].contains(linkedFPS) else { return fps }
        return linkedFPS
    }
    var lens:String { ultra ? "后置超广角" : "后置主摄" }
    var resolution:String { height == 2160 ? "4K" : "\(height)p" }
    var description:String { "\(lens) · \(resolution) · \(follow ? "跟随大疆" : "\(fps) fps")" + (hdr ? " · HDR" : "") }
}

struct PhoneLink {
    private(set) var pending = false
    private(set) var linked = false
    mutating func solo() {
        pending = false
        linked = false
    }

    mutating func prepare(enabled:Bool, together:Bool, hasStarter:Bool) {
        pending = enabled && together && hasStarter
        linked = false
    }
    mutating func confirmed() -> Bool {
        guard pending else { return false }
        pending = false
        linked = true
        return true
    }
    mutating func cancel() { pending = false; linked = false }
}
