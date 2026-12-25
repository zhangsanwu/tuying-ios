import Foundation

// Action 5 Pro local viewfinder. Wire layout and timing adapted from RB14/dji-vcam
// (MIT, copyright 2026 razboy, full notice in README). No shutter or mode commands.
struct PreviewLink {
    enum Phase { case handshake, settling, register, trigger, streaming }
    private(set) var phase = Phase.handshake
    private var session: UInt16
    private var base: UInt16
    private var channel: UInt16
    private var serial: UInt16 = 0xa000
    private var sequence: UInt16 = 0
    private var counter: UInt8 = 0
    private var beat: UInt16 = 0
    private var videoCursor: UInt16 = 0
    private var fileCursor: UInt16 = 0
    private var nextStep: TimeInterval = 0
    private var nextAck: TimeInterval = 0
    private var nextBeat: TimeInterval = 0
    private var nextRegister: TimeInterval = 0
    private var nextTrigger: TimeInterval = 0
    private var rounds = 0
    private var decoder = NetworkPacket.Decoder()
    private var pending: [Data] = []
    private var video = PreviewVideo()
    private(set) var packets = 0

    init(session: UInt16 = .random(in:0x1000...0xfffe), base: UInt16 = .random(in:0x1000...0xf000)) {
        self.session = session
        self.base = base & 0xfff8
        channel = self.base
    }

    static func introduction(client: String) -> Data {
        var fields: [UInt8] = [32]
        fields += client.utf8.prefix(32)
        fields += [4,111,115,109,111]
        return NetworkPacket(sender:2,receiver:7,sequence:0x8092,flags:0x40,group:7,command:0x45,payload:fields).encode()
    }

    static func datagram(_ type: UInt8, session: UInt16, seq: UInt16, body: [UInt8]) -> Data {
        var bytes = OsmoFrame.bytes(UInt16(body.count+8) | 0x8000)
        bytes += OsmoFrame.bytes(session)
        bytes += OsmoFrame.bytes(seq)
        bytes.append(type)
        bytes.append(bytes.reduce(0,^))
        return Data(bytes + body)
    }

    private static let info: [UInt8] = {
        var p = [UInt8](repeating:0,count:62)
        p[1] = 65; p[2] = 80; p[3] = 80
        p[41] = 2; p[50] = 2; p[51] = 8
        return p
    }()
    private mutating func send(_ frame: NetworkPacket) {
        counter &+= 1
        var route = OsmoFrame.bytes(sequence &- 8)
        route += OsmoFrame.bytes(sequence)
        route += [0,0,0,0,counter,1,0,0]
        route += frame.encode()
        pending.append(Self.datagram(5,session:session,seq:sequence,body:route))
        sequence &+= 8
    }
    private mutating func command(_ id: UInt8, _ body: [UInt8]) {
        let write = id == 0x81 || id == 0x82
        send(NetworkPacket(sender:2,receiver:id == 0x88 ? 0x28 : 0x48,sequence:serial,
                           flags:write ? 0x80 : 0x40,group:0,command:id,payload:body))
        serial &+= 1
    }
    private mutating func acknowledge(_ now: TimeInterval) {
        var body: [UInt8] = []
        for value in [video.cursor(at:now) ?? videoCursor, fileCursor, base] {
            let word = OsmoFrame.bytes(value)
            body += word + word + [0,0,0,0]
        }
        pending.append(Self.datagram(4,session:session,seq:0,body:body + [0,0]))
    }
    private mutating func register(_ now: TimeInterval) {
        command(0x88,[23,0,70,35,124,65,80,80,0,0,0,0,0,2])
        nextRegister = now + 1
    }

    mutating func tick(_ now: TimeInterval) -> [Data] {
        defer { pending.removeAll(keepingCapacity:true) }
        guard now >= nextStep else { return pending }
        switch phase {
        case .handshake:
            let tail: [UInt8] = [100,0,100,0,192,5,20,0,0,100,0,0,1,144,1,192,5,20,0,
                                 0,100,0,20,0,100,0,192,5,20,0,0,100,0,1,1,4,1,2]
            pending.append(Self.datagram(0,session:session,seq:0,body:OsmoFrame.bytes(base) + tail))
            nextStep = now + 0.35
        case .settling:
            acknowledge(now)
            rounds += 1
            nextStep = now + 0.4
            if rounds == 5 {
                sequence = channel &+ 8
                command(0x81,Self.info)
                phase = .register
                nextStep = now + 0.3
            }
        case .register:
            register(now)
            phase = .trigger
            nextStep = now + 0.3
        case .trigger, .streaming:
            phase = .streaming
            if now >= nextAck { acknowledge(now); nextAck = now + 0.03 }
            if now >= nextRegister { register(now) }
            if now >= nextTrigger {
                command(0x81,Self.info)
                command(0x82,[0])
                nextTrigger = now + 2
            }
            if now >= nextBeat {
                command(0x4f,[1,0,UInt8(truncatingIfNeeded:beat / 2),0,0,255,255,255,255])
                beat &+= 1
                nextBeat = now + 0.2
            }
        }
        return pending
    }

    mutating func receive(_ data: Data, at now: TimeInterval) -> [PreviewFrame] {
        guard (8...2048).contains(data.count) else { return [] }
        let b = [UInt8](data)
        func word(_ i: Int) -> UInt16 { UInt16(b[i]) | (UInt16(b[i+1]) << 8) }
        guard Int(word(0) & 0x3fff) == b.count, b.prefix(8).reduce(0,^) == 0 else { return [] }
        let type = b[6]
        if phase == .handshake {
            guard type == 0, b.count >= 10 else { return [] }
            phase = .settling
            nextStep = now + 0.4
        }
        if phase == .settling, b.count >= 10, word(8) != 0 { channel = word(8) }
        if type == 1 && b.count == 34 {
            videoCursor = word(10)
            fileCursor = word(18)
        } else if phase == .streaming {
            if type == 2, b.count > 20 {
                packets += 1
                return video.push(word(4),bytes:Array(b.dropFirst(20)),at:now)
            }
            // Respond only to device-info requests. Never echo unknown camera commands.
            if [1,3,5].contains(type), b.count > 20 {
                for p in decoder.feed(Data(b.dropFirst(20))) where p.receiver == 2 && p.group == 0 &&
                    p.flags & 0xe0 == 0x40 && p.command == 0x81 && pending.count < 8 {
                    send(NetworkPacket(sender:2,receiver:p.sender,sequence:p.sequence,flags:0xc0,
                                       group:0,command:0x81,payload:Self.info))
                }
            }
        }
        return []
    }
}
