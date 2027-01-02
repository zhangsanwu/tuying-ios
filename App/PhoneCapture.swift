import AVFoundation
import CoreVideo
import SwiftUI
import UIKit

private struct CameraFailure: LocalizedError {
    let errorDescription: String?
    init(_ text:String) { errorDescription = text }
}

// Blocking session startup, device configuration and shutdown stay off the main thread.
enum RoadVideoFormat {
    static func select(_ device:AVCaptureDevice, _ p:PhoneProfile, fps:Int) -> AVCaptureDevice.Format? {
        let mode:AVCaptureVideoStabilizationMode = p.stabilization == .cinema ? .cinematic : p.stabilization == .standard ? .standard : .off
        return device.formats.first { f in
            let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let pixel = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let compatible = p.hdr
                ? (pixel == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange && f.supportedColorSpaces.contains(.HLG_BT2020))
                : (pixel == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || pixel == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            return compatible && Int(size.height) == p.height && Int(size.width) == p.height*16/9
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }
                && (mode == .off || f.isVideoStabilizationModeSupported(mode))
        }
    }

    static func supportsHDR(_ profile:PhoneProfile, fps:Int) -> Bool {
        var p = profile
        p.hdr = true
        let kind:AVCaptureDevice.DeviceType = p.ultra ? .builtInUltraWideCamera : .builtInWideAngleCamera
        guard let device = AVCaptureDevice.default(kind,for:.video,position:.back) else { return false }
        return select(device,p,fps:fps) != nil
    }
}

private final class PhoneSession: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    let output = AVCaptureMovieFileOutput()
    let device: AVCaptureDevice
    private let queue = DispatchQueue(label:"trail.phone.capture")
    var began: ((Date) -> Void)?
    var ended: ((String) -> Void)?
    private var started:Date?

    init(_ profile:PhoneProfile) throws {
        let kind:AVCaptureDevice.DeviceType = profile.ultra ? .builtInUltraWideCamera : .builtInWideAngleCamera
        guard let camera = AVCaptureDevice.default(kind, for:.video, position:.back)
        else { throw CameraFailure("本机不支持该镜头") }
        device = camera
        super.init()
    }

    func prepare(_ p:PhoneProfile, fps:Int, preview:Bool) async throws {
        try await withCheckedThrowingContinuation { (answer:CheckedContinuation<Void,Error>) in
            queue.async { [self] in
                do {
                    try configure(p,fps:fps,preview:preview)
                    session.startRunning()
                    guard session.isRunning else { throw CameraFailure("摄像头启动失败，请检查是否被占用") }
                    answer.resume()
                } catch { answer.resume(throwing:error) }
            }
        }
    }

    private func configure(_ p:PhoneProfile, fps:Int, preview:Bool) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        var inputs = [try AVCaptureDeviceInput(device:device)]
        if p.mic && !preview {
            guard let mic = AVCaptureDevice.default(for:.audio) else { throw CameraFailure("麦克风不可用") }
            inputs.append(try AVCaptureDeviceInput(device:mic))
        }
        for input in inputs {
            guard session.canAddInput(input) else { throw CameraFailure("无法使用摄像头或麦克风") }
            session.addInput(input)
        }
        guard session.canAddOutput(output) else { throw CameraFailure("无法创建录像文件") }
        session.addOutput(output)
        session.sessionPreset = .inputPriority
        let mode:AVCaptureVideoStabilizationMode = p.stabilization == .cinema ? .cinematic : p.stabilization == .standard ? .standard : .off
        guard let format = RoadVideoFormat.select(device,p,fps:fps) else {
            throw CameraFailure(p.hdr ? "当前镜头、帧率或防抖不支持 10 位 HDR，请调整预设或关闭 HDR" : "\(p.resolution) / \(fps) fps 与当前镜头或防抖不兼容，请调整预设")
        }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        if p.hdr {
            device.activeColorSpace = .HLG_BT2020
        } else if format.supportedColorSpaces.contains(.sRGB) {
            device.activeColorSpace = .sRGB
        }
        let frame = CMTime(value:1,timescale:CMTimeScale(fps))
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        guard device.maxAvailableVideoZoomFactor >= CGFloat(p.zoom) else { throw CameraFailure("当前镜头不支持该倍率") }
        device.videoZoomFactor = CGFloat(p.zoom)
        if p.manualExposure {
            let duration = CMTime(value:1,timescale:CMTimeScale(p.shutter))
            guard device.isExposureModeSupported(.custom), duration >= format.minExposureDuration,
                  duration <= format.maxExposureDuration, duration <= frame,
                  Float(p.iso) >= format.minISO, Float(p.iso) <= format.maxISO
            else { throw CameraFailure("ISO 或快门超出范围，请调整参数或使用自动曝光") }
            device.setExposureModeCustom(duration:duration,iso:Float(p.iso),completionHandler:nil)
        } else if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
            device.setExposureTargetBias(min(device.maxExposureTargetBias,max(device.minExposureTargetBias,Float(p.bias))),completionHandler:nil)
        }
        if p.kelvin > 0 {
            guard device.isWhiteBalanceModeSupported(.locked) else { throw CameraFailure("此镜头不支持锁定白平衡") }
            let raw = device.deviceWhiteBalanceGains(for:.init(temperature:Float(p.kelvin),tint:0))
            func gain(_ v:Float) -> Float { min(device.maxWhiteBalanceGain,max(1,v)) }
            device.setWhiteBalanceModeLocked(with:.init(redGain:gain(raw.redGain),greenGain:gain(raw.greenGain),blueGain:gain(raw.blueGain)),completionHandler:nil)
        } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        guard let c = output.connection(with:.video) else { throw CameraFailure("无法建立视频通道") }
        if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = mode }
        if c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        let codec:AVVideoCodecType = (p.hdr || p.hevc) ? .hevc : .h264
        guard output.availableVideoCodecTypes.contains(codec) else { throw CameraFailure("编码格式不受支持，请更换编码") }
        output.setOutputSettings([AVVideoCodecKey:codec],for:c)
        output.minFreeDiskSpaceLimit = 300_000_000
        output.movieFragmentInterval = CMTime(seconds:5,preferredTimescale:600)
    }

    func capture(url:URL, lock:Bool) {
        let angle = AVCaptureDevice.RotationCoordinator(device:device,previewLayer:nil).videoRotationAngleForHorizonLevelCapture
        queue.async { [self] in
            guard session.isRunning else { ended?("摄像头已中断"); return }
            if let c = output.connection(with:.video), c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            if lock && device.isFocusModeSupported(.locked) {
                do { try device.lockForConfiguration(); device.focusMode = .locked; device.unlockForConfiguration() }
                catch { ended?("无法锁定对焦"); return }
            }
            output.startRecording(to:url,recordingDelegate:self)
        }
    }

    func stop() { queue.async { [self] in if output.isRecording { output.stopRecording() } } }
    func close() async {
        await withCheckedContinuation { (done:CheckedContinuation<Void,Never>) in
            queue.async { [self] in
                session.stopRunning()
                session.beginConfiguration()
                for output in session.outputs { session.removeOutput(output) }
                for input in session.inputs { session.removeInput(input) }
                session.commitConfiguration()
                done.resume()
            }
        }
    }

    func fileOutput(_ output:AVCaptureFileOutput,didStartRecordingTo fileURL:URL,from connections:[AVCaptureConnection]) {
        let date = Date()
        started = date
        began?(date)
    }

    func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo url:URL,from connections:[AVCaptureConnection],error:Error?) {
        let good = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        guard good else { ended?("本机录像失败，请检查文件和剩余空间"); return }
        var message = error == nil ? "已保存到文件 · 本机录像" : "录制中断，已保存可用部分"
        if let started {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            let record = ["startUTC":iso.string(from:started),"finishCallbackUTC":iso.string(from:Date())]
            do { try JSONEncoder().encode(record).write(to:url.deletingPathExtension().appendingPathExtension("json"),options:.atomic) }
            catch { message += "，时间记录保存失败" }
        }
        ended?(message)
    }
}

@MainActor
final class PhoneCapture: ObservableObject {
    @Published var enabled = UserDefaults.standard.bool(forKey:"phone.road.enabled") {
        didSet { UserDefaults.standard.set(enabled,forKey:"phone.road.enabled") }
    }
    @Published var profile = (try? JSONDecoder().decode(PhoneProfile.self,from:UserDefaults.standard.data(forKey:"phone.road.profile") ?? Data()))?.updatedPreset ?? PhoneProfile() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(profile),forKey:"phone.road.profile") }
    }
    @Published var favorites = (try? JSONDecoder().decode([PhoneProfile].self,from:UserDefaults.standard.data(forKey:"phone.road.favorites") ?? Data())) ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(favorites),forKey:"phone.road.favorites") }
    }
    @Published private(set) var preview:AVCaptureSession?
    @Published private(set) var status = "未启动"
    @Published private(set) var working = false
    @Published private(set) var recording = false
    @Published private(set) var started:Date?
    private var slot = PhoneSessionSlot<PhoneSession>()
    private var unit:PhoneSession? { slot.current }
    private var releaseTask:Task<Void,Never>?
    private var token = UUID()
    private var stopping = false
    private var idle:Bool?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var link = PhoneLink()
    private var targetSlots = Set<CameraSlot>()
    private var file:URL?
    private var previewing = false

    var linkedRecording:Bool { recording && link.linked }
    var recordingPreview:AVCaptureSession? { recording ? unit?.session : nil }
    var locked:Bool { working || recording || link.pending }
    var hot:Bool { ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue }
    var available:Int64? {
        let directory = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        return try? directory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    enum Mode { case preview, solo, linked }

    func prepare(fps:Int?, mode:Mode) async throws {
        let previewOnly = mode == .preview
        await releaseTask?.value
        try Task.checkCancellation()
        guard !locked, preview == nil, unit == nil else { throw CameraFailure("请先关闭取景预览或等待本机录像保存") }
        let id = UUID()
        token = id
        previewing = previewOnly
        working = true
        status = "正在准备镜头"
        let p = profile
        do {
            guard !hot else { throw CameraFailure("手机温度过高，请降温后再录制") }
            guard previewOnly || (available ?? Int64.max) > 500_000_000 else { throw CameraFailure("剩余空间不足 500 MB") }
            guard await AVCaptureDevice.requestAccess(for:.video) else { throw CameraFailure("请在系统设置中允许途影使用摄像头") }
            if p.mic && !previewOnly {
                guard await AVCaptureDevice.requestAccess(for:.audio) else { throw CameraFailure("请允许麦克风权限或关闭本机录音") }
            }
            try Task.checkCancellation()
            guard token == id, UIApplication.shared.applicationState == .active else { throw CameraFailure("请保持途影在前台") }
            if !previewOnly {
                let folder = try FileManager.default.url(for:.documentDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
                    .appendingPathComponent("本机录像",isDirectory:true)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                file = folder.appendingPathComponent("iPhone_\(Int(Date().timeIntervalSince1970))_\(id.uuidString.prefix(6)).mov")
            }
            let camera = try PhoneSession(p)
            guard slot.open(camera) else { throw CameraFailure("摄像头仍在关闭") }
            camera.began = { [weak self] date in
                Task { @MainActor in
                    guard let self, self.token == id else { return }
                    self.started = date
                    self.recording = true
                    if self.stopping { self.unit?.stop() }
                    else { self.working = false; self.status = "录像中" }
                }
            }
            camera.ended = { [weak self] result in
                Task { @MainActor in
                    guard let self, self.token == id else { return }
                    self.reset(result)
                }
            }
            try await camera.prepare(p,fps:p.rate(fps),preview:previewOnly)
            try Task.checkCancellation()
            guard token == id, UIApplication.shared.applicationState == .active, profile == p, mode != .linked || enabled else {
                throw CameraFailure("本机状态已变化，请重试")
            }
            working = false
            if previewOnly {
                preview = camera.session
                status = "预览中"
            } else if mode == .solo {
                link.solo()
                startCapture()
            } else {
                link.prepare(enabled:enabled,together:true,hasStarter:true)
                status = "等待大疆确认开录"
            }
        } catch {
            if token == id { reset(error.localizedDescription) }
            throw error
        }
    }

    func target(_ slots:Set<CameraSlot>) { targetSlots = slots }
    func confirmed(_ slot:CameraSlot) {
        guard targetSlots.contains(slot), link.confirmed() else { return }
        startCapture()
    }

    func stopLinked() {
        if link.linked { stop() }
    }

    private func startCapture() {
        guard let unit, let file else { reset("本机未准备好"); return }
        guard UIApplication.shared.applicationState == .active else { reset("已切到后台，本机未开录"); return }
        idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        working = true
        status = "正在开录"
        unit.capture(url:file,lock:profile.fixedFocus)
    }

    func cancelPending() {
        if link.pending { reset("大疆未确认，本机未开录") }
    }
    func closePreview() {
        if previewing { reset("预览已关闭") }
    }
    func stop() {
        guard !slot.closing else { return }
        if previewing { closePreview(); return }
        if link.pending || (working && idle == nil) { reset("已取消本机开录"); return }
        guard idle != nil, !stopping else { return }
        stopping = true
        status = "正在保存"
        working = true
        unit?.stop()
    }
    func backgrounded() {
        if idle != nil && background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName:"保存本机录像") { [weak self] in
                Task { @MainActor in self?.endBackground() }
            }
        }
        stop()
    }
    private func endBackground() {
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }
    private func reset(_ result:String) {
        guard !slot.closing else { return }
        token = UUID()
        link.cancel()
        targetSlots.removeAll()
        preview = nil
        previewing = false
        file = nil
        if let idle { UIApplication.shared.isIdleTimerDisabled = idle }
        idle = nil
        stopping = false
        recording = false
        started = nil
        if let camera = slot.beginClose() {
            working = true
            status = "正在释放摄像头"
            releaseTask = Task { [weak self] in
                await camera.close()
                guard let self, self.slot.finishClose(camera) else { return }
                self.releaseTask = nil
                self.finishReset(result)
            }
        } else {
            finishReset(result)
        }
    }

    private func finishReset(_ result:String) {
        working = false
        status = result
        endBackground()
    }
}
