import AVFoundation
import SwiftUI

private final class Viewfinder:UIView {
    override class var layerClass:AnyClass { AVCaptureVideoPreviewLayer.self }
    var video:AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
private struct CameraPreview:UIViewRepresentable {
    let session:AVCaptureSession
    func makeUIView(context:Context) -> Viewfinder {
        let view = Viewfinder()
        view.video.videoGravity = .resizeAspect
        view.video.session = session
        if let c = view.video.connection {
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
        }
        return view
    }
    func updateUIView(_ view:Viewfinder,context:Context) {}
    static func dismantleUIView(_ view:Viewfinder,coordinator:Void) { view.video.session = nil }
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
                    if let session = phone.preview {
                        CameraPreview(session:session).frame(height:310).listRowBackground(Color.black)
                        Button("关闭预览，调整参数") { phone.closePreview() }
                    } else if phone.recording {
                        if let live = phone.recordingPreview {
                            CameraPreview(session:live).frame(height:310).listRowBackground(Color.black)
                        }
                        Button("仅停止本机录像",role:.destructive) { phone.stop() }
                    } else {
                        Button("仅录本机",systemImage:"record.circle") {
                            Task { try? await phone.prepare(fps:recorder.liveCamera.reading?.frameRate,mode:.solo) }
                        }.disabled(locked)
                        Button("取景预览",systemImage:"viewfinder") {
                            Task { try? await phone.prepare(fps:recorder.liveCamera.reading?.frameRate,mode:.preview) }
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
                    Text("视频和 UTC 时间文件保存在「文件 → 我的 iPhone → 途影轨迹 → 本机录像」。请在卸载前备份。行程同步不包含视频。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.tint(.lime).navigationTitle("iPhone 车外机位").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onDisappear { phone.closePreview() }
        }
    }

    private var presets:some View {
        Section("拍摄预设") {
            Picker("场景",selection:Binding(get:{p.scene},set:{ scene in
                var next = scene == .custom ? p : PhoneProfile.preset(scene)
                next.scene = scene
                next.ultra = p.ultra
                next.mic = p.mic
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
            Picker("编码",selection:setting(\.hevc)) {
                Text("HEVC").tag(true)
                Text("H.264").tag(false)
            }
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
