import Foundation

// Separate from the R SDK (0xaa) remote control stream on the same BLE characteristic.
// Wire format and Action 5 Pro interoperability notes: RB14/dji-vcam, protocol-notes §3.13.
struct NetworkPacket: Equatable {
    let sender, receiver: UInt8
    let sequence: UInt16
    let flags, group, command: UInt8
    let payload: [UInt8]

    private static func checksum(_ bytes: ArraySlice<UInt8>, seed: UInt16, polynomial: UInt16) -> UInt16 {
        var crc = seed
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? polynomial : 0) }
        }
        return crc
    }
    private static func headerCRC(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        UInt8(checksum(bytes,seed:0x77,polynomial:0x8c))
    }
    private static func trailer(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        OsmoFrame.bytes(checksum(bytes,seed:0x3692,polynomial:0x8408))
    }

    func encode() -> Data {
        var bytes: [UInt8] = [0x55]
        bytes += OsmoFrame.bytes(UInt16(0x400 + 13 + payload.count))
        bytes.append(Self.headerCRC(bytes[...]))
        bytes += [sender,receiver]
        bytes += OsmoFrame.bytes(sequence)
        bytes += [flags,group,command]
        bytes += payload
        bytes += Self.trailer(bytes[...])
        return Data(bytes)
    }

    struct Decoder {
        private var buffer: [UInt8] = []
        mutating func feed(_ data: Data) -> [NetworkPacket] {
            var frames: [NetworkPacket] = []
            buffer.append(contentsOf:data)
            while buffer.count >= 4 {
                let word = Int(buffer[1]) | Int(buffer[2]) << 8
                let size = word & 1023
                guard buffer[0] == 0x55, word >> 10 == 1, size >= 13,
                      NetworkPacket.headerCRC(buffer[..<3]) == buffer[3] else {
                    buffer.removeFirst()
                    continue
                }
                guard buffer.count >= size else { break }
                let end = size - 2
                guard NetworkPacket.trailer(buffer[..<end]).elementsEqual(buffer[end..<size]) else {
                    buffer.removeFirst()
                    continue
                }
                let sequence = UInt16(buffer[6]) | UInt16(buffer[7]) << 8
                frames.append(NetworkPacket(sender:buffer[4],receiver:buffer[5],sequence:sequence,
                                            flags:buffer[8],group:buffer[9],command:buffer[10],
                                            payload:Array(buffer[11..<end])))
                buffer.removeFirst(size)
            }
            return frames
        }
    }
}

// No credentials are kept in the state machine, including while awaiting a reply.
struct CameraNetwork {
    enum Phase: Equatable {
        case idle, releasing, settlingRadio, reconnecting, discovering, subscribing, arming, settling, opening, pairing, approval, authorized, preparing, credentials, joining, accepted, leaving
        case confirmIdle, finished(String)

        var active: Bool {
            switch self {
            case .idle, .finished: return false
            default: return true
            }
        }
        // Only a confirmed join may stay open. An explicit exit still calls leave().
        var requiresForeground: Bool { active && self != .accepted && self != .leaving }

        var mayHaveSwitched: Bool {
            switch self {
            case .preparing, .credentials, .joining, .accepted, .leaving: return true
            default: return false
            }
        }
    }

    private(set) var phase: Phase = .idle
    private var sequence: UInt16
    private var pending: UInt16 = 0
    private var deadline: TimeInterval = 0
    private var heartbeat: TimeInterval = 0
    private var lastWrite: TimeInterval = 0
    private var identifier = ""
    private(set) var attempts = 0
    private(set) var replies = 0
    private var mismatchedReply = false
    private(set) var notifications = 0
    private(set) var remoteNotifications = 0
    private(set) var decoded = 0
    private var pairUntil: TimeInterval = 0
    private var result = ""
    private var macSequence: UInt16?
    private var macAttempts = 0
    private var nextRead: TimeInterval = 0
    private(set) var stationMAC: [UInt8]?
    var identityUnavailable: Bool { macAttempts >= 3 && macSequence == nil && stationMAC == nil }

    mutating func refreshIdentity(at now: TimeInterval) {
        guard phase == .accepted else { return }
        stationMAC = nil
        macSequence = nil
        macAttempts = 0
        nextRead = now + 0.3
    }

    init(seed: UInt16 = .random(in:1...UInt16.max)) { sequence = seed }

    static func validation(_ name: String, _ password: String) -> String? {
        guard (1...32).contains(name.utf8.count), !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              name.rangeOfCharacter(from:.controlCharacters) == nil else { return "Wi-Fi 名称需占 1–32 个字节" }
        guard (8...63).contains(password.utf8.count), password.rangeOfCharacter(from:.controlCharacters) == nil
        else { return "请输入 8–63 字节的家庭 Wi-Fi 密码" }
        return nil
    }

    private static func string(_ text: String) -> [UInt8] { [UInt8(text.utf8.count)] + text.utf8 }

    private mutating func request(_ target: UInt8, _ group: UInt8, _ cmd: UInt8, _ body: [UInt8],
                                  at now: TimeInterval, wait: TimeInterval? = nil) -> NetworkPacket {
        sequence &+= 1
        lastWrite = now
        if let wait { pending = sequence; deadline = now + wait }
        return NetworkPacket(sender:2, receiver:target, sequence:sequence, flags:0x40,
                             group:group, command:cmd, payload:body)
    }

    private mutating func keepAlive(_ now: TimeInterval) -> NetworkPacket {
        heartbeat = now + 2.5
        return request(0xf0,0,0x2b,[4,0],at:now)
    }

    mutating func releaseRemote(identifier: String, at now: TimeInterval) {
        guard !phase.active, identifier.utf8.count == 32 else { return }
        self.identifier = identifier
        attempts = 0
        replies = 0
        mismatchedReply = false
        result = ""
        notifications = 0
        remoteNotifications = 0
        decoded = 0
        phase = .releasing
        deadline = now + 6
    }

    mutating func released(at now: TimeInterval) {
        guard phase == .releasing else { return }
        phase = .settlingRadio
        deadline = now + 1
    }

    mutating func connected(at now: TimeInterval) {
        guard phase == .reconnecting else { return }
        phase = .discovering
        deadline = now + 8
    }

    mutating func primaryReady(subscribe: Bool, at now: TimeInterval) {
        guard phase == .discovering else { return }
        phase = subscribe ? .subscribing : .arming
        deadline = now + 5
    }

    mutating func subscribed(at now: TimeInterval) {
        guard phase == .subscribing else { return }
        phase = .arming
        deadline = now + 5
    }

    mutating func armed(at now: TimeInterval) {
        guard phase == .arming else { return }
        phase = .settling
        deadline = now + 0.2
    }

    mutating func noteNotification(first: UInt8?, frames: Int) {
        guard phase == .opening || phase == .pairing else { return }
        notifications += 1
        if first == 0xaa { remoteNotifications += 1 }
        decoded += frames
    }

    // The fresh BLE link has no continuous remote-control telemetry.
    mutating func confirmIdle(at now: TimeInterval) {
        guard phase == .confirmIdle, now < deadline else { return }
        phase = .authorized
        deadline = now + 0.2
    }

    private mutating func pair(at now: TimeInterval) -> NetworkPacket {
        attempts += 1
        phase = .pairing
        deadline = now + 2.5
        // Pairing uses the same transaction number across retries.
        pending = 0x8092
        lastWrite = now
        return NetworkPacket(sender:2, receiver:7, sequence:pending, flags:0x40, group:7, command:0x45,
                             payload:Self.string(identifier) + Self.string("osmo"))
    }

    mutating func tick(at now: TimeInterval) -> NetworkPacket? {
        guard phase.active else { return nil }
        if now >= deadline {
            switch phase {
            case .releasing: return leave("遥控连接未能释放，请重新连接相机。",at:now)
            case .settlingRadio:
                phase = .reconnecting
                deadline = now + 14
                return nil
            case .reconnecting: return leave("配网蓝牙连接超时，请保持相机开机并靠近手机。",at:now)
            case .discovering: return leave("未能打开配网通知通道。",at:now)
            case .confirmIdle: return leave("等待确认相机空闲超时，已取消。",at:now)
            case .subscribing: return leave("相机未确认蓝牙通知订阅，请重新连接相机。",at:now)
            case .arming: return leave("相机未确认配网通道初始化，请重新连接相机。",at:now)
            case .settling:
                phase = .opening
                deadline = now + 0.15
                return keepAlive(now)
            case .opening:
                pairUntil = now + 8
                return pair(at:now)
            case .pairing:
                if attempts < 3 && now < pairUntil { return pair(at:now) }
                let why = mismatchedReply ? "握手回复格式或序号不匹配" :
                    (replies == 0 ? "未收到有效配网数据" : "收到蓝牙数据，但没有配对应答")
                let detail: String
                if notifications == 0 { detail = "配网期间没有收到蓝牙通知" }
                else if decoded == 0 { detail = "收到蓝牙通知，未解析出配网数据" }
                else { detail = why }
                return leave(detail + "。尚未发送 Wi-Fi 密码。",at:now)
            case .authorized:
                phase = .preparing
                return request(8,2,0xe1,[0x1a],at:now,wait:10)
            case .leaving:
                phase = .finished(result + " 请在机身确认已恢复普通录像。")
                return nil
            case .approval: return leave("机身确认超时。",at:now)
            case .credentials: return leave("长时间没有输入，已取消配网。",at:now)
            case .joining: return leave("相机未确认联网，请检查密码和 Wi-Fi 频段。",at:now)
            case .preparing: return leave("相机未确认进入直播准备模式。",at:now)
            default: break
            }
        }
        switch phase {
        case .releasing, .settlingRadio, .reconnecting, .discovering, .subscribing, .arming, .settling, .opening, .pairing: return nil
        default: break
        }
        // Do not share the state-changing command's sequence or deadline with a read.
        if phase == .accepted, stationMAC == nil, now >= nextRead, now - lastWrite > 0.15 {
            if macAttempts < 3 {
                let query = request(7,7,0x0c,[],at:now)
                macAttempts += 1
                macSequence = query.sequence
                nextRead = now + 2
                return query
            }
            macSequence = nil
        }
        if now >= heartbeat && now - lastWrite > 0.15 && phase != .leaving { return keepAlive(now) }
        return nil
    }

    mutating func join(name: String, password: String, at now: TimeInterval) -> NetworkPacket? {
        guard phase == .credentials, Self.validation(name,password) == nil else { return nil }
        phase = .joining
        return request(7,7,0x47,Self.string(name) + Self.string(password),at:now,wait:40)
    }

    mutating func leave(_ reason: String, at now: TimeInterval) -> NetworkPacket? {
        guard phase.active, phase != .leaving else { return nil }
        stationMAC = nil
        macSequence = nil
        guard phase.mayHaveSwitched else { phase = .finished(reason); return nil }
        phase = .leaving
        result = reason
        return request(8,2,0xe1,[1],at:now,wait:6)
    }

    mutating func interrupted(_ reason: String) {
        stationMAC = nil
        macSequence = nil
        if phase.active { phase = .finished(reason) }
    }

    mutating func receive(_ packet: NetworkPacket, at now: TimeInterval) -> NetworkPacket? {
        guard phase.active, packet.receiver == 2 else { return nil }
        let body = packet.payload
        let response = [UInt8(0x80), 0xa0, 0xc0].contains(packet.flags)
        if phase == .pairing {
            replies += 1
            if packet.sender == 7, packet.group == 7, packet.command == 0x45,
               !response || packet.sequence != pending { mismatchedReply = true }
        }
        if packet.flags == 0x40, packet.sender == 7, packet.group == 7, packet.command == 0x46,
           phase == .approval || phase == .pairing {
            guard body == [1] else { return leave("相机未同意配网。",at:now) }
            phase = .confirmIdle
            deadline = now + 45
            lastWrite = now
            return NetworkPacket(sender:2,receiver:7,sequence:packet.sequence,flags:0xc0,
                                 group:7,command:0x46,payload:[1])
        }
        if phase == .accepted, packet.flags == 0xc0, packet.sender == 7, packet.group == 7,
           packet.command == 0x0c, packet.sequence == macSequence {
            guard body.count == 7, body[0] == 0, body[1] & 1 == 0,
                  body.dropFirst().contains(where:{ $0 != 0 }) else { return nil }
            stationMAC = Array(body.dropFirst())
            macSequence = nil
            return nil
        }
        guard packet.sequence == pending, packet.flags == 0xc0 || (phase == .pairing && response) else { return nil }
        switch (phase, packet.sender, packet.group, packet.command) {
        case (.pairing,7,7,0x45):
            if body.starts(with:[0,1]) { phase = .confirmIdle; deadline = now + 45 }
            else if body.starts(with:[0,2]) { phase = .approval; deadline = now + 35 }
            else { return leave("相机拒绝配网握手。",at:now) }
        case (.preparing,8,2,0xe1):
            guard body.first == 0 else { phase = .finished("无法切换模式，请确认相机空闲。"); return nil }
            phase = .credentials
            deadline = now + 180
        case (.joining,7,7,0x47):
            guard body == [0,0] else { return leave("相机未能加入网络，请核对名称、密码及频段。",at:now) }
            phase = .accepted
            refreshIdentity(at:now)
            deadline = .infinity
        case (.leaving,8,2,0xe1):
            phase = .finished(result + (body.first == 0 ? " 已恢复普通录像模式。" : " 请检查机身模式。"))
        default: break
        }
        return nil
    }
}


enum CameraReachability: Equatable {
    case checking, waiting, reachable(String), unconfirmed, offline(Int), unsupported, unavailable, invalidAddress

    // The override is for this panel only. Never replace the saved sync target.
    static func temporaryServer(_ input: String) -> String? {
        let address = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if localIP(address) { return "http://\(address):8787" }
        let candidate = address.contains("://") ? address : "http://" + address
        guard let value = SyncAddress.normalized(candidate),
              let parts = URLComponents(string:value), let host = parts.host, localIP(host),
              parts.path.isEmpty, parts.port != nil || candidate == address else { return nil }
        return value
    }

    var networkAdvice: String? {
        guard case .offline(let code) = self else { return nil }
        let detail: String
        switch URLError.Code(rawValue:code) {
        case .timedOut: detail = "连接超时。请确认手机可以访问下方地址，或切换到家庭内网地址。"
        case .cannotConnectToHost: detail = "连不上服务器。请检查地址、端口和 VPN 连接。"
        case .cannotFindHost, .dnsLookupFailed: detail = "无法解析服务器名称，请检查地址。"
        case .notConnectedToInternet: detail = "网络不可用。请检查 Wi-Fi、VPN 和途影的本地网络权限。"
        case .appTransportSecurityRequiresSecureConnection: detail = "系统阻止了此连接，请核对服务器协议和地址。"
        case .secureConnectionFailed, .serverCertificateUntrusted: detail = "安全连接失败，请核对服务器证书。"
        case .networkConnectionLost: detail = "网络连接中断，请在网络恢复后重新检测。"
        default: detail = "手机未能访问检测接口，请检查服务器地址或 VPN。"
        }
        return detail + "（\(code)）"
    }

    static func localIP(_ text: String) -> Bool {
        let parts = text.split(separator:".",omittingEmptySubsequences:false)
        let values = parts.compactMap { UInt8($0) }
        guard parts.count == 4, values.count == 4, values.map({ String($0) }).joined(separator:".") == text else { return false }
        return values[0] == 10 || (values[0] == 172 && (16...31).contains(values[1]))
            || (values[0] == 192 && values[1] == 168)
    }

    static func decode(_ data: Data, status: Int, nonce: String) -> Self {
        struct Reply: Decodable {
            var nonce: String
            var state: String
            var ip: String?
        }
        if status == 404 || status == 405 { return .unsupported }
        guard status == 200, data.count < 1024,
              let result = try? JSONDecoder().decode(Reply.self,from:data),
              result.nonce == nonce else { return .unavailable }
        switch result.state {
        case "reachable":
            guard let ip = result.ip, localIP(ip) else { return .unavailable }
            return .reachable(ip)
        case "waiting": return .waiting
        case "unconfirmed": return .unconfirmed
        case "bad_hint": return .invalidAddress
        default: return .unavailable
        }
    }
}

struct HomeNetworkLogin: Codable, Equatable, Sendable {
    let name: String
    let password: String

    var valid: Bool { CameraNetwork.validation(name, password) == nil }
}

// Only the foreground form owns secrets. The camera session, diagnostics and
// reachability request never need access to the remembered item.
struct HomeNetworkForm {
    private(set) var saved: HomeNetworkLogin?
    private var pending: HomeNetworkLogin?
    var name = "" {
        didSet {
            if !name.utf8.elementsEqual(oldValue.utf8) { password = "" }
        }
    }
    var password = ""
    var remember = false

    mutating func open(_ login: HomeNetworkLogin?) {
        self = HomeNetworkForm()
        if let login, login.valid { saved = login }
    }

    mutating func edit() {
        let previous = saved?.name ?? ""
        self = HomeNetworkForm()
        name = previous
    }

    mutating func submit() -> HomeNetworkLogin? {
        let login = saved ?? HomeNetworkLogin(name:name, password:password)
        guard login.valid else { return nil }
        let shouldSave = saved == nil && remember
        self = HomeNetworkForm()
        if shouldSave { pending = login }
        return login
    }

    mutating func transition(to phase: CameraNetwork.Phase) -> HomeNetworkLogin? {
        if phase == .joining { return nil }
        let login = phase == .accepted ? pending : nil
        self = HomeNetworkForm()
        return login
    }
}
