import AVFoundation
import SwiftUI

private final class Viewfinder:UIView {
    override class var layerClass:AnyClass { AVCaptureVideoPreviewLayer.self }
    var video:AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateRotation()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        updateRotation()
    }

    // Only rotate the preview connection. The movie output stays locked at capture start.
    func updateRotation() {
        guard let scene = window?.windowScene, let connection = video.connection else { return }
        let degrees:CGFloat
        switch scene.interfaceOrientation {
        case .landscapeRight: degrees = 0
        case .landscapeLeft: degrees = 180
        case .portrait: degrees = 90
        default: return
        }
        if connection.videoRotationAngle != degrees && connection.isVideoRotationAngleSupported(degrees) {
            connection.videoRotationAngle = degrees
        }
    }
}
private struct CameraPreview:UIViewRepresentable {
    let session:AVCaptureSession
    let fill:Bool
    func makeUIView(context:Context) -> Viewfinder {
        Viewfinder()
    }
    func updateUIView(_ view:Viewfinder,context:Context) {
        view.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        defer { view.updateRotation() }
        guard view.video.session !== session else { return }
        view.video.session = session
        if let c = view.video.connection {
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
        }
    }
    static func dismantleUIView(_ view:Viewfinder,coordinator:Void) { view.video.session = nil }
}

struct FullScreenFinder:View {
    @EnvironmentObject private var recorder:Recorder
    @ObservedObject var phone:PhoneCapture
    let fps:Int?
    let startWithPreview:Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage("finderFill") private var fill = false
    @AppStorage("finderGrid") private var grid = false
    @State private var startSolo = false

    private var session:AVCaptureSession? { phone.preview ?? phone.recordingPreview }
    private var recordingFormat: String {
        let profile = phone.profile
        let rate = profile.rate(fps)
        let badge = profile.hdr ? "  HDR" : ""
        return "\(profile.resolution)  ·  \(rate) fps\(badge)"
    }

    var body:some View {
        GeometryReader { geo in
            let layout = PhoneFinderLayout(safeSize:geo.size, top:geo.safeAreaInsets.top,
                                           bottom:geo.safeAreaInsets.bottom, fill:fill,
                                           leading:geo.safeAreaInsets.leading,trailing:geo.safeAreaInsets.trailing)
            ZStack {
                Color.black.ignoresSafeArea()
                if let session {
                    let w = layout.preview.width
                    let h = layout.preview.height
                    CameraPreview(session:session,fill:fill)
                        .frame(width:w,height:h).clipped()
                        .overlay {
                            if grid {
                                Path { path in
                                    for i in 1...2 {
                                        let x = w * CGFloat(i) / 3
                                        let y = h * CGFloat(i) / 3
                                        path.move(to:CGPoint(x:x,y:0))
                                        path.addLine(to:CGPoint(x:x,y:h))
                                        path.move(to:CGPoint(x:0,y:y))
                                        path.addLine(to:CGPoint(x:w,y:y))
                                    }
                                }.stroke(.white.opacity(0.55),lineWidth:0.7)
                            }
                        }
                        .position(x:layout.preview.midX,y:layout.preview.midY)
                } else {
                    VStack(spacing:14) {
                        if phone.working { ProgressView().tint(.white) }
                        Text(phone.status).multilineTextAlignment(.center)
                    }.padding()
                }
                if layout.landscape {
                    horizontalControls
                } else {
                    controls
                        .padding(.top,layout.toolbarInset)
                        .background(LinearGradient(colors:[.black.opacity(0.65),.clear,.clear,.black.opacity(0.65)],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
                }
            }
            .frame(width:geo.size.width,height:geo.size.height)
        }
        .buttonStyle(.plain).tint(.white)
        .foregroundStyle(.white).preferredColorScheme(.dark).interactiveDismissDisabled()
        .task(id:startSolo) {
            if startSolo {
                phone.closePreview()
                try? await phone.prepare(fps:fps,mode:.solo)
            } else if startWithPreview {
                try? await phone.prepare(fps:fps,mode:.preview)
            }
        }
        .onChange(of:phone.recording) { was,now in
            if was && !now { dismiss() }
        }
        .onDisappear { phone.closePreview() }
    }

    private var shutter:some View {
        Button {
            if phone.recording { phone.stop() }
            else if phone.preview != nil { startSolo = true }
        } label: {
            VStack(spacing:6) {
                ZStack {
                    Circle().stroke(.white,lineWidth:4).frame(width:70,height:70)
                    if phone.recording {
                        RoundedRectangle(cornerRadius:5).fill(.red).frame(width:30,height:30)
                    } else {
                        Circle().fill(.red).frame(width:58,height:58)
                    }
                }
                Text(phone.recording ? "停止本机录像" : "仅录本机").font(.caption.bold()).shadow(radius:3)
            }
        }
        .disabled(phone.working || session == nil || (startSolo && !phone.recording))
    }

    private func tool(_ symbol:String,_ label:String,selected:Bool = false,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.headline).frame(width:44,height:44)
                .foregroundStyle(selected ? Color.lime : .white)
                .background(.black.opacity(0.62),in:Circle())
        }.accessibilityLabel(label)
    }

    private var horizontalControls:some View {
        HStack(alignment:.center,spacing:8) {
            VStack {
                tool("chevron.left",phone.recording ? "收起取景，继续录像" : "关闭预览") { dismiss() }
                Spacer()
                tool("grid",grid ? "关闭网格" : "显示网格",selected:grid) { grid.toggle() }
                Spacer()
                tool(fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     fill ? "切回完整画面" : "铺满屏幕，仅裁切预览") { fill.toggle() }
            }
            Spacer()
            VStack {
                Text(recordingFormat).font(.caption.bold()).padding(.horizontal,12).frame(height:44)
                    .background(.black.opacity(0.62),in:Capsule())
                Spacer()
                shutter
                Spacer()
                Button { recorder.mark() } label:{
                    Label(String(recorder.trip?.markers.count ?? 0),systemImage:"flag")
                        .foregroundStyle(Color.lime).frame(minWidth:68,minHeight:44)
                        .background(.black.opacity(0.62),in:Capsule())
                }.disabled(!recorder.active || recorder.latest == nil).accessibilityLabel("标记此刻")
            }
        }
        .overlay {
            VStack {
                HStack(spacing:6) {
                    if let started = phone.started {
                        Circle().fill(.red).frame(width:9,height:9)
                        Text(phone.linkedRecording ? "联录中" : "本机录像")
                        Text(started,style:.timer).monospacedDigit().fixedSize()
                    } else { Text("手机取景") }
                }.padding(.horizontal,14).frame(height:38).background(.black.opacity(0.62),in:Capsule())
                Spacer()
                Text(phone.profile.lens + (fill ? " · 铺满" : " · 完整"))
                    .padding(.horizontal,14).frame(height:38).background(.black.opacity(0.62),in:Capsule())
            }.font(.subheadline.bold()).allowsHitTesting(false)
        }
        .padding(.horizontal,14).padding(.vertical,12)
    }

    private var controls:some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName:"chevron.down").font(.body.bold()).frame(width:44,height:44)
                        .background(.black.opacity(0.56),in:Circle())
                }.accessibilityLabel(phone.recording ? "收起取景，继续录像" : "关闭预览")
                Spacer()
                HStack(spacing:7) {
                    if let started = phone.started {
                        Circle().fill(.red).frame(width:9,height:9)
                        Text(started,style:.timer).monospacedDigit().fixedSize()
                    } else {
                        Text(recordingFormat)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }.font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal,14).padding(.vertical,7)
                    .background(.black.opacity(0.56),in:Capsule())
                Spacer()
                Button { grid.toggle() } label: {
                    Image(systemName:"grid").frame(width:44,height:44)
                        .background(.black.opacity(0.56),in:Circle())
                        .foregroundStyle(grid ? Color.lime : .white)
                }.accessibilityLabel(grid ? "关闭网格" : "显示网格")
            }.font(.headline).padding(.horizontal,12)
            Spacer()
            HStack(spacing:12) {
                Text(phone.profile.lens)
                Rectangle().fill(.white.opacity(0.35)).frame(width:1,height:16)
                Button { fill.toggle() } label: {
                    Label(fill ? "铺满" : "完整",systemImage:fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(minHeight:44)
                }.accessibilityLabel(fill ? "切回完整画面" : "铺满屏幕，仅裁切预览")
            }.font(.subheadline.weight(.medium)).padding(.horizontal,16)
                .background(.black.opacity(0.62),in:Capsule())
            shutter
            .padding(.top,6).padding(.bottom,12)
        }
    }
}

struct PhoneRow:View {
    @ObservedObject var phone:PhoneCapture
    @Binding var settings:Bool
    @EnvironmentObject var recorder:Recorder
    var body:some View {
        HStack(spacing:12) {
            Button { settings = true } label: {
                HStack {
                    Image(systemName:"iphone").font(.title2).foregroundStyle(Color.lime)
                    VStack(alignment:.leading,spacing:5) {
                        Text("iPhone · 车外机位").font(.headline)
                        Text(phone.profile.description).font(.caption).foregroundStyle(.secondary)
                        if phone.enabled || phone.recording || phone.working { Text(phone.status).font(.caption).foregroundStyle(phone.recording ? .red : Color.lime) }
                    }
                    Spacer()
                    Image(systemName:"chevron.right").font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if phone.recording {
                Button("停本机") { phone.stop() }.foregroundStyle(Color.red)
            } else {
                Toggle("本机联录",isOn:$phone.enabled).labelsHidden().tint(.lime)
                    .disabled(phone.locked || recorder.busy || recorder.filming)
            }
        }.padding(14).background(Color.tile,in:RoundedRectangle(cornerRadius:18))
    }
}

struct PhoneSettings:View {
    @ObservedObject var phone:PhoneCapture
    @EnvironmentObject var recorder:Recorder
    @Environment(\.dismiss) private var dismiss
    private enum FinderMode:String,Identifiable {
        case preview, recording
        var id:String { rawValue }
    }
    @State private var finder:FinderMode?
    private var locked:Bool { phone.locked || phone.preview != nil || recorder.busy || recorder.filming }
    private var p:PhoneProfile { phone.profile }
    private func setting<T>(_ key:WritableKeyPath<PhoneProfile,T>) -> Binding<T> {
        Binding(get:{phone.profile[keyPath:key]},set:{ value in
            var copy = p
            copy[keyPath:key] = value
            copy.scene = .custom
            phone.profile = copy
        })
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("跟随大疆联录",isOn:$phone.enabled).disabled(locked)
                    if phone.recording {
                        Button("全屏查看",systemImage:"viewfinder") {
                            finder = .recording
                        }
                        Button("仅停止本机录像",role:.destructive) { phone.stop() }
                    } else {
                        Button("仅录本机",systemImage:"record.circle") {
                            Task { try? await phone.prepare(fps:recorder.liveCamera.reading?.frameRate,mode:.solo) }
                        }.disabled(locked)
                        Button("取景预览",systemImage:"viewfinder") {
                            finder = .preview
                        }.disabled(locked)
                    }
                    HStack {
                        Text(phone.status).font(.footnote)
                        if let started = phone.started {
                            Text(started,style:.timer).monospacedDigit().foregroundStyle(Color.red)
                        }
                    }
                    TimelineView(.periodic(from:.now,by:5)) { _ in
                        if let bytes = phone.available {
                            Text("可用空间 " + ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) + (phone.hot ? " · 温度高" : ""))
                                .foregroundStyle(phone.hot || bytes < 1_000_000_000 ? Color.orange : .secondary)
                        }
                    }.font(.footnote)
                } footer: {
                    Text("仅录本机无需大疆，不会自动开始行程。联录时请先关闭预览，再从记录页开录或点「全部开录」。锁屏或切到后台会停止手机录像。")
                }
                Group {
                    presets
                    format
                    advanced
                }.disabled(locked)
                Section {
                    Text("视频和 UTC 时间文件保存在「文件 → 我的 iPhone → 途影轨迹 → 本机录像」。请在卸载前备份。可在「同步 → 本机录像」手动上传，行程同步不包含视频。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.tint(.lime).navigationTitle("iPhone 车外机位").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .fullScreenCover(item:$finder) { mode in
                FullScreenFinder(phone:phone,fps:recorder.liveCamera.reading?.frameRate,startWithPreview:mode == .preview)
            }
        }
    }

    private var presets:some View {
        Section("拍摄预设") {
            Picker("场景",selection:Binding(get:{p.scene},set:{ scene in
                var next = scene == .custom ? p : PhoneProfile.preset(scene)
                next.scene = scene
                next.ultra = p.ultra
                next.mic = p.mic
                next.hdr = p.hdr
                phone.profile = next
            })) {
                ForEach(PhoneProfile.Scene.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            ForEach(Array(phone.favorites.enumerated()),id:\.offset) { index, saved in
                HStack {
                    Button("预设 \(index+1) · " + saved.description) { phone.profile = saved }.buttonStyle(.borderless)
                    Spacer()
                    Button(role:.destructive) { phone.favorites.remove(at:index) } label: { Image(systemName:"trash") }.buttonStyle(.borderless)
                }
            }
            Button("收藏当前参数",systemImage:"plus.circle") { phone.favorites.append(p) }
                .disabled(phone.favorites.contains(p))
        }
    }

    private var format:some View {
        Section("镜头与录制") {
            if AVCaptureDevice.default(.builtInUltraWideCamera,for:.video,position:.back) != nil {
                Picker("后置镜头",selection:$phone.profile.ultra) {
                    Text("主摄").tag(false)
                    Text("超广角").tag(true)
                }.pickerStyle(.segmented)
            } else {
                LabeledContent("后置镜头",value:"主摄")
            }
            Picker("数码变焦",selection:setting(\.zoom)) {
                Text("1×").tag(1.0)
                Text("2×").tag(2.0)
            }
            Picker("分辨率",selection:setting(\.height)) {
                Text("720p").tag(720)
                Text("1080p").tag(1080)
                Text("4K").tag(2160)
            }
            Toggle("跟随主机位帧率",isOn:setting(\.follow))
            Picker(p.follow ? "备用帧率" : "帧率",selection:setting(\.fps)) {
                ForEach([24,25,30,60],id:\.self) { Text("\($0) fps").tag($0) }
            }
            Picker("防抖",selection:setting(\.stabilization)) {
                ForEach(PhoneProfile.Stabilizer.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            let hdrAvailable = RoadVideoFormat.supportsHDR(p,fps:p.rate(recorder.liveCamera.reading?.frameRate))
            Toggle("HDR 录像",isOn:$phone.profile.hdr)
                .disabled(!p.hdr && !hdrAvailable)
            Text(hdrAvailable ? (p.hdr ? "10 位 HLG · HEVC。途影剪辑时自动转为 SDR，原片保留 HDR。" : "开启后使用 10 位 HEVC，保留更多亮部细节。") : "当前镜头、帧率或防抖组合不支持 HDR，请调整后再试。")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("编码",selection:setting(\.hevc)) {
                Text("HEVC").tag(true)
                Text("H.264").tag(false)
            }.disabled(p.hdr)
            Toggle("麦克风",isOn:$phone.profile.mic)
        }
    }

    private var advanced:some View {
        Section("曝光与色彩") {
            Toggle("锁定开录时的焦点",isOn:setting(\.fixedFocus))
            Toggle("手动曝光",isOn:setting(\.manualExposure))
            if p.manualExposure {
                Picker("感光度",selection:setting(\.iso)) {
                    ForEach([50,100,200,400,800,1600],id:\.self) { Text("ISO \($0)").tag(Double($0)) }
                }
                Picker("快门",selection:setting(\.shutter)) {
                    ForEach([30,48,50,60,100,120,250,500],id:\.self) { Text("1/\($0) s").tag($0) }
                }
            } else {
                Text(String(format:"曝光补偿 %+.1f EV",p.bias))
                Slider(value:setting(\.bias),in:-2...2,step:0.1)
            }
            Picker("白平衡",selection:setting(\.kelvin)) {
                Text("自动").tag(0.0)
                ForEach([2800,3200,4000,4500,5000,5600,6500,7500],id:\.self) { Text("\($0) K").tag(Double($0)) }
            }
        }
    }
}
