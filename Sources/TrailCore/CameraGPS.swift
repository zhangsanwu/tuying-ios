import Foundation

/// One recent sensor reading for DJI command 00/17. Never queues a history or changes the GPX.
struct CameraGPS {
    private static let lifetime: TimeInterval = 2.5
    private var measurement: Fix?
    private var payload: [UInt8] = []
    private var enabledSince: Date?

    mutating func start(at now: Date) {
        self = CameraGPS()
        enabledSince = now
    }

    mutating func stop() { self = CameraGPS() }

    mutating func offer(_ raw: Fix, verticalAccuracy: Double, speedAccuracy: Double, now: Date) {
        guard let enabledSince, raw.date >= enabledSince,
              raw.date > (measurement?.date ?? .distantPast),
              (0..<Self.lifetime).contains(now.timeIntervalSince(raw.date)),
              let fix = raw.cleaned(), fix.accuracy <= 30 else { return }
        if let prior = measurement {
            let dt = fix.date.timeIntervalSince(prior.date)
            if dt <= 30 && prior.meters(to: fix) > 85*dt + max(fix.accuracy, prior.accuracy) { return }
        }
        // Use the observation's timestamp for every repeat, including across midnight.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let c = calendar.dateComponents([.year,.month,.day,.hour,.minute,.second], from: fix.date)
        guard let y = c.year, (2000...9999).contains(y), let m = c.month, let d = c.day,
              let h = c.hour, let minute = c.minute, let second = c.second else { return }

        var body: [UInt8] = []
        func word<T: FixedWidthInteger>(_ value: T) { body += OsmoFrame.bytes(value) }
        func accuracy(_ value: Double, _ scale: Double) -> UInt32 {
            let scaled = (value * scale).rounded()
            guard value >= 0, scaled < Double(UInt32.max) else { return .max }
            return UInt32(scaled)
        }
        word(Int32(y * 10000 + m * 100 + d))
        word(Int32(h * 10000 + minute * 100 + second))
        word(Int32((fix.lon * 1e7).rounded()))
        word(Int32((fix.lat * 1e7).rounded()))
        let altitude = fix.altitude.flatMap { Int32(exactly: ($0 * 1000).rounded()) }
        word(altitude ?? 0)
        let speed = fix.speed.flatMap { $0 <= 100 ? $0 : nil }
        let hasVelocity = speed != nil && (speed == 0 || fix.course != nil)
        let angle = (fix.course ?? 0) * .pi / 180
        let cmPerSecond = hasVelocity ? (speed ?? 0) * 100 : 0
        word(Float(cmPerSecond * cos(angle)).bitPattern)
        word(Float(cmPerSecond * sin(angle)).bitPattern)
        word(UInt32(0)) // No measured downward velocity from CLLocation.
        word(altitude == nil ? UInt32.max : accuracy(verticalAccuracy, 1000))
        word(accuracy(fix.accuracy, 1000))
        word(hasVelocity ? accuracy(speedAccuracy, 100) : UInt32.max)
        word(UInt32(0)) // iOS provides no satellite count. Do not invent one.
        measurement = fix
        payload = body
    }

    func packet(at now: Date, sequence: UInt16) -> Data? {
        guard let measurement, (0..<Self.lifetime).contains(now.timeIntervalSince(measurement.date)) else { return nil }
        return OsmoFrame(group: 0, command: 0x17, type: 0, sequence: sequence, body: payload).encode()
    }
}
