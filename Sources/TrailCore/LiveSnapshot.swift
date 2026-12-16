import Foundation

// Only presentation data crosses the ActivityKit boundary.
struct LiveSnapshot: Codable, Hashable {
    let timerStart: Date?
    let elapsed: Int
    let meters: Double
    let speed: Double?
    let accuracy: Int?
    let marks: Int
    let route: String?
    var camera: String? = nil
    var waiting: Bool? = nil
    var battery: Int? = nil

    var paused: Bool { timerStart == nil }
    var canMark: Bool { !paused && accuracy != nil }
}
