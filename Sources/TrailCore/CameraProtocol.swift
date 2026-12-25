import Foundation

enum CameraSlot: String, CaseIterable, Codable, Identifiable {
    var id: String { rawValue }
    case a = "A", b = "B", c = "C", d = "D"

    // A keeps the original keys. Neither pairing identifiers nor nicknames go into GPX.
    func key(_ property: String) -> String {
        self == .a ? "osmo.\(property)" : "osmo.\(rawValue).\(property)"
    }
}

enum CameraModel {
    case action5Pro, pocket4

    static func supported(_ id: [UInt8]) -> Self? {
        switch id {
        case [0,0,0x44,0xff], [0x44,0xff,0,0], [0,0,0xff,0x44]: return .action5Pro
        default: return nil // No verified Pocket 4 R SDK identifier or command set yet.
        }
    }
}

struct CameraEvent: Codable, Equatable {
    enum Kind: String, Codable { case start, stop, lost, restored }
    let kind: Kind
    let date: Date
    var elapsed: Int = 0
    var mode: Int = 1
    var slot: CameraSlot?
    var channel: CameraSlot { slot ?? .a }

    func tagged(_ channel: CameraSlot) -> Self {
        var event = self
        event.slot = channel
        return event
    }
}

/// An interrupted link does not imply the camera stopped. Keep each shutter independent.
struct CameraSession {
    private(set) var started: Set<CameraSlot> = []
    private(set) var open: Set<CameraSlot> = []

    mutating func observe(_ event: CameraEvent) {
        switch event.kind {
        case .start:
            started.insert(event.channel)
            open.insert(event.channel)
        case .stop: open.remove(event.channel)
        case .lost, .restored: break
        }
    }

    func tracks(_ event: CameraEvent) -> Bool {
        event.kind == .start || started.contains(event.channel)
    }
}


// Pure state machine. A photo also sets status 3, and pre-record can have a nonzero counter.
struct RecordingDetector {
    private(set) var recording = false
    private var candidate: Int?
    private var idle = 0
    private var last = 0
    private var mode = 1

    mutating func disconnected() {
        candidate = nil
        idle = 0
    }

    mutating func update(_ body: [UInt8], now: Date) -> CameraEvent? {
        guard body.count >= 7 else { return nil }
        let seconds = Int(body[5]) | (Int(body[6]) << 8)
        let video = [0, 1, 2, 10, 40, 52].contains(Int(body[0]))
        if body[1] == 3 && video {
            idle = 0
            last = seconds
            mode = Int(body[0])
            defer { candidate = seconds }
            guard !recording, let earlier = candidate, seconds > earlier else { return nil }
            recording = true
            return CameraEvent(kind: .start, date: now, elapsed: seconds, mode: mode)
        }
        candidate = nil
        guard recording, [0,1,2,3,5].contains(body[1]) else { return nil }
        idle += 1
        guard idle >= 3 else { return nil }
        recording = false
        return CameraEvent(kind: .stop, date: now, elapsed: last, mode: mode)
    }
}

struct OsmoFrame {
    let group: UInt8
    let command: UInt8
    let type: UInt8
    let sequence: UInt16
    let body: [UInt8]
    var reply: Bool { type & 32 != 0 }

    static func bytes<T: FixedWidthInteger>(_ n: T) -> [UInt8] {
        withUnsafeBytes(of: n.littleEndian) { Array($0) }
    }

    static func crc(_ data: ArraySlice<UInt8>, _ polynomial: UInt32) -> UInt32 {
        var result: UInt32 = 0x3aa3
        for value in data {
            result ^= UInt32(value)
            for _ in 0..<8 {
                result = (result >> 1) ^ (result & 1 == 0 ? 0 : polynomial)
            }
        }
        return result
    }

    func encode() -> Data {
        var frame: [UInt8] = [170]
        frame += Self.bytes(UInt16(18 + body.count))
        frame += [type,0,0,0,0]
        frame += Self.bytes(sequence)
        frame += Self.bytes(UInt16(Self.crc(frame[...], 0xa001)))
        frame += [group, command]
        frame += body
        frame += Self.bytes(Self.crc(frame[...], 0xedb88320))
        return Data(frame)
    }

    var action5Allowed: Bool {
        guard group == 0, command == 25, !reply, body.count >= 29,
              body[26] == 2, body[27] == 0, body[28] == 0 else { return false }
        let model = Array(body.prefix(4))
        return CameraModel.supported(model) == .action5Pro
    }
}

struct OsmoDecoder {
    private var buffer: [UInt8] = []

    mutating func feed(_ data: Data) -> [OsmoFrame] {
        buffer.append(contentsOf: data)
        var result: [OsmoFrame] = []
        while buffer.count >= 12 {
            let size = Int(buffer[1]) | Int(buffer[2]) << 8
            guard buffer[0] == 170, (18...1023).contains(size), buffer[4] == 0,
                  OsmoFrame.bytes(UInt16(OsmoFrame.crc(buffer[..<10], 0xa001))).elementsEqual(buffer[10..<12])
            else { buffer.removeFirst(); continue }
            guard buffer.count >= size else { break }
            let end = size-4
            guard OsmoFrame.bytes(OsmoFrame.crc(buffer[..<end], 0xedb88320)).elementsEqual(buffer[end..<size])
            else { buffer.removeFirst(); continue }
            let seq = UInt16(buffer[8]) | UInt16(buffer[9]) << 8
            result.append(OsmoFrame(group: buffer[12], command: buffer[13], type: buffer[3],
                                    sequence: seq, body: Array(buffer[14..<end])))
            buffer.removeFirst(size)
        }
        return result
    }
}
