import CoreBluetooth
import SwiftUI

@MainActor
final class CameraLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable { let id: UUID; let name: String }
    @Published var devices: [Device] = []
    @Published var status = "请打开相机并开启蓝牙。"
    @Published var ready = false
    @Published var recording = false
    @Published var bound = UserDefaults.standard.string(forKey: "osmo.bound")
    private weak var owner: Recorder?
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
    private var scanning = false
    private var seq: UInt16 = 1
    // Sharing is opt-in for the current connection, including automatic reconnects.
    @Published private(set) var gpsSharing = false
    @Published private(set) var gpsStatus = ""
    @Published private(set) var gpsCount = 0
    private var stream = CameraGPS()
    private var sending: Task<Void,Never>?
    private var submitted = 0
    private var pendingWrites = 0
    private var rejected = false
    private var lastDisplay = Date.distantPast

    func shareGPS(_ enabled: Bool) {
        gpsSharing = enabled
        rejected = false
        refreshGPS()
    }

    func suspendGPS() {
        sending?.cancel()
        sending = nil
        stream.stop()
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
        if rejected { gpsStatus = "相机拒绝 GPS 数据，关闭后可重试"; return }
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
        guard gpsSharing, ready, verified, let peer, let writer, peer.state == .connected,
              let owner, owner.linked, !owner.denied, !owner.requesting,
              owner.standby != nil || owner.active else { return }
        let now = Date()
        var status = ""
        defer {
            if gpsStatus != status || now.timeIntervalSince(lastDisplay) >= 1 {
                lastDisplay = now
                gpsStatus = status
                gpsCount = submitted
            }
        }
        guard let packet = stream.packet(at: now, sequence: seq &+ 1) else {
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
        submitted += 1
        status = "正在推送 GPS"
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === peer, characteristic === writer else { return }
        pendingWrites = max(0, pendingWrites - 1)
        if error != nil && gpsSharing && ready { gpsStatus = "蓝牙写入失败，正在重试" }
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
        guard central.state == .poweredOn else {
            status = central.state == .unauthorized ? "请在系统设置中允许蓝牙" : "请开启蓝牙"
            if peer != nil { disconnected() }
            return
        }
        if lost, let peer { connect(peer); return }
        guard scanning else { return }
        nearby = [:]
        devices = []
        if let bound, let id = UUID(uuidString: bound), let old = central.retrievePeripherals(withIdentifiers:[id]).first {
            add(old, name:old.name ?? "已绑定的 Action 5 Pro")
        }
        status = "正在寻找附近的 Action 5 Pro…"
        central.scanForPeripherals(withServices:nil)
    }

    private func add(_ device: CBPeripheral, name: String) {
        guard nearby[device.identifier] == nil else { return }
        nearby[device.identifier] = device
        devices.append(Device(id:device.identifier,name:name))
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData ad: [String:Any], rssi RSSI: NSNumber) {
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
        reconnect?.cancel()
        status = lost ? "蓝牙断连，正在重连…" : "正在连接相机…"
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
        peripheral.discoverServices([service])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === peer else { return }
        guard let s = peripheral.services?.first(where:{$0.uuid == service}) else { close("未发现 DJI 服务"); return }
        peripheral.discoverCharacteristics([notify,write],for:s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === peer else { return }
        writer = service.characteristics?.first(where:{$0.uuid == write})
        guard writer != nil, let reader = service.characteristics?.first(where:{$0.uuid == notify}) else {
            close("相机未提供状态通道"); return
        }
        peripheral.setNotifyValue(true,for:reader)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard peripheral === peer else { return }
        guard c.isNotifying else { close("无法订阅相机状态"); return }
        let known = bound == peripheral.identifier.uuidString
        let code = UInt16.random(in:1000...9999)
        status = "请核对相机确认码 \(code)"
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
        guard peripheral === peer, c.uuid == notify, let data = c.value else { return }
        for frame in decoder.feed(data) {
            if frame.group == 0 && frame.command == 25 {
                if frame.reply {
                    if frame.body.count>=5 && frame.body[4] != 0 { close("相机未接受连接"); return }
                    continue
                }
                guard frame.action5Allowed else { close("配对被拒绝或机型不匹配，请在相机端确认"); return }
                verified = true
                send(0,25,32,Array(identity.prefix(4))+[0,0,0,0,0],ack:frame.sequence)
                send(29,5,0,[3,20,0,0,0,0])
                continue
            }
            if verified, frame.group == 0, frame.command == 0x17, frame.reply {
                if gpsSharing, let code = frame.body.first, code != 0 {
                    rejected = true
                    refreshGPS()
                }
                continue
            }
            guard verified, frame.group == 29, frame.command == 2, !frame.reply, frame.body.count>=7 else { continue }
            timeout(12)
            if !ready {
                bound = peripheral.identifier.uuidString
                UserDefaults.standard.set(bound, forKey:"osmo.bound")
                ready = true
                if lost { owner?.cameraEvent(CameraEvent(kind:.restored,date:Date())) }
                lost = false
                status = "Action 5 Pro 已连接"
                rejected = false
                refreshGPS()
            }
            if let event = detector.update(frame.body,now:Date()) {
                recording = detector.recording
                status = recording ? "录像中" : "已停录"
                owner?.cameraEvent(event)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === peer { disconnected() }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === peer { disconnected() }
    }

    private func disconnected() {
        guard let peer else { return }
        watchdog?.cancel()
        if ready { owner?.cameraEvent(CameraEvent(kind:.lost,date:Date())) }
        ready = false
        verified = false
        writer = nil
        decoder = OsmoDecoder()
        pendingWrites = 0
        refreshGPS()
        detector.disconnected()
        guard owner?.linked == true else { close("已断开，请重新连接"); return }
        lost = true
        status = "蓝牙断连，正在重连…"
        reconnect?.cancel()
        reconnect = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            self?.connect(peer)
        }
    }

    func close(_ text: String = "已断开") {
        watchdog?.cancel()
        reconnect?.cancel()
        manager?.stopScan()
        scanning = false
        devices = []
        nearby = [:]
        if let old = peer {
            peer = nil
            if manager?.state == .poweredOn { manager?.cancelPeripheralConnection(old) }
        }
        ready = false
        recording = false
        verified = false
        lost = false
        writer = nil
        detector = RecordingDetector()
        decoder = OsmoDecoder()
        pendingWrites = 0
        submitted = 0
        shareGPS(false)
        status = text
        owner?.cameraUnavailable()
    }

    func forget() {
        bound = nil
        UserDefaults.standard.removeObject(forKey:"osmo.bound")
        close("已取消本机绑定")
    }
}


struct CameraPanel: View {
    @ObservedObject var camera: CameraLink
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(camera.status, systemImage: camera.ready ? "video.fill" : "video")
                    if recorder.linked {
                        Button(recorder.standby == nil ? "断开相机，继续手动行程" : "退出待命") {
                            camera.close()
                            dismiss()
                        }
                    } else if camera.ready {
                        Button(camera.recording ? "请先停录" : "进入待命") {
                            recorder.arm()
                            dismiss()
                        }.disabled(camera.recording)
                    } else {
                        Button("搜索附近相机") { camera.close(); camera.scan(recorder) }
                        ForEach(camera.devices) { device in
                            Button {
                                camera.select(device.id)
                            } label: {
                                HStack {
                                    Text(device.name)
                                    Spacer()
                                    if device.id.uuidString == camera.bound { Text("已绑定").foregroundStyle(.secondary) }
                                    Image(systemName: "chevron.right")
                                }
                            }
                        }
                    }
                } header: { Text("DJI Action 5 Pro · 实验功能") }
                if camera.ready || recorder.linked {
                    Section {
                        Toggle("向相机推送 GPS", isOn: Binding(
                            get: { camera.gpsSharing }, set: { camera.shareGPS($0) }))
                            .tint(.lime)
                        if camera.gpsSharing {
                            Label(camera.gpsStatus, systemImage: "location.fill")
                                .font(.subheadline)
                            Text("已提交蓝牙写入 \(camera.gpsCount) 次 · 相机是否保存需检查原片")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("仅本次联动。待命起向相机发送精确位置、时间、速度和海拔，停录后行程仍在记录时继续发送。暂停行程或关闭开关即停发。原片可能包含位置，分享前请注意。手机仍独立保存 GPX。")
                    }
                }
                Section {
                    Text("连接后进入待命，再按相机录像键。待命时持续定位，会增加耗电。确认录像后才开始保存轨迹。")
                    Text("停录、自动分段或蓝牙断开后，行程会继续。抵达后请手动暂停并结束。请勿强制关闭 App。")
                    if camera.bound != nil && !recorder.linked {
                        Button("解除本机绑定", role: .destructive) { camera.forget() }
                    }
                }.font(.footnote)
            }
            .navigationTitle("相机联动").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }.onDisappear { if !recorder.linked { camera.close() } }
    }
}
