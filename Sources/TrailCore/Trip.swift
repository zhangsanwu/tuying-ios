import Foundation

struct Fix: Codable, Equatable {
    let lat: Double
    let lon: Double
    var date: Date
    let accuracy: Double
    var altitude: Double?
    var speed: Double?
    var course: Double?

    func meters(to b: Fix) -> Double {
        let rad = Double.pi / 180
        let x = sin((b.lat - lat) * rad / 2)
        let y = sin((b.lon - lon) * rad / 2)
        let h = x*x + cos(lat * rad) * cos(b.lat * rad) * y*y
        return 12_742_000 * asin(sqrt(min(1, max(0, h))))
    }

    func cleaned() -> Fix? {
        guard (-90...90).contains(lat), (-180..<180).contains(lon),
              (0...50).contains(accuracy), date.timeIntervalSince1970.isFinite else { return nil }
        var result = self
        if let alt = altitude, !alt.isFinite { result.altitude = nil }
        if let s = speed, !s.isFinite || s < 0 { result.speed = nil }
        if let c = course, !(0..<360).contains(c) { result.course = nil }
        return result
    }
}

enum LocationMode: String {
    case smart, high, navigation, economy

    static func preference(_ defaults: UserDefaults) -> Self {
        if let value = defaults.string(forKey: "locationMode"), let mode = Self(rawValue: value) {
            return mode
        }
        return defaults.bool(forKey: "economy") ? .economy : .smart
    }

    var title: String {
        switch self {
        case .smart: return "智能"
        case .high: return "高精度"
        case .navigation: return "导航级"
        case .economy: return "约十米"
        }
    }

    func effective(powered: Bool, lowPower: Bool, walking: Bool, longStop: Bool) -> Self {
        switch self {
        case .smart:
            return powered && !lowPower && !walking && !longStop ? .navigation : .high
        case .navigation: return powered ? .navigation : .high
        case .high, .economy: return self
        }
    }
}

// Session state only. The filtered samples themselves are persisted for deterministic replay.
struct DriveFilter {
    private var quietSince: Date?
    private var possibleCreep = false
    private(set) var parked = false
    private(set) var longStop = false

    mutating func sample(_ raw: Fix, speedAccuracy: Double, received: Date, trip: Trip) -> Fix? {
        guard var p = trip.candidate(raw, received: received) else { return nil }
        if !(0...1.5).contains(speedAccuracy) || (p.speed ?? 0) > 85 { p.speed = nil }
        guard let prev = trip.last, p.date.timeIntervalSince(prev.date) <= 5 else {
            self = DriveFilter()
            return p
        }
        let distance = prev.meters(to: p)
        let scatter = min(18, max(4, (prev.accuracy + p.accuracy) * 0.75))
        // A missing speed is not a measured stop. Keep the time of a good
        // position near the parking anchor, without manufacturing a speed.
        guard p.accuracy <= 25, let speed = p.speed else {
            possibleCreep = false
            if parked {
                guard p.accuracy <= 25, distance <= scatter else { return nil }
                return anchored(prev, p, speed: nil)
            }
            self = DriveFilter()
            p.speed = nil
            return trip.accept(p, received: received)
        }
        if speed >= 0.35 {
            if parked && speed < 0.8 && distance <= scatter && !possibleCreep {
                possibleCreep = true
                return anchored(prev, p, speed: speed)
            }
            self = DriveFilter()
            return p
        }
        possibleCreep = false
        if distance > scatter {
            // Keep a genuine braking point, reject isolated jumps at a standstill.
            if parked { return nil }
            quietSince = p.date
            return p
        }
        let start = quietSince ?? p.date
        quietSince = start
        let seconds = p.date.timeIntervalSince(start)
        parked = seconds >= 1
        longStop = seconds >= 15
        return anchored(prev, p, speed: parked ? 0 : speed)
    }

    private func anchored(_ prev: Fix, _ p: Fix, speed: Double?) -> Fix {
        Fix(lat: prev.lat, lon: prev.lon, date: p.date,
            accuracy: max(prev.accuracy, p.accuracy), altitude: p.altitude,
            speed: speed, course: nil)
    }
}

enum Entry: Codable {
    case camera(CameraEvent)
    case label(Int, String)
    case begin(Date), sample(Fix), mark(Fix), pause(Date), resume(Date), end(Date)
}

struct Summary: Identifiable, Codable {
    let id: UUID
    let date: Date
    let seconds: Double
    let meters: Double
    let count: Int
    let marks: Int
    let preview: [[Fix]]
}

struct Trip {
    let id: UUID
    private(set) var started: Date?
    private(set) var since: Date?
    private(set) var lastEvent = Date.distantPast
    private(set) var finished = false
    private(set) var duration: TimeInterval = 0
    private(set) var meters: Double = 0
    private(set) var segments: [[Fix]] = []
    private(set) var labels: [Int: String] = [:]
    private(set) var markers: [Fix] = []
    private(set) var markerOffsets: [TimeInterval] = []
    private(set) var pointCount = 0
    private(set) var cameraEvents: [CameraEvent] = []
    private var needsSegment = true
    init(id: UUID) { self.id = id }
    var active: Bool { since != nil }
    var last: Fix? { needsSegment ? nil : segments.last?.last }
    var lastRecorded: Fix? { segments.last?.last }

    func elapsed(at time: Date) -> Double {
        duration + (since.map { max(0, time.timeIntervalSince($0)) } ?? 0)
    }

    func liveSnapshot(at now: Date, latest: Fix?, places: TripPlaces?) -> LiveSnapshot {
        let current = latest.flatMap { point -> Fix? in
            guard let since, point.date >= since,
                  (0..<10).contains(now.timeIntervalSince(point.date)) else { return nil }
            return point.cleaned()
        }
        let route = places.flatMap { value -> String? in
            guard !value.empty else { return nil }
            // Bound the payload even for pasted Unicode names.
            return TripPlaces(start: String(value.start.unicodeScalars.prefix(40)),
                              end: String(value.end.unicodeScalars.prefix(40))).title
        }
        return LiveSnapshot(timerStart: since?.addingTimeInterval(-duration),
                            elapsed: Int(elapsed(at: now)), meters: meters,
                            speed: current?.speed.map { $0 * 3.6 },
                            accuracy: current.map { Int(ceil($0.accuracy)) },
                            marks: markers.count, route: route)
    }

    // A more precise stationary fix may improve the map without creating mileage.
    func displayFix(_ raw: Fix, received: Date, previous: Fix?) -> Fix? {
        guard let start = since, let prior = last, let p = raw.cleaned(),
              p.date >= start, p.date > prior.date, p.date <= received,
              received.timeIntervalSince(p.date) < 5,
              (p.speed ?? 0) < 0.65,
              p.meters(to: prior) <= max(8, prior.accuracy + p.accuracy) else { return nil }
        if let previous {
            guard p.date > previous.date else { return nil }
            if p.date.timeIntervalSince(previous.date) < 10, p.accuracy > previous.accuracy + 3 { return nil }
        }
        return p
    }

    // Shared validation runs before any movement state is updated.
    fileprivate func candidate(_ raw: Fix, received: Date) -> Fix? {
        guard let start = since, let p = raw.cleaned(), p.date >= start,
              p.date <= received, received.timeIntervalSince(p.date) <= 120,
              p.date > (lastRecorded?.date ?? .distantPast) else { return nil }
        if let prev = last {
            let dt = p.date.timeIntervalSince(prev.date)
            guard dt >= 0.85 else { return nil }
            let d = prev.meters(to: p)
            if dt <= 30 {
                guard d <= 85 * dt + max(p.accuracy, prev.accuracy) else { return nil }
            }
        }
        return p
    }

    func accept(_ raw: Fix, received: Date) -> Fix? {
        guard let p = candidate(raw, received: received) else { return nil }
        if let prev = last, p.date.timeIntervalSince(prev.date) <= 30 {
            let noise = min(15, max(2, (p.accuracy + prev.accuracy) * 0.35))
            if (p.speed ?? 0) < 0.65 && prev.meters(to: p) < noise { return nil }
        }
        return p
    }

    mutating func apply(_ event: Entry) {
        switch event {
        case .camera(let event): cameraEvents.append(event)
        case .begin(let t):
            started = t
            since = t
            lastEvent = t
        case .sample(let p):
            if let prior = last, p.date.timeIntervalSince(prior.date) <= 30 {
                meters += prior.meters(to: p)
            } else {
                segments.append([])
            }
            needsSegment = false
            let i = segments.count - 1
            segments[i].append(p)
            lastEvent = max(lastEvent, p.date)
            pointCount += 1
        case .label(let index, let name):
            if markers.indices.contains(index) {
                let text = String(TripPlaces.clean(name).unicodeScalars.prefix(32))
                labels[index] = text.isEmpty ? nil : text
            }
        case .mark(let p):
            markerOffsets.append(elapsed(at:p.date))
            markers.append(p)
        case .resume(let t):
            since = t
            lastEvent = t
            needsSegment = true
        case .pause(let t), .end(let t):
            lastEvent = max(lastEvent, t)
            duration = elapsed(at: lastEvent)
            since = nil
            if case .end = event { finished = true }
        }
    }

    func preview(maxPoints: Int) -> [[Fix]] {
        let step = max(1, (pointCount + maxPoints - 1) / maxPoints)
        return segments.map { group in
            var chosen = stride(from: 0, to: group.count, by: step).map { group[$0] }
            if let end = group.last, chosen.last != end { chosen.append(end) }
            return chosen
        }
    }

    var summary: Summary {
        Summary(id: id, date: started ?? lastEvent, seconds: elapsed(at: lastEvent),
                meters: meters, count: pointCount, marks: markers.count, preview: preview(maxPoints: 120))
    }
}

enum TrailError: LocalizedError {
    case broken, empty, tooLarge, conflict
    var errorDescription: String? {
        switch self {
        case .broken: return "记录不完整，已保留本地文件。请检查可用空间后重试。"
        case .empty: return "有效里程不足，至少需要两个有位移的轨迹点。"
        case .tooLarge: return "文件过大，请分段导出。"
        case .conflict: return "请先结束或恢复未完成的行程。"
        }
    }
}
