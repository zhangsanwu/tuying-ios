import Foundation
import Network
import AVFoundation
import Darwin

// One local, foreground-only feed. All socket, reorder and decoder state lives on queue.
final class PreviewTransport {
    enum Event { case progress(String), frame(String), failed(String) }
    private let queue = DispatchQueue(label:"trail.viewfinder",qos:.userInitiated)
    private let renderer: AVSampleBufferVideoRenderer
    private let report: (Event) -> Void
    private let host: NWEndpoint.Host = "192.168.2.1"
    private var tcp: NWConnection?
    private var udp: NWConnection?
    private var timer: DispatchSourceTimer?
    private var link = PreviewLink()
    private var samples = PreviewSamples()
    private var stopped = false
    private var started: TimeInterval = 0
    private var lastFrame: TimeInterval?
    private var lastStatus: TimeInterval = 0
    private var needKey = true
    private var sent = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(renderer: AVSampleBufferVideoRenderer, report: @escaping (Event) -> Void) {
        self.renderer = renderer
        self.report = report
    }

    // Restrict the fixed camera endpoint to its Wi-Fi subnet. Never try VPN or cellular.
    private static func onCameraSubnet() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return false }
        defer { freeifaddrs(first) }
        var entry = head
        while let p = entry {
            defer { entry = p.pointee.ifa_next }
            guard String(cString:p.pointee.ifa_name) == "en0", let addr = p.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = addr.withMemoryRebound(to:sockaddr_in.self,capacity:1) { UInt32(bigEndian:$0.pointee.sin_addr.s_addr) }
            if ip & 0xffffff00 == 0xc0a80200 && (2...254).contains(Int(ip & 255)) { return true }
        }
        return false
    }

    func start(client: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            guard Self.onCameraSubnet() else {
                self.fail("未检测到相机热点网段。请在 iPhone 设置 → Wi-Fi 中连接相机，然后重试。")
                return
            }
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            let connection = NWConnection(host:self.host,port:7001,using:params)
            self.tcp = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, connection === self.tcp, !self.stopped else { return }
                if case .ready = state {
                    connection.send(content:PreviewLink.introduction(client:client),completion:.contentProcessed { [weak self] _ in
                        self?.queue.asyncAfter(deadline:.now()+0.4) { [weak self] in self?.connectVideo() }
                    })
                }
                if case .failed = state { self.connectVideo() }
            }
            connection.start(queue:self.queue)
            self.queue.asyncAfter(deadline:.now()+1.6) { [weak self] in self?.connectVideo() }
        }
    }

    private func connectVideo() {
        guard !stopped, udp == nil else { return }
        tcp?.cancel()
        tcp = nil
        let params = NWParameters.udp
        params.requiredInterfaceType = .wifi
        let channel = NWConnection(host:host,port:9004,using:params)
        udp = channel
        started = now
        report(.progress("正在连接相机图传…"))
        channel.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.receive()
            case .failed, .cancelled:
                self.fail("相机 Wi-Fi 连接已断开，请检查热点和本地网络权限。")
            case .waiting:
                self.report(.progress("等待 Wi-Fi，请允许途影访问本地网络"))
            default: break
            }
        }
        channel.start(queue:queue)
        let clock = DispatchSource.makeTimerSource(queue:queue)
        clock.schedule(deadline:.now(),repeating:.milliseconds(15),leeway:.milliseconds(2))
        clock.setEventHandler { [weak self] in self?.pump() }
        timer = clock
        clock.resume()
    }

    private func pump() {
        guard !stopped, let udp else { return }
        let t = now
        if let lastFrame {
            if t - lastFrame > 6 {
                fail("画面已中断。请确认相机热点仍连接，再重试。")
                return
            }
            if t - lastFrame > 1.5 && t - lastStatus > 1 {
                report(.progress("图传中断，正在等待新画面…"))
                lastStatus = t
            }
        } else if t - started > 15 {
            if link.phase == .handshake {
                fail("相机未回应。请检查热点、途影的本地网络权限，并关闭 DJI Mimo 后重试。")
            } else if link.packets == 0 {
                fail("已连接，但相机未发送画面。固件可能限制蓝牙和取景同时使用。请在停录后检查相机。")
            } else {
                fail("已收到视频，暂时无法解码。请确认机型为 Action 5 Pro 后重试。")
            }
            return
        }
        guard case .ready = udp.state, sent < 12 else { return }
        for message in link.tick(t) {
            sent += 1
            udp.send(content:message,completion:.contentProcessed { [weak self] error in
                guard let self, !self.stopped else { return }
                self.sent -= 1
                if error != nil { self.fail("图传通信中断，请重新连接相机热点。") }
            })
        }
    }

    private func receive() {
        guard !stopped else { return }
        udp?.receiveMessage { [weak self] data,_,_,error in
            guard let self, !self.stopped else { return }
            guard error == nil else { self.fail("相机没有响应，请确认已连接相机热点。"); return }
            if let data {
                let starting = self.link.phase == .handshake
                let frames = self.link.receive(data,at:self.now)
                if starting && self.link.phase != .handshake {
                    self.report(.progress("已连接，正在等待实时画面…"))
                }
                for frame in frames { self.render(frame) }
            }
            self.receive()
        }
    }

    private func render(_ frame: PreviewFrame) {
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            needKey = true
        }
        guard renderer.isReadyForMoreMediaData else { needKey = true; return }
        guard frame.key || !needKey else { return }
        let t = now
        guard let sample = samples.make(frame,time:t), let format = CMSampleBufferGetFormatDescription(sample) else {
            needKey = true
            return
        }
        renderer.enqueue(sample)
        needKey = false
        if lastFrame == nil || t - lastStatus > 0.5 {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            report(.frame("\(size.width) × \(size.height)"))
            lastStatus = t
        }
        lastFrame = t
    }

    func stop() { queue.async { self.close() } }
    private func fail(_ text: String) {
        guard !stopped else { return }
        close()
        report(.failed(text))
    }
    private func close() {
        stopped = true
        timer?.cancel()
        timer = nil
        tcp?.cancel()
        tcp = nil
        udp?.cancel()
        udp = nil
        renderer.flush()
    }
}
