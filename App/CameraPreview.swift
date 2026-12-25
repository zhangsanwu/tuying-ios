import SwiftUI
import AVFoundation

@MainActor
private final class PreviewController: ObservableObject {
    enum State { case setup, loading(String), playing(String), error(String) }
    @Published private(set) var state: State = .setup
    @Published private(set) var slot: CameraSlot?
    private(set) var layer = AVSampleBufferDisplayLayer()
    private var transport: PreviewTransport?
    private var generation = UUID()

    func select(_ slot: CameraSlot?) {
        stop()
        self.slot = slot
    }
    func start() {
        guard slot != nil else { return }
        stop()
        layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        state = .loading("正在检查相机热点…")
        let current = generation
        let key = "osmo.network.client"
        let id: String
        if let client = UserDefaults.standard.string(forKey:key), client.utf8.count == 32 {
            id = client
        } else {
            id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            UserDefaults.standard.set(id,forKey:key)
        }
        let feed = PreviewTransport(renderer:layer.sampleBufferRenderer) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, current == self.generation else { return }
                switch event {
                case .progress(let note): self.state = .loading(note)
                case .frame(let size): self.state = .playing(size)
                case .failed(let note): self.state = .error(note)
                }
            }
        }
        transport = feed
        feed.start(client:id)
    }
    func stop() {
        generation = UUID()
        transport?.stop()
        transport = nil
        state = .setup
    }
    deinit { transport?.stop() }
}

private struct PreviewSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    final class Surface: UIView {
        var video: AVSampleBufferDisplayLayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let video { layer.addSublayer(video) }
                setNeedsLayout()
            }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video?.frame = bounds
            CATransaction.commit()
        }
    }
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        if view.video !== layer { view.video = layer }
    }
}

struct CameraPreviewArea<MapContent: View>: View {
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.scenePhase) private var scene
    @StateObject private var control = PreviewController()
    @Binding var showCameras: Bool
    let map: MapContent

    var body: some View {
        Group {
            if let slot = control.slot, let camera = recorder.cameras.first(where:{ $0.slot == slot }) {
                PreviewPanel(camera:camera,control:control)
            } else {
                map.overlay(alignment:.bottomLeading) {
                    if recorder.justSaved == nil {
                        Button {
                            if let first = recorder.boundCameras.first(where:{ $0.ready }) ?? recorder.boundCameras.first {
                                control.select(first.slot)
                            } else { showCameras = true }
                        } label: {
                            Label("实时预览",systemImage:"viewfinder")
                                .font(.subheadline.bold()).padding(.horizontal,14).frame(minHeight:44)
                                .foregroundStyle(Color.lime).background(Color.ink.opacity(0.9),in:Capsule())
                        }.padding(.leading,14).padding(.bottom,28)
                    }
                }
            }
        }
        .onChange(of:scene) { _, value in if value == .background { control.stop() } }
        .onChange(of:recorder.tab) { _, value in if value != 0 { control.select(nil) } }
        .onChange(of:recorder.justSaved?.id) { _, _ in control.select(nil) }
        .onChange(of:showCameras) { _, open in if open { control.select(nil) } }
        .onDisappear { control.stop() }
    }
}

private struct PreviewPanel: View {
    @ObservedObject var camera: CameraLink
    @ObservedObject var control: PreviewController
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:4) {
                ForEach(recorder.boundCameras,id:\.slot) { link in
                    let selected = link.slot == control.slot
                    Button { if !selected { control.select(link.slot) } } label: {
                        Text(link.slot.rawValue).font(.headline)
                            .foregroundStyle(selected ? .black : .white)
                            .frame(width:40,height:32)
                            .background(selected ? Color.lime : Color.tile,in:Capsule())
                            .frame(minHeight:44)
                    }.accessibilityLabel(link.title)
                }
                Spacer()
                Button { control.select(nil) } label: {
                    Label("地图",systemImage:"map").font(.subheadline.bold()).frame(minHeight:44)
                }.accessibilityLabel("关闭预览，返回地图")
            }.padding(.horizontal,14)
            ZStack {
                Color.black
                PreviewSurface(layer:control.layer).allowsHitTesting(false)
                switch control.state {
                case .setup: instructions(nil)
                case .error(let error): instructions(error)
                case .loading(let note):
                    Color.black
                    VStack(spacing:8) {
                        ProgressView()
                        Text(note).font(.subheadline)
                        Button("取消预览") { control.stop() }.frame(minHeight:44)
                    }
                case .playing(let size):
                    VStack {
                        HStack {
                            Label(size,systemImage:"video.fill")
                            Spacer()
                            Button("停止预览") { control.stop() }.foregroundStyle(.white)
                        }.font(.caption.bold()).padding(.horizontal,14).frame(height:44)
                            .background(LinearGradient(colors:[.black.opacity(0.8),.clear],startPoint:.top,endPoint:.bottom))
                        Spacer()
                    }
                }
            }.clipped()
            HStack {
                Text(camera.title).lineLimit(1)
                Spacer()
                Text(camera.fresh ? (camera.recording ? "蓝牙 · 录像中" : "蓝牙已连接") : "蓝牙状态待确认")
                    .foregroundStyle(camera.fresh ? Color.lime : Color.orange)
            }.font(.caption.bold()).padding(.horizontal,14).frame(height:28)
        }
        .background(Color.ink)
        .onChange(of:camera.bound) { _, value in if value == nil { control.select(nil) } }
        .onChange(of:camera.networkPhase) { _, phase in if phase.active { control.select(nil) } }
    }

    private func instructions(_ error: String?) -> some View {
        ScrollView {
            VStack(spacing:9) {
                Text(error == nil ? "连接 \(camera.slot.rawValue) 机位的 Wi-Fi" : "预览未连接")
                    .font(.headline)
                Text(error ?? "在相机「系统设置 → 无线连接 → 无线信息」查看热点。在 iPhone「设置 → Wi-Fi」连上该热点，再返回这里。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    if scene == .active && !camera.networkPhase.active { control.start() }
                } label: {
                    Text(error == nil ? "已连接 \(camera.slot.rawValue) 热点，开始预览" : "已核对热点，重试")
                        .font(.subheadline.bold()).foregroundStyle(.black)
                        .frame(maxWidth:.infinity,minHeight:44).background(Color.lime,in:Capsule())
                }.disabled(camera.networkPhase.active)
                Text("实验功能 · 仅显示当前热点的画面，机位需手动核对。下方录像按钮仍按原多机位设置执行。")
                    .font(.caption).foregroundStyle(.secondary)
            }.multilineTextAlignment(.center).padding(.horizontal,22).padding(.vertical,12)
        }.background(Color.black).scrollBounceBehavior(.basedOnSize)
    }
}
