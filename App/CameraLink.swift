import CoreBluetooth
import SwiftUI

@MainActor
final class CameraLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable { let id: UUID; let name: String }
    @Published var devices: [Device] = []
    @Published var status = "请打开相机并开启蓝牙。"
    @Published var ready = false
    @Published var recording = false
    @Published private(set) var movie = MovieClock()
    @Published private(set) var pairing: UInt16?
    @Published private(set) var needsSettings = false
    @Published private(set) var powerOff = false
    let slot: CameraSlot
    @Published private(set) var bound: String?
    @Published var nickname: String {
        didSet { UserDefaults.standard.set(nickname, forKey:slot.key("name")) }
    }
    var title: String {
        let name = nickname.trimmingCharacters(in:.whitespacesAndNewlines)
        return slot.rawValue + " · " + (name.isEmpty ? "Action 5 Pro" : String(name.prefix(12)))
    }
    var reservedID: UUID? { peer?.identifier ?? bound.flatMap { UUID(uuidString:$0) } }

    init(slot: CameraSlot) {
        self.slot = slot
        let defaults = UserDefaults.standard
        bound = defaults.string(forKey:slot.key("bound"))
        nickname = defaults.string(forKey:slot.key("name")) ?? ""
        autoConnect = defaults.object(forKey:slot.key("auto")) as? Bool ?? true
        pushOnRecord = defaults.object(forKey:slot.key("push")) as? Bool ?? true
        consent = defaults.string(forKey:slot.key("preflight"))
        super.init()
    }
    private weak var owner: Recorder?
    @Published private(set) var reading: CameraReadout?
    @Published private(set) var pending: CameraCommand?
    @Published private(set) var connecting = false
    @Published var autoConnect: Bool {
        didSet { UserDefaults.standard.set(autoConnect,forKey:slot.key("auto")) }
    }
    @Published var pushOnRecord: Bool {
        didSet {
            UserDefaults.standard.set(pushOnRecord,forKey:slot.key("push"))
            if !pushOnRecord && consent != nil && consent == bound { setPreflight(false) }
            if owner?.linked == true && (owner?.trip != nil || !pushOnRecord) { toggleSessionGPS(pushOnRecord) }
        }
    }
    @Published private var consent: String?
    var preflight: Bool { CameraGPS.preflight(enabled:pushOnRecord, bound:bound, consent:consent) }
    private(set) var sessionOptOut = false

    func setPreflight(_ enabled: Bool) {
        consent = enabled && pushOnRecord ? bound : nil
        UserDefaults.standard.set(consent, forKey:slot.key("preflight"))
        if preflight {
            sessionOptOut = false
            if owner?.standby != nil || (owner?.linked == true && owner?.active == true) { shareGPS(true) }
            else { owner?.prepareCameraGPS(self) }
        } else if owner?.standby != nil {
            owner?.cameraUnavailable(self)
        } else if owner?.active == true && owner?.session.started.contains(slot) == false && gpsSharing {
            shareGPS(false)
        }
    }

    func toggleSessionGPS(_ enabled: Bool) {
        sessionOptOut = !enabled
        shareGPS(enabled)
    }

    private var autoTarget: UUID?
    private var lastReading = Date.distantPast
    private var receipt: UInt8?
    private var waitingSequence: UInt16?
    private var sawIdle = false
    private(set) var session = UUID()
    private var currentStatus: Bool { ready && Date().timeIntervalSince(lastReading) < 3 }
    var fresh: Bool { !networkPhase.active && currentStatus }
    var canSwitch: Bool { !networkPhase.active && ready && !recording && pending == nil && reading?.idle == true }

    func reconnectBound(_ recorder: Recorder, explicit: Bool = false) {
        guard autoConnect || explicit, !ready, peer == nil, !scanning,
              let bound, let id = UUID(uuidString:bound) else { return }
        autoTarget = id
        connecting = true
        status = "正在连接已绑定相机…"
        scan(recorder)
    }

    func issue(_ action: CameraCommand) async -> String? {
        guard pending == nil else { return "相机正在处理上一条指令" }
        guard fresh, verified, let peer, let writer, peer.state == .connected, let reading else {
            return "尚未收到相机最新状态"
        }
        guard action.allowed(reading,recording:recording) else {
            return reading.warning ?? "请检查拍摄模式和相机状态"
        }
        let mode: CBCharacteristicWriteType = writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let current = session
        let sequence = seq &+ 1
        let data = action.frame(identity: identity,sequence:sequence).encode()
        guard data.count <= peer.maximumWriteValueLength(for:mode),
              (mode == .withoutResponse ? peer.canSendWriteWithoutResponse : pendingWrites == 0)
        else { return "蓝牙繁忙，请稍后重试" }
        seq = sequence
        pending = action
        waitingSequence = sequence
        receipt = nil
        if mode == .withResponse { pendingWrites += 1 }
        peer.writeValue(data,for:writer,type:mode)
        defer {
            pending = nil
            waitingSequence = nil
            receipt = nil
        }
        let deadline = Date().addingTimeInterval(8)
        repeat {
            guard current == session && ready else { return "相机断连，请检查机身状态" }
            if let receipt, receipt != 0 { return "相机未接受指令（\(receipt)），请检查拍摄模式" }
            if let updated = self.reading, fresh, action.confirmed(updated,recording:recording) { return nil }
            if action == .photo && receipt == 0 { return nil }
            do { try await Task.sleep(for:.milliseconds(100)) } catch { break }
        } while Date() < deadline
        return "未确认相机状态，请查看机身，未自动重发"
    }

    private var manager: CBCentralManager?
    private var peer: CBPeripheral?
    private var nearby: [UUID:CBPeripheral] = [:]
    private var writer: CBCharacteristic?
    private var decoder = OsmoDecoder()
    private var detector = RecordingDetector()
    private var watchdog: Task<Void,Never>?
    private var reconnect: Task<Void,Never>?
    private var verified = false
    private var lost = false
    @Published private(set) var scanning = false
    private var seq: UInt16 = 1
    // Sharing is opt-in for the current connection, including automatic reconnects.
    @Published private(set) var gpsSharing = false
    @Published private(set) var gpsStatus = ""
    @Published private(set) var gpsCount = 0
    @Published private(set) var gpsReplies = 0
    @Published private(set) var gpsConfirmed = false
    @Published private(set) var gpsError: UInt8?
    private var receipts = GPSReceipts()
    private var stream = CameraGPS()
    private var sending: Task<Void,Never>?
    private var submitted = 0
    private var pendingWrites = 0
    private var lastDisplay = Date.distantPast

    func shareGPS(_ enabled: Bool) {
        gpsSharing = enabled
        gpsError = nil
        refreshGPS()
    }

    func suspendGPS() {
        sending?.cancel()
        sending = nil
        stream.stop()
        receipts = GPSReceipts()
        gpsConfirmed = false
        gpsCount = submitted
        if gpsSharing { gpsStatus = "定位已暂停" }
    }

    func refreshGPS() {
        suspendGPS()
        guard gpsSharing else { gpsStatus = ""; return }
        guard ready, verified else { gpsStatus = "等待相机重连"; return }
        guard let owner, owner.linked else { gpsStatus = "待命后开始推送"; return }
        guard !owner.requesting, !owner.denied, owner.active || owner.standby != nil else {
            gpsStatus = "定位未开启或已暂停"
            return
        }
        if let code = gpsError { gpsStatus = "相机拒绝 GPS · 返回码 \(code)"; return }
        submitted = 0
        gpsCount = 0
        gpsReplies = 0
        stream.start(at: Date())
        gpsStatus = "等待有效定位"
        sending = Task { [weak self] in
            while !Task.isCancelled {
                self?.pushGPS()
                // Never replay missed ticks after the phone resumes.
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }

    func observe(_ fix: Fix, verticalAccuracy: Double, speedAccuracy: Double, now: Date) {
        guard sending != nil else { return }
        stream.offer(fix, verticalAccuracy: verticalAccuracy, speedAccuracy: speedAccuracy, now: now)
    }

    private func pushGPS() {
        guard !networkPhase.active else { return }
        guard gpsSharing, ready, verified, let peer, let writer, peer.state == .connected,
              let owner, owner.linked, !owner.denied, !owner.requesting,
              owner.standby != nil || owner.active else { return }
        let now = Date()
        var status = ""
        var confirmed = false
        defer {
            if gpsStatus != status || now.timeIntervalSince(lastDisplay) >= 1 {
                lastDisplay = now
                gpsStatus = status
                gpsCount = submitted
                gpsConfirmed = confirmed
                gpsReplies = receipts.count
            }
        }
        let ask = receipts.shouldRequest(at: now)
        guard let packet = stream.packet(at: now, sequence: seq &+ 1, requestReply: ask) else {
            status = "等待新定位 · 精度需在 30 米内"
            return
        }
        let mode: CBCharacteristicWriteType = writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        guard packet.count <= peer.maximumWriteValueLength(for: mode) else {
            status = "蓝牙单包长度不足，GPX 记录不受影响"
            return
        }
        guard mode == .withoutResponse ? peer.canSendWriteWithoutResponse : pendingWrites == 0 else {
            status = "蓝牙繁忙，跳过本次推送"
            return
        }
        seq &+= 1
        if mode == .withResponse { pendingWrites += 1 }
        peer.writeValue(packet, for: writer, type: mode)
        receipts.sent(seq, at: now, requestedReply: ask)
        submitted += 1
        confirmed = receipts.confirmed(at: now)
        status = confirmed ? "GPS 已获相机应答" : "GPS 已提交 · 未确认"
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === peer else { return }
        if characteristic === networkReader {
            guard networkPhase == .arming else { return }
            guard error == nil else {
                networkInterrupted("相机未接受配网通道初始化。请确认机身空闲并重新连接。")
                return
            }
            finishArming("初始化已确认")
            return
        }
        guard characteristic === writer else { return }
        pendingWrites = max(0, pendingWrites - 1)
        if error != nil && networkPhase.active {
            networkInterrupted("蓝牙写入失败，请检查相机模式后重试。")
            return
        }
        if error != nil && gpsSharing && ready && gpsError == nil {
            gpsConfirmed = false
            gpsStatus = "蓝牙写入失败，正在重试"
        }
    }

    private let service = CBUUID(string: "FFF0")
    private let notify = CBUUID(string: "FFF4")
    private let write = CBUUID(string: "FFF5")
    private let identity: [UInt8] = {
        let store = UserDefaults.standard
        if let value = store.data(forKey:"osmo.client"), value.count == 10 { return Array(value) }
        var value = (0..<10).map { _ in UInt8.random(in: 0...255) }
        value[4] = (value[4] & 0xfc) | 2
        store.set(Data(value), forKey:"osmo.client")
        return value
    }()

    func scan(_ recorder: Recorder) {
        owner = recorder
        guard !ready, peer == nil else { return }
        scanning = true
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        else if let manager { centralManagerDidUpdateState(manager) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        needsSettings = central.state == .unauthorized
        powerOff = central.state == .poweredOff
        guard central.state == .poweredOn else {
            status = central.state == .unauthorized ? "请在系统设置中允许蓝牙" : "请开启蓝牙"
            connecting = false
            if peer != nil { disconnected() }
            return
        }
        if lost, let peer { connect(peer); return }
        guard scanning else { return }
        nearby = [:]
        devices = []
        if let bound, let id = UUID(uuidString: bound), let old = central.retrievePeripherals(withIdentifiers:[id]).first {
            if id == autoTarget {
                scanning = false
                autoTarget = nil
                connect(old)
                return
            }
            add(old, name:old.name ?? "已绑定的 Action 5 Pro")
        }
        status = "正在寻找附近的 Action 5 Pro…"
        central.scanForPeripherals(withServices:nil)
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(20)) } catch { return }
            guard let self, self.scanning else { return }
            self.manager?.stopScan()
            self.scanning = false
            self.connecting = false
            self.autoTarget = nil
            self.status = "搜索已结束，可重新搜索"
        }
    }

    private func add(_ device: CBPeripheral, name: String) {
        guard nearby[device.identifier] == nil, owner?.reserved(device.identifier, except:self) == false,
              bound == nil || bound == device.identifier.uuidString else { return }
        nearby[device.identifier] = device
        devices.append(Device(id:device.identifier,name:name))
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData ad: [String:Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        if let autoTarget {
            guard peripheral.identifier == autoTarget else { return }
            self.autoTarget = nil
            central.stopScan()
            scanning = false
            connect(peripheral)
            return
        }
        let bytes = Array(ad[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data())
        let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard (bytes.count>=5 && bytes[0]==0xaa && bytes[1]==8 && bytes[4]==0xfa)
                || (services.contains(service) && (name.contains("Osmo") || name.contains("DJI"))) else { return }
        add(peripheral,name:name.isEmpty ? "DJI 相机" : name)
    }

    func select(_ id: UUID) {
        guard peer == nil, let device = nearby[id] else { return }
        manager?.stopScan()
        scanning = false
        connect(device)
    }

    private func connect(_ device: CBPeripheral) {
        guard manager?.state == .poweredOn else { return }
        guard owner?.reserved(device.identifier, except:self) == false else {
            close("这台相机已绑定其他机位")
            return
        }
        reconnect?.cancel()
        status = lost ? "蓝牙断连，正在重连…" : "正在连接相机…"
        connecting = true
        peer = device
        device.delegate = self
        manager?.connect(device)
        timeout(16)
    }

    private func timeout(_ seconds: Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard let self, let peer = self.peer else { return }
            if self.ready || self.lost {
                self.manager?.cancelPeripheralConnection(peer)
                self.disconnected()
            } else { self.close("相机没有响应，请检查相机配对提示后重试") }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === peer else { return }
        guard !resumeAfterRelease else { return }
        if networkPhase.active {
            guard isSetupLink, networkPhase == .reconnecting else { return }
            network.connected(at:uptime)
            applyNetwork(nil)
        }
        peripheral.discoverServices([service])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === peer else { return }
        guard !resumeAfterRelease, !networkPhase.active || networkPhase == .discovering else { return }
        guard let s = peripheral.services?.first(where:{$0.uuid == service}) else { connectionFailed("未发现 DJI 服务"); return }
        peripheral.discoverCharacteristics([notify,write],for:s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === peer else { return }
        guard !resumeAfterRelease, !networkPhase.active || networkPhase == .discovering else { return }
        writer = service.characteristics?.first(where:{$0.uuid == write})
        guard writer != nil, let reader = service.characteristics?.first(where:{$0.uuid == notify}) else {
            connectionFailed("相机未提供状态通道"); return
        }
        networkReader = reader
        peripheral.setNotifyValue(true,for:reader)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard peripheral === peer else { return }
        if c === writer {
            guard networkPhase == .subscribing else { return }
            // FFF5 notifications are optional. FFF4 stays subscribed for remote control.
            network.subscribed(at:uptime)
            applyNetwork(nil)
            armNetworkChannel()
            return
        }
        guard c === networkReader else { return }
        guard c.isNotifying else { connectionFailed("无法订阅相机状态"); return }
        if networkPhase.active {
            guard isSetupLink, networkPhase == .discovering, let writer else { return }
            let subscribe = !writer.isNotifying && (writer.properties.contains(.notify) || writer.properties.contains(.indicate))
            network.primaryReady(subscribe:subscribe,at:uptime)
            applyNetwork(nil)
            if subscribe { peripheral.setNotifyValue(true,for:writer) }
            else { armNetworkChannel() }
            return
        }
        let known = bound == peripheral.identifier.uuidString
        let code = UInt16.random(in:1000...9999)
        pairing = known ? nil : code
        status = known ? "正在验证已绑定相机…" : "请在机身上核对确认码并同意连接"
        var body = Array(identity.prefix(4))
        body += [6]
        body += identity.suffix(6)
        body += [UInt8](repeating:0,count:15)
        body.append(known ? 0 : 1)
        body += OsmoFrame.bytes(code)
        body += [0,0,0,0]
        timeout(35)
        send(0,25,2,body)
    }

    private func send(_ group: UInt8,_ command: UInt8,_ type: UInt8,_ body: [UInt8], ack: UInt16? = nil) {
        guard let peer, let writer else { return }
        seq &+= 1
        let packet = OsmoFrame(group:group,command:command,type:type,sequence:ack ?? seq,body:body).encode()
        let mode: CBCharacteristicWriteType = writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        guard packet.count <= peer.maximumWriteValueLength(for:mode) else { close("蓝牙数据长度不足，请重新连接相机"); return }
        if mode == .withResponse { pendingWrites += 1 }
        peer.writeValue(packet,for:writer,type:mode)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard peripheral === peer, c === networkReader || c === writer, error == nil, let data = c.value else { return }
        if networkPhase.active {
            let frames = c === networkReader ? networkDecoder.feed(data) : writerDecoder.feed(data)
            network.noteNotification(first:data.first,frames:frames.count)
            for frame in frames {
                let response = network.receive(frame,at:uptime)
                applyNetwork(response)
            }
            // Observe unsolicited shooting status, but never start R-SDK on the setup link.
            if networkPhase.active, c === networkReader {
                for frame in decoder.feed(data) where frame.group == 29 && frame.command == 2 && !frame.reply && frame.body.count >= 7 {
                    if CameraReadout(frame.body)?.shooting == true {
                        networkInterrupted("检测到机身拍摄，已取消配网。")
                        break
                    }
                }
            }
            // Core Bluetooth may deliver this while the app timer is suspended.
            if networkPhase == .accepted { serviceNetwork() }
            return
        }
        guard !resumeAfterRelease, c === networkReader else { return }
        for frame in decoder.feed(data) {
            if frame.group == 0 && frame.command == 25 {
                if frame.reply {
                    if frame.body.count>=5 && frame.body[4] != 0 { close("相机未接受连接"); return }
                    continue
                }
                guard frame.action5Allowed else { close("配对被拒绝或机型不匹配，请在相机端确认"); return }
                pairing = nil
                verified = true
                status = "正在读取相机状态…"
                send(0,25,32,Array(identity.prefix(4))+[0,0,0,0,0],ack:frame.sequence)
                send(29,5,0,[3,20,0,0,0,0])
                continue
            }
            if frame.reply, frame.group == 29, frame.sequence == waitingSequence,
               let pending, frame.command == pending.frame(identity:identity,sequence:frame.sequence).command {
                receipt = frame.body.first
                continue
            }
            if verified, frame.group == 0, frame.command == 0x17, frame.reply {
                if gpsSharing, let code = receipts.receive(frame, at: Date()), code != 0 {
                    gpsError = code
                    refreshGPS()
                }
                continue
            }
            guard verified, frame.group == 29, frame.command == 2, !frame.reply, frame.body.count>=7 else { continue }
            guard let value = CameraReadout(frame.body) else { continue }
            timeout(12)
            let now = Date()
            lastReading = now
            if value != reading { reading = value }
            if value.idle { sawIdle = true }
            if !ready {
                connecting = false
                bound = peripheral.identifier.uuidString
                UserDefaults.standard.set(bound, forKey:slot.key("bound"))
                ready = true
                let firstConnection = !lost
                if lost { owner?.cameraEvent(CameraEvent(kind:.restored,date:Date(),slot:slot)) }
                lost = false
                status = "Action 5 Pro 已连接"
                gpsError = nil
                refreshGPS()
                if firstConnection && value.idle { owner?.prepareCameraGPS(self) }
            }
            let event = detector.update(frame.body,now:now)
            if detector.recording && value.shooting && value.mode != .photo {
                var next = movie
                next.observe(seconds:value.elapsed,at:now)
                if next != movie { movie = next }
            }
            if let event = event?.tagged(slot) {
                if event.kind == .stop { movie.stop(seconds:event.elapsed) }
                recording = detector.recording
                status = recording ? "录像中" : "已停录"
                if event.kind == .start {
                    if sawIdle { owner?.physicalStart(event) }
                } else { owner?.cameraEvent(event) }
                if event.kind == .start { sawIdle = false }
            }
        }
    }

    private func connectionFailed(_ message: String) {
        if networkPhase.active { networkInterrupted(message) }
        else { close(message) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === peer else { return }
        if networkPhase == .releasing && isSetupLink {
            network.released(at:uptime)
            applyNetwork(nil)
        } else if resumeAfterRelease {
            resumeRemote(peripheral)
        } else if networkPhase.active {
            networkInterrupted("配网蓝牙连接已断开，请检查机身状态。")
        } else { disconnected() }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === peer else { return }
        if resumeAfterRelease { resumeRemote(peripheral) }
        else if networkPhase.active { networkInterrupted("无法重连所选相机进行配网。") }
        else { disconnected() }
    }

    private func disconnected() {
        guard let peer else { return }
        setupPeer = nil
        resumeAfterRelease = false
        networkInterrupted("相机蓝牙已断开，家庭网络连接可能已结束。")
        watchdog?.cancel()
        session = UUID()
        reading = nil
        sawIdle = false
        pairing = nil
        movie.lost()
        let hadConnection = ready
        ready = false
        if hadConnection { owner?.cameraEvent(CameraEvent(kind:.lost,date:Date(),slot:slot)) }
        verified = false
        networkReader = nil
        writer = nil
        decoder = OsmoDecoder()
        pendingWrites = 0
        refreshGPS()
        detector.disconnected()
        guard owner?.linked == true else { close("已断开，请重新连接"); return }
        connecting = true
        lost = true
        status = "蓝牙断连，正在重连…"
        reconnect?.cancel()
        reconnect = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            self?.connect(peer)
        }
    }

    func close(_ text: String = "已断开") {
        setupPeer = nil
        resumeAfterRelease = false
        networkInterrupted("连接已关闭，请检查相机模式。")
        if ready && owner?.linked == true && owner?.blocked == false {
            owner?.cameraEvent(CameraEvent(kind:.lost,date:Date(),slot:slot))
        }
        watchdog?.cancel()
        reconnect?.cancel()
        manager?.stopScan()
        scanning = false
        session = UUID()
        reading = nil
        sawIdle = false
        autoTarget = nil
        connecting = false
        devices = []
        nearby = [:]
        if let old = peer {
            peer = nil
            if manager?.state == .poweredOn { manager?.cancelPeripheralConnection(old) }
        }
        ready = false
        recording = false
        pairing = nil
        movie = MovieClock()
        verified = false
        lost = false
        networkReader = nil
        writer = nil
        detector = RecordingDetector()
        decoder = OsmoDecoder()
        pendingWrites = 0
        submitted = 0
        sessionOptOut = false
        shareGPS(false)
        status = text
        owner?.cameraUnavailable(self)
    }

    // Home Wi-Fi uses the same verified peripheral, never a second scan by name.
    @Published private(set) var networkPhase: CameraNetwork.Phase = .idle
    private var network = CameraNetwork()
    private var setupPeer: UUID?
    private var resumeAfterRelease = false
    private var isSetupLink: Bool {
        guard let setupPeer, let peer else { return false }
        return peer.identifier == setupPeer && setupPeer.uuidString == bound
    }
    private var networkReader: CBCharacteristic?
    private var networkDecoder = NetworkPacket.Decoder()
    private var writerDecoder = NetworkPacket.Decoder()
    @Published private(set) var networkDiagnostics = ""
    private var networkTimer: Task<Void,Never>?
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var setupBluetoothConnected: Bool {
        networkPhase.active && networkPhase != .releasing && isSetupLink && peer?.state == .connected
    }

    var networkBlocker: String? {
        if resumeAfterRelease || connecting { return "正在恢复蓝牙遥控，请稍候" }
        guard let owner, verified, ready, let peer, peer.state == .connected,
              peer.identifier.uuidString == bound else { return "请先连接已绑定的 Action 5 Pro" }
        if owner.trip != nil { return "请先结束手机行程" }
        if owner.standby != nil || gpsSharing { return "请先在机位详情底部退出待命" }
        if owner.requesting || owner.busy || owner.blocked || pending != nil { return "请先完成当前操作" }
        if owner.filming || owner.uncertain || reading?.shooting == true { return "请先确认所有机位已停录" }
        if !currentStatus { return "正在等待相机更新状态" }
        if reading?.mode != .video || reading?.state != 1 { return "请先切换到普通录像模式，并关闭预录" }
        return nil
    }

    private func armNetworkChannel() {
        guard networkPhase == .arming else { return }
        guard let peer, let reader = networkReader, reader.isNotifying else {
            networkInterrupted("相机状态通道已断开，请重新连接。")
            return
        }
        let setup = Data([0x01,0x00])
        if reader.properties.contains(.write) {
            peer.writeValue(setup,for:reader,type:.withResponse)
        } else if reader.properties.contains(.writeWithoutResponse) {
            guard peer.canSendWriteWithoutResponse else {
                networkInterrupted("初始化时蓝牙繁忙，请稍后重试。")
                return
            }
            peer.writeValue(setup,for:reader,type:.withoutResponse)
            finishArming("初始化已提交")
        } else {
            finishArming("状态通道只读")
        }
    }

    private func finishArming(_ note: String) {
        let channels = writer?.isNotifying == true ? "双通道" : "单通道"
        networkDiagnostics = channels + " · " + note
        network.armed(at:uptime)
        applyNetwork(nil)
    }

    func beginNetwork() {
        guard !networkPhase.active, !resumeAfterRelease, networkBlocker == nil else { return }
        let key = "osmo.network.client"
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey:key) ?? UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        defaults.set(id,forKey:key)
        guard let peer, let manager, manager.state == .poweredOn,
              UIApplication.shared.applicationState == .active else { return }
        networkDecoder = NetworkPacket.Decoder()
        writerDecoder = NetworkPacket.Decoder()
        networkDiagnostics = ""
        network.releaseRemote(identifier:id,at:uptime)
        guard network.phase == .releasing else { return }
        setupPeer = peer.identifier
        watchdog?.cancel()
        reconnect?.cancel()
        clearTransport()
        status = "正在切换配网连接…"
        applyNetwork(nil)
        manager.cancelPeripheralConnection(peer)
        networkTimer = Task { [weak self] in
            while !Task.isCancelled {
                let delay = self?.networkPhase == .accepted ? 500 : 150
                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled, self.networkPhase.active else { return }
                self.serviceNetwork()
            }
        }
    }

    func networkSceneChanged(background: Bool) {
        if background && networkPhase.requiresForeground {
            endNetwork("相机尚未确认联网，切至后台已取消配网。请在前台重新连接。")
        } else if networkPhase == .accepted {
            serviceNetwork()
        }
    }

    private func serviceNetwork() {
        guard networkPhase.active else { return }
        if networkPhase != .leaving && !canContinueSetup {
            endNetwork("相机或行程状态已改变，已取消配网。")
            return
        }
        // Wait for a writable link before consuming the next heartbeat or identity read.
        if networkPhase == .accepted {
            guard setupBluetoothConnected, let peer, let writer, pendingWrites == 0 else { return }
            if writer.properties.contains(.writeWithoutResponse) && !peer.canSendWriteWithoutResponse { return }
        }
        let next = network.tick(at:uptime)
        applyNetwork(next)
    }

    private var canContinueSetup: Bool {
        guard let owner, isSetupLink, manager?.state == .poweredOn else { return false }
        return !owner.busy && !owner.requesting && !owner.blocked && !owner.filming &&
            !owner.uncertain && owner.trip == nil && owner.standby == nil && pending == nil
    }

    func confirmCameraIdle() {
        guard canContinueSetup, UIApplication.shared.applicationState == .active else { return }
        network.confirmIdle(at:uptime)
        applyNetwork(nil)
    }

    private func clearTransport() {
        session = UUID()
        ready = false
        verified = false
        connecting = true
        reading = nil
        lastReading = .distantPast
        sawIdle = false
        pairing = nil
        writer = nil
        networkReader = nil
        pendingWrites = 0
        decoder = OsmoDecoder()
        detector = RecordingDetector()
    }

    private func restoreRemote() {
        guard isSetupLink, let peer, let manager, manager.state == .poweredOn else { return }
        clearTransport()
        status = "正在恢复相机遥控…"
        resumeAfterRelease = true
        if peer.state == .disconnected { resumeRemote(peer) }
        else {
            timeout(10)
            if peer.state != .disconnecting { manager.cancelPeripheralConnection(peer) }
        }
    }

    private func resumeRemote(_ device: CBPeripheral) {
        guard resumeAfterRelease, isSetupLink, device === peer else { return }
        resumeAfterRelease = false
        setupPeer = nil
        connect(device)
    }

    func joinNetwork(name: String, password: String) {
        guard networkPhase == .credentials, canContinueSetup, pending == nil, !recording,
              owner?.trip == nil, owner?.standby == nil,
              UIApplication.shared.applicationState == .active else {
            endNetwork("当前状态已改变，请重新配网。")
            return
        }
        let packet = network.join(name:name,password:password,at:uptime)
        applyNetwork(packet)
    }

    func endNetwork(_ reason: String = "配网已结束。") {
        guard networkPhase.active else { return }
        if recording || reading?.shooting == true {
            networkInterrupted("机身正在拍摄，请手动确认网络状态。")
            return
        }
        let packet = network.leave(reason,at:uptime)
        applyNetwork(packet)
    }

    private func networkInterrupted(_ reason: String) {
        guard network.phase.active else { return }
        network.interrupted(reason)
        applyNetwork(nil)
    }

    @Published private(set) var stationMAC: [UInt8]?
    @Published private(set) var stationReadFailed = false

    func retryStationRead() {
        network.refreshIdentity(at:uptime)
        applyNetwork(nil)
    }

    private func applyNetwork(_ packet: NetworkPacket?) {
        if stationMAC != network.stationMAC { stationMAC = network.stationMAC }
        let failed = network.phase == .accepted && network.identityUnavailable
        if failed != stationReadFailed { stationReadFailed = failed }
        if networkPhase != network.phase {
            if networkPhase == .pairing, case .finished = network.phase {
                networkDiagnostics += " · \(network.attempts) 次握手\n通知 \(network.notifications) · 遥控 \(network.remoteNotifications) · 配网帧 \(network.decoded) · 本机应答 \(network.replies)"
            } else if network.phase == .confirmIdle || network.phase == .approval {
                networkDiagnostics = ""
            }
            networkPhase = network.phase
            if networkPhase == .reconnecting {
                guard isSetupLink, let peer, peer.state == .disconnected, let manager else {
                    networkInterrupted("未能释放遥控连接。")
                    return
                }
                manager.connect(peer)
            }
            if !networkPhase.active {
                networkTimer?.cancel()
                networkTimer = nil
                networkDecoder = NetworkPacket.Decoder()
                writerDecoder = NetworkPacket.Decoder()
                restoreRemote()
            }
        }
        guard let packet, networkPhase.active else { return }
        guard isSetupLink, let peer, peer.state == .connected, peer.identifier.uuidString == bound,
              let writer else { networkInterrupted("相机连接已变更，请重新连接。"); return }
        let mode: CBCharacteristicWriteType = writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let data = packet.encode()
        guard data.count <= peer.maximumWriteValueLength(for:mode),
              mode == .withoutResponse ? peer.canSendWriteWithoutResponse : pendingWrites == 0 else {
            networkInterrupted("蓝牙通道繁忙或数据过长，请在机身检查模式后重试。")
            return
        }
        if mode == .withResponse { pendingWrites += 1 }
        peer.writeValue(data,for:writer,type:mode)
    }

    func forget() {
        setPreflight(false)
        bound = nil
        nickname = ""
        sessionOptOut = false
        UserDefaults.standard.removeObject(forKey:slot.key("bound"))
        close("已取消本机绑定")
    }
}



struct DevicePanel: View {
    @ObservedObject var camera: CameraLink
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var forget = false
    @State private var disconnect = false
    @State private var showNetwork = false

    private var heading: String {
        if camera.ready { return camera.title }
        if camera.needsSettings { return "需要蓝牙权限" }
        if camera.powerOff { return "蓝牙未开启" }
        if camera.pairing != nil { return "首次连接" }
        if camera.connecting { return recorder.linked ? "正在重连" : "连接相机" }
        return "搜索附近相机"
    }

    var body: some View {
        ScrollView {
            VStack(spacing:14) {
                HStack {
                    Text(heading).font(.title2.bold())
                    Spacer()
                    HStack { BluetoothMark().stroke(.cyan,lineWidth:1.4).frame(width:10,height:16); Text("蓝牙").font(.footnote) }
                }
                if camera.ready {
                    connected
                } else if let code = camera.pairing {
                    HStack { CameraBadge().frame(width:60,height:38); Text("Action 5 Pro").font(.title3.bold()) }
                    HStack(spacing:10) {
                        ForEach(Array(String(code).enumerated()),id:\.offset) { _, digit in
                            Text(String(digit)).font(.system(size:38,weight:.bold,design:.rounded))
                                .frame(width:54,height:68).background(Color.tile,in:RoundedRectangle(cornerRadius:15))
                        }
                    }.foregroundStyle(Color.lime).accessibilityElement(children:.combine)
                    Text("请在相机上确认").font(.title3.bold())
                    Text("两边的四位数字一致时，在机身上同意连接。").foregroundStyle(.secondary)
                    Button("确认码不一致，重新搜索") { search() }.buttonStyle(ActionStyle(bright:false))
                } else {
                    discovery
                }
                if !camera.ready {
                    Button(recorder.linked ? "返回行程" : "取消") { dismiss() }.frame(minHeight:44)
                }
                if camera.bound != nil && !recorder.linked && !camera.connecting && !recorder.busy && !camera.ready {
                    Button("解除本机绑定",role:.destructive) { forget = true }.frame(minHeight:44)
                }
            }.padding(22)
        }
        .background(LinearGradient(colors:[.tile,.ink],startPoint:.top,endPoint:.bottom))
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(camera.ready ? 650 : camera.pairing != nil ? 505 : 460),.large])
        .presentationCornerRadius(30)
        .onAppear { if !camera.ready && !camera.connecting && !camera.scanning { camera.scan(recorder) } }
        .onDisappear { if !camera.ready && (camera.scanning || camera.pairing != nil) { camera.close() } }
        .sheet(isPresented:$showNetwork, onDismiss: {
            camera.endNetwork("已退出配网页。")
        }) {
            CameraNetworkView(camera:camera)
        }
        .confirmationDialog("下次连接时需重新核对确认码",isPresented:$forget,titleVisibility:.visible) {
            Button("解除绑定",role:.destructive) { camera.forget() }
        }
        .confirmationDialog("断开不会让相机停止录像。已开始的行程将继续记录。",isPresented:$disconnect,titleVisibility:.visible) {
            Button("断开连接",role:.destructive) { camera.close(); dismiss() }
        }
    }

    private func search() { camera.close(); camera.scan(recorder) }

    @ViewBuilder private var discovery: some View {
        BluetoothMark().stroke(Color.lime,style:StrokeStyle(lineWidth:3,lineCap:.round,lineJoin:.round)).frame(width:23,height:36).frame(width:96,height:96)
            .background(Color.lime.opacity(0.1),in:Circle()).overlay(Circle().stroke(Color.lime.opacity(0.3)))
        Text(camera.status).multilineTextAlignment(.center)
        if camera.needsSettings {
            Button("前往设置") { if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) } }
                .buttonStyle(ActionStyle())
        } else if camera.powerOff {
            Text("请在 iPhone 上开启蓝牙，再打开相机电源。").foregroundStyle(.secondary)
        } else if camera.connecting {
            ProgressView()
            if recorder.active { Text("手机继续记录行程，等待相机确认状态。").font(.footnote) }
        } else {
            if !camera.devices.isEmpty {
                Text("发现 \(camera.devices.count) 台相机").font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
            }
            ForEach(camera.devices) { device in
                Button { camera.select(device.id) } label: {
                    HStack(spacing:14) {
                        CameraBadge().frame(width:55,height:35)
                        VStack(alignment:.leading) {
                            Text(device.name).font(.headline)
                            Text(device.id.uuidString == camera.bound ? "已绑定 · 轻点重连" : "轻点配对").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName:"chevron.right")
                    }.padding().background(Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:16))
                }.buttonStyle(.plain)
            }
            if camera.scanning { Button("没有找到我的相机，重新搜索") { search() } } else { Button("重新搜索") { search() }.buttonStyle(ActionStyle()) }
        }
    }

    @ViewBuilder private var connected: some View {
        HStack { CameraBadge().frame(width:60,height:38); Text("Action 5 Pro").font(.title3.bold()) }
        TextField("机位名称，如前挡、车尾",text:Binding(get:{camera.nickname},set:{camera.nickname=String($0.prefix(12))}))
            .textFieldStyle(.roundedBorder)
        Label("已连接",systemImage:"checkmark").font(.title3.bold()).foregroundStyle(Color.lime)
        LabeledContent("相机状态",value:camera.recording ? "录像中" : camera.status)
        if let power = camera.reading?.battery { LabeledContent("电量",value:"\(power)%") }
        Button { showNetwork = true } label: {
            HStack {
                Image(systemName:"wifi").foregroundStyle(Color.lime)
                Text("连接家庭 Wi-Fi").font(.headline)
                Spacer()
                Text("实验").font(.caption).foregroundStyle(.secondary)
                Image(systemName:"chevron.right").font(.footnote)
            }.padding(14).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:15))
        }.buttonStyle(.plain)
        Toggle("打开 App 自动连接",isOn:$camera.autoConnect)
        Toggle("开录后自动推送 GPS",isOn:$camera.pushOnRecord)
        if camera.pushOnRecord {
            Toggle("连接后提前推送 GPS",isOn:Binding(get:{ camera.preflight },set:{ camera.setPreflight($0) }))
            Text("仅对这台相机生效。连接空闲相机后自动待命，持续定位并向相机共享位置，增加耗电。等 GPS 已提交再开录，开录前不创建行程。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if recorder.linked {
            Toggle("本次推送 GPS",isOn:Binding(get:{ camera.gpsSharing },set:{ camera.toggleSessionGPS($0) }))
            if camera.gpsSharing {
                Label(camera.gpsStatus, systemImage: camera.gpsError != nil ? "exclamationmark.triangle.fill" :
                      camera.gpsConfirmed ? "checkmark.circle.fill" : "clock.fill")
                    .foregroundStyle(camera.gpsError != nil ? Color.red : camera.gpsConfirmed ? Color.green : Color.orange)
                Text("本轮蓝牙提交 \(camera.gpsCount) 次 · 相机成功应答 \(camera.gpsReplies) 次").font(.footnote)
                Text(camera.gpsError != nil ? "已停止推送。可关闭再开启本次推送重试，手机仍独立记录。" :
                     "相机可不回包。应答只确认收到数据，是否写入请在途影素材详情检查原片。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        Text("推送后原片可能包含位置。停录后行程仍在记录时继续推送，暂停行程即停止。锁屏前待命会持续定位，增加耗电。")
            .font(.footnote).foregroundStyle(.secondary)
        Button("返回记录页") { recorder.tab = 0; dismiss() }.buttonStyle(ActionStyle())
        if recorder.standby != nil {
            Button("退出待命") { recorder.cameraUnavailable(); dismiss() }.buttonStyle(ActionStyle(bright:false))
        } else if recorder.trip == nil && !camera.recording {
            Button("锁屏前进入待命") { recorder.arm(camera); dismiss() }.buttonStyle(ActionStyle(bright:false))
        }
        Button("断开连接",role:.destructive) { disconnect = true }.disabled(recorder.busy)
    }
}


/// The group panel keeps existing single-camera settings in a per-slot sheet.
struct CameraPanel: View {
    @ObservedObject var camera: CameraLink
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var selected: CameraSlot?
    @State private var result: String?
    @State private var warning = false

    private func perform(_ start: Bool, link: CameraLink? = nil) {
        Task {
            result = nil
            let error: String?
            if let link {
                error = await recorder.runCamera(start ? .start : .stop, on:link)
            } else {
                error = await recorder.group(start)
            }
            warning = error != nil
            let scope = link.map { $0.slot.rawValue + " 机位" } ?? "全部已绑定机位"
            result = error ?? scope + (start ? "已确认录像" : "已确认停录，行程状态不变")
        }
    }

    var body: some View {
        VStack(spacing:14) {
            HStack {
                Text("多机位").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.foregroundStyle(Color.lime)
            }
            TimelineView(.periodic(from:.now,by:1)) { tick in
                let devices = recorder.boundCameras
                let connected = devices.filter { $0.fresh }.count
                ScrollView {
                    VStack(spacing:12) {
                        HStack {
                            Text("已连接 \(connected) / \(devices.count)")
                            Spacer()
                            Text("长按记录页快门可单独控制")
                        }.font(.footnote).foregroundStyle(.secondary)
                        ForEach(recorder.cameras, id:\.slot) { link in
                            CameraRow(link:link, now:tick.date, open:{ selected = link.slot },
                                      shutter:{ perform($0, link:link) })
                        }
                        Text("仅支持 Action 5 Pro。各机位分别确认录像，共用一条手机轨迹。断连的相机可能仍在录像，请检查机身。")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            }
            if recorder.busy {
                ProgressView("等待相机确认…")
            } else if let result {
                Text(result).font(.footnote).foregroundStyle(warning ? Color.orange : Color.lime)
                    .accessibilityLabel(result)
            }
            HStack(spacing:12) {
                Button { perform(true) } label: {
                    Label("全部开录",systemImage:"video.fill").frame(maxWidth:.infinity)
                }.buttonStyle(ActionStyle())
                Button { perform(false) } label: {
                    Label("全部停录",systemImage:"stop.fill").frame(maxWidth:.infinity)
                }.buttonStyle(ActionStyle(bright:false))
            }.disabled(recorder.busy || recorder.requesting || recorder.boundCameras.isEmpty)
        }
        .padding(18).background(Color.ink)
        .presentationDragIndicator(.visible)
        .sheet(item:$selected,onDismiss:{ result = nil }) { slot in
            if let link = recorder.cameras.first(where:{ $0.slot == slot }) {
                DevicePanel(camera:link)
            }
        }
        .onAppear { if camera.bound == nil && recorder.boundCameras.isEmpty { selected = .a } }
    }
}

private struct CameraRow: View {
    @ObservedObject var link: CameraLink
    @EnvironmentObject private var r: Recorder
    let now: Date
    let open: () -> Void
    let shutter: (Bool) -> Void

    private var detail: String {
        if link.networkPhase.active { return "家庭 Wi-Fi 配网中" }
        guard link.fresh else { return link.connecting ? "连接中" : link.ready ? "状态过期" : "未连接" }
        let battery = link.reading?.battery.map { " · \($0)%" } ?? ""
        if link.recording { return "录像中 " + MovieClock.text(link.movie.duration(at:now)) + battery }
        return (link.reading?.mode?.name ?? "已连接") + battery
    }

    var body: some View {
        HStack(spacing:10) {
            Button(action:open) {
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(link.bound == nil ? "添加 \(link.slot.rawValue) 机位" : link.title)
                            .font(.headline).lineLimit(1)
                        Image(systemName:link.bound == nil ? "plus" : "chevron.right").font(.caption)
                    }
                    if link.bound != nil {
                        Text(detail).font(.subheadline.monospacedDigit())
                            .foregroundStyle(!link.fresh ? Color.orange : link.recording ? Color.red : Color.lime)
                        if link.gpsSharing {
                            Text(link.gpsStatus).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(r.busy)
            if link.ready {
                Button { shutter(!link.recording) } label: {
                    Label(link.recording ? "停录" : "开录",systemImage:link.recording ? "stop.fill" : "video.fill")
                        .font(.subheadline.bold()).frame(minWidth:78,minHeight:44)
                        .foregroundStyle(link.recording ? Color.red : Color.lime)
                        .background(Color.white.opacity(0.08),in:Capsule())
                }.disabled(r.busy || r.requesting || !link.fresh)
            }
        }.padding(14).background(Color.tile,in:RoundedRectangle(cornerRadius:18))
    }
}
