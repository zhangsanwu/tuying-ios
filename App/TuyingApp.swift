import SwiftUI
import UIKit
import CoreLocation

extension Color {
    static let lime = Color(red: 0.83, green: 1, blue: 0.32)
    static let ink = Color(red: 0.042, green: 0.055, blue: 0.065)
    static let tile = Color(red: 0.098, green: 0.122, blue: 0.14)
}

func clock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    return String(format: "%02d:%02d:%02d", s/3600, s/60%60, s%60)
}

func km(_ meters: Double) -> String { String(format: "%.1f", meters / 1000) }

enum ScreenPreference:String,CaseIterable {
    case automatic = "自动旋转", landscape = "锁定横屏", portrait = "锁定竖屏"
    static let key = "screenOrientation"
    var mask:UIInterfaceOrientationMask {
        switch self {
        case .automatic: return .allButUpsideDown
        case .landscape: return .landscape
        case .portrait: return .portrait
        }
    }
}

@MainActor final class OrientationDelegate:NSObject,UIApplicationDelegate {
    func application(_ application:UIApplication, supportedInterfaceOrientationsFor window:UIWindow?) -> UIInterfaceOrientationMask {
        let saved = UserDefaults.standard.string(forKey:ScreenPreference.key) ?? ""
        return (ScreenPreference(rawValue:saved) ?? .automatic).mask
    }

    static func update(_ preference:ScreenPreference) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where:{ $0.activationState == .foregroundActive }) else { return }
        let root = scene.windows.first(where:{ $0.isKeyWindow })?.rootViewController
        root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        root?.presentedViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:preference.mask)) { _ in
            Task { @MainActor in
                Recorder.shared.message = "暂时无法切换方向，请检查系统方向锁定后重试。"
            }
        }
    }
}

@main
struct TuyingApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientationDelegate
    @AppStorage(ScreenPreference.key) private var direction:ScreenPreference = .automatic
    @StateObject private var tray = ActionTray()
    @StateObject private var maps = MapSettings()
    @StateObject private var recorder = Recorder.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    var body: some Scene {
        WindowGroup {
            TrailRoot()
                .onChange(of:direction) { _,next in OrientationDelegate.update(next) }
            .accessibilityHidden(tray.visible)
            .overlay { TrayLayer(tray:tray) }
            .environmentObject(tray)
            .onChange(of:recorder.tab) { _,_ in tray.close() }
            .preferredColorScheme(.dark)
            .tint(.lime)
            .environmentObject(recorder)
            .environmentObject(maps)
            .sheet(isPresented: $maps.showSetup) { MapSetup().environmentObject(maps) }
            .onOpenURL { url in
                if url.scheme == "tuyingtrail", url.host == "record" { recorder.tab = 0 }
            }
            .onAppear { recorder.opened(); recorder.resumeIfReady() }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .background { recorder.phone.backgrounded() }
                if newPhase == .active {
                    recorder.opened()
                    recorder.checkPermission()
                    recorder.resumeIfReady()
                    recorder.sendWaiting()
                }
            }
            .onChange(of: server) { _, _ in recorder.confirmServer(nil) }
            .task {
                while !Task.isCancelled {
                    recorder.sendWaiting()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .alert("途影轨迹", isPresented: Binding(get: { recorder.message != nil }, set: { if !$0 { recorder.message = nil } })) {
                Button("知道了") { recorder.message = nil }
            } message: { Text(recorder.message ?? "") }
            .sheet(item: $recorder.share) { item in
                ShareFiles(export: item).presentationDetents([.medium, .large])
            }
            .overlay { if recorder.preparing { ProgressView("正在生成 GPX").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        }
    }
}

private struct TrailRoot:View {
    @EnvironmentObject private var recorder:Recorder
    @Environment(\.verticalSizeClass) private var vertical
    var body:some View {
        let wide = vertical == .compact
        VStack(spacing:0) {
            HStack(spacing:0) {
                if wide { TrailTabs(selection:$recorder.tab,wide:true) }
                TabView(selection: $recorder.tab) {
                    RecordPage(camera: recorder.camera).toolbar(.hidden,for:.tabBar).tag(0)
                    HistoryPage().toolbar(.hidden,for:.tabBar).tag(1)
                    TransferPage().toolbar(.hidden,for:.tabBar).tag(2)
                    SettingsPage(camera:recorder.camera).toolbar(.hidden,for:.tabBar).tag(3)
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if !wide { TrailTabs(selection:$recorder.tab).fixedSize(horizontal:false,vertical:true) }
        }.background(Color.ink.ignoresSafeArea())
    }
}

private struct ShareFiles: UIViewControllerRepresentable {
    let export: Export
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: export.files, applicationActivities: nil)
        let folder = export.directory
        view.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
        return view
    }
    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}
}

struct ActionStyle: ButtonStyle {
    var bright = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:16,weight:.semibold)).frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(bright ? Color.black : Color.white)
            .background(bright ? Color.lime : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct RecordPage: View {
    @ObservedObject var camera: CameraLink
    @State private var modeSlot: CameraSlot?
    @EnvironmentObject private var maps: MapSettings
    @EnvironmentObject private var r: Recorder
    @State private var cameraSheet = false
    @State private var confirm = false
    @State private var namingMarks = false
    @State private var editingPlaces = false
    private var places: TripPlaces {
        guard let id = r.trip?.id else { return r.draft }
        return r.namedTrips[id] ?? TripPlaces()
    }
    @Environment(\.openURL) private var openURL

    @EnvironmentObject private var tray: ActionTray
    @StateObject private var preview = PreviewLocation()
    @Environment(\.scenePhase) private var phase
    @State private var showMenu = false
    @State private var expanded = false
    @State private var showFinder = false
    @Environment(\.verticalSizeClass) private var vertical

    private var idle:Bool { r.trip == nil && r.justSaved == nil && r.standby == nil && !r.requesting && !r.blocked }
    private func locate() {
        if idle && r.tab == 0 && phase == .active { preview.refresh() }
        else { preview.clear() }
    }

    private func options() {
        var rows = [
            TrayItem("mappin.and.ellipse","编辑起终点") { editingPlaces = true },
            TrayItem("flag","精彩标记") { namingMarks = true },
            TrayItem("antenna.radiowaves.left.and.right","相机连接") { cameraSheet = true },
            TrayItem("gearshape","相机设置") { r.tab = 3 }
        ]
        if let trip = r.trip {
            rows.append(TrayItem("stop.circle","结束行程",danger:true) {
                if r.trip?.id == trip.id { confirm = true }
            })
        }
        tray.show("行程操作", rows)
    }

    private var tripLabel: String {
        if r.blocked { return "记录已中断" }
        if r.requesting { return "等待授权" }
        if r.denied { return "需要精确定位" }
        if r.standby != nil { return "联动待命" }
        if r.justSaved != nil { return "行程已结束" }
        if r.active { return "行程记录中" }
        return r.trip == nil ? "行程未开始" : "行程已暂停"
    }

    var body: some View {
        GeometryReader { geo in
            if vertical == .compact {
                HStack(spacing:0) {
                    map
                    if !expanded {
                        landscapeDashboard
                            .frame(width:min(390,max(274,geo.size.width * 0.44)))
                    }
                }
            } else {
                portrait(height:geo.size.height)
            }
        }
        .background(LinearGradient(colors:[.tile,.ink],startPoint:.top,endPoint:.bottom))
        .onChange(of:vertical) { _,_ in expanded = false }
        .fullScreenCover(isPresented:$showFinder) {
            FullScreenFinder(phone:r.phone,fps:r.liveCamera.reading?.frameRate,startWithPreview:!r.phone.recording)
        }
        .onAppear { locate() }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            if ProcessInfo.processInfo.environment["TRAIL_CAPTURE"] == "menu" { options() }
        }
        #endif
        .onChange(of:idle) { _,_ in locate() }
        .onChange(of:phase) { _,_ in locate() }
        .onChange(of:r.tab) { _,_ in locate() }
        .onChange(of:showMenu) { _,open in
            if open { showMenu = false; options() }
        }
        .sheet(isPresented:$cameraSheet) {
            CameraPanel(camera:camera)
        }
        .sheet(item:$modeSlot) { slot in
            if let link = r.cameras.first(where:{ $0.slot == slot }) {
                ModePicker(camera:link).presentationDetents([.fraction(0.78),.large])
            }
        }
        .sheet(isPresented:$namingMarks) { MarkerNames() }
        .sheet(isPresented:$editingPlaces) { PlaceEditor(tripID:r.trip?.id,current:places) }
        .onChange(of:confirm) { _,open in
            guard open, let id = r.trip?.id else { confirm = false; return }
            confirm = false
            var rows:[TrayItem] = []
            if !r.uncertain || r.filming {
                rows.append(TrayItem("checkmark.circle",r.filming ? "全部停录并保存" : "结束并保存",danger:true) {
                    guard r.trip?.id == id else { return }
                    Task { if let error = await r.endJourney() { r.message = error } }
                })
            }
            if r.uncertain {
                rows.append(TrayItem("iphone","仅保存手机行程，请在机身确认录像状态") {
                    if r.trip?.id == id && !r.busy { r.finish() }
                })
            }
            tray.show("结束本次行程？",rows)
        }
    }

    private func portrait(height:CGFloat) -> some View {
        let compact = height < 664
        return ScrollView {
            VStack(spacing:0) {
                map.frame(height:max(178,height - (compact ? 355 : 405)))
                if let saved = r.justSaved {
                    savedView(saved)
                } else {
                    instrumentBar
                    Divider().padding(.horizontal,18)
                    if r.blocked {
                        Button("重试恢复") { r.restore() }.buttonStyle(ActionStyle()).padding()
                    } else {
                        TimelineView(.periodic(from:.now,by:1)) { tick in
                            let plan = r.shutterPlan
                            let focus = r.cameras.first { $0.slot == plan.focus }
                                ?? r.boundCameras.first ?? camera
                            VStack(spacing:0) {
                                CameraHeader(camera:focus,showPanel:$cameraSheet,modeSlot:$modeSlot,showMenu:$showMenu)
                                CaptureButtons(camera:focus,plan:plan,now:tick.date,compact:compact,showPanel:$cameraSheet)
                            }
                        }
                    }
                }
            }
        }.scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var landscapeDashboard:some View {
        if let saved = r.justSaved {
            ScrollView { savedView(saved) }
        } else if r.blocked {
            Button("重试恢复") { r.restore() }.buttonStyle(ActionStyle()).padding()
        } else {
            TimelineView(.periodic(from:.now,by:1)) { tick in
                let plan = r.shutterPlan
                let focus = r.cameras.first { $0.slot == plan.focus } ?? r.boundCameras.first ?? camera
                LandscapeDashboard(phone:r.phone,focus:focus,plan:plan,now:tick.date,
                                   fix:r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil } ?? (idle ? preview.fix : nil),
                                   label:tripLabel,panel:$cameraSheet,menu:$showMenu,finder:$showFinder,mode:$modeSlot)
            }
        }
    }

    private var map: some View {
        TrackMap(paths:r.justSaved?.preview ?? r.trip?.preview(maxPoints:1600) ?? [],
                 marks:r.trip?.markers ?? [],focus:r.latest ?? r.trip?.lastRecorded ?? (idle ? preview.fix : nil),
                 reset:r.recenter,interactive:true,completed:r.justSaved != nil)
            .id(r.justSaved?.id)
            .overlay(alignment:.top) {
                HStack(alignment:.top) {
                    if vertical == .compact {
                        Button { expanded.toggle() } label:{
                            Image(systemName:expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .frame(width:44,height:44).background(Color.ink.opacity(0.9),in:Circle())
                        }.accessibilityLabel(expanded ? "收起地图" : "展开地图")
                    } else {
                        Button { if r.justSaved == nil { showMenu = true } } label:{
                            VStack(alignment:.leading,spacing:3) {
                                HStack(spacing:7) {
                                    Circle().frame(width:9,height:9)
                                    Text(tripLabel).font(.subheadline.bold())
                                }.foregroundStyle(r.active || r.justSaved != nil ? Color.lime : r.trip == nil ? .white : .orange)
                                TimelineView(.periodic(from:.now,by:1)) { tick in
                                    Text(clock(r.justSaved?.seconds ?? r.trip?.elapsed(at:tick.date) ?? 0))
                                        .font(.system(size:31,weight:.bold,design:.rounded)).monospacedDigit()
                                }
                            }.padding(.horizontal,13).padding(.vertical,9)
                                .background(Color.tile.opacity(0.94),in:RoundedRectangle(cornerRadius:21))
                        }.buttonStyle(.plain).disabled(r.busy || r.requesting)
                    }
                    Spacer()
                    Button { if idle { preview.refresh(force:true) }; r.recenter += 1 } label: {
                        Image(systemName:"location").frame(width:46,height:46).background(Color.ink.opacity(0.9),in:Circle()).overlay(Circle().stroke(.white.opacity(0.2)))
                    }.tint(.white).accessibilityLabel("回到当前位置").disabled(!idle && r.latest == nil && r.trip?.lastRecorded == nil)
                }.padding(14)
            }
            .overlay(alignment:.bottomTrailing) {
                if idle && preview.fix == nil {
                    Text(preview.note).font(.caption).padding(7).background(.black.opacity(0.68),in:Capsule()).padding(12)
                } else if r.active {
                    TimelineView(.periodic(from:.now,by:2)) { tick in
                        let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil }
                        Text(recent.map { (r.isParked ? "停车 · " : "") + "GPS ±\(Int(ceil($0.accuracy))) m" } ?? "等待定位")
                            .font(.caption).padding(7).background(.regularMaterial,in:Capsule())
                    }.padding(.bottom,16).padding(.trailing,12)
                }
            }
    }

    private var instrumentBar: some View {
        TimelineView(.periodic(from:.now,by:1)) { tick in
            let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil }
            let display = recent ?? (idle ? preview.fix : nil)
            HStack(spacing:0) {
                metric("road.lanes",km(r.trip?.meters ?? 0),"km")
                Divider().frame(height:20)
                metric("speedometer",display?.speed.map { String(format:"%.0f",$0*3.6) } ?? "—","km/h")
                Divider().frame(height:20)
                metric("mountain.2",display?.altitude.map { String(format:"%.0f",$0) } ?? "—","m")
            }.frame(height:48)
        }
    }

    private func metric(_ icon:String,_ value:String,_ unit:String) -> some View {
        HStack(spacing:5) {
            Image(systemName:icon)
            Text(value).font(.headline).monospacedDigit()
            Text(unit).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func savedView(_ item:Summary) -> some View {
        VStack(spacing:14) {
            HStack {
                metric("road.lanes",km(item.meters),"km")
                metric("clock",clock(item.seconds),"")
                metric("flag",String(item.marks),"个标记")
            }
            Image(systemName:"checkmark.circle").font(.system(size:70)).foregroundStyle(Color.lime)
            Text("行程已保存").font(.title.bold())
            Text("已保存到本机").foregroundStyle(.secondary)
            Button("查看行程") { r.detailID = item.id; r.tab = 1 }.buttonStyle(ActionStyle())
            Button("开始新行程") { r.justSaved = nil; r.opened() }.frame(minHeight:44)
        }.padding(18)
    }
}

private struct MarkerNames: View {
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var names: [Int: String] = [:]
    var body: some View {
        NavigationStack {
            List {
                if recorder.trip?.markers.isEmpty != false {
                    Text("暂无精彩标记，行程记录中可点旗帜添加。")
                } else if recorder.active { Text("暂停行程后可编辑标记名称。") }
                if let trip = recorder.trip {
                    ForEach(trip.markers.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(clock(trip.markerOffsets[i])).font(.caption).foregroundStyle(.secondary)
                            TextField("精彩标记 \(i+1)", text: Binding(
                                get: { names[i] ?? trip.labels[i] ?? "" },
                                set: { names[i] = String($0.unicodeScalars.prefix(32)) }))
                        }.disabled(recorder.active)
                    }
                }
            }
            .navigationTitle("精彩标记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        for (index, name) in names { recorder.labelMarker(index, name: name) }
                        dismiss()
                    }.disabled(recorder.active)
                }
            }
        }
    }
}

struct TrayItem: Identifiable {
    let id = UUID()
    let icon:String
    let title:String
    let danger:Bool
    let run:() -> Void
    init(_ icon:String,_ title:String,danger:Bool = false,run:@escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.danger = danger
        self.run = run
    }
}

@MainActor final class ActionTray: ObservableObject {
    @Published private(set) var rows:[TrayItem] = []
    private(set) var title = ""
    var visible:Bool { !rows.isEmpty }
    func show(_ name:String,_ items:[TrayItem]) {
        title = name
        rows = items
    }
    func close() { rows = [] }
}

private struct TrayLayer: View {
    @ObservedObject var tray:ActionTray
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        GeometryReader { geo in
            if tray.visible {
                Color.black.opacity(0.52).ignoresSafeArea()
                    .onTapGesture { tray.close() }.accessibilityHidden(true)
                VStack(spacing:0) {
                    Spacer(minLength:0)
                    ViewThatFits(in:.vertical) {
                        choices.fixedSize(horizontal:false,vertical:true)
                        ScrollView { choices }
                    }
                    .background(LinearGradient(colors:[Color(red:0.145,green:0.161,blue:0.188),Color(red:0.075,green:0.094,blue:0.125)],startPoint:.top,endPoint:.bottom)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius:30,topTrailingRadius:30))
                        .ignoresSafeArea(edges:.bottom))
                }.accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { tray.close() }
                    .transition(reduce ? .opacity : .move(edge:.bottom))
            }
        }.allowsHitTesting(tray.visible)
            .animation(reduce ? nil : .easeOut(duration:0.2),value:tray.visible)
    }

    private var choices:some View {
        VStack(spacing:10) {
            Capsule().fill(.white.opacity(0.32)).frame(width:42,height:5)
            Text(tray.title).font(.title3.bold()).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.vertical,9).accessibilityAddTraits(.isHeader)
            ForEach(tray.rows) { row in
                Button {
                    tray.close()
                    row.run()
                } label: {
                    HStack(spacing:13) {
                        Image(systemName:row.icon).frame(width:23)
                            .foregroundStyle(row.danger ? Color.red : .lime)
                        Text(row.title).multilineTextAlignment(.leading)
                        Spacer()
                        if !row.danger { Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
                    }.padding(.horizontal,16).frame(minHeight:51)
                        .foregroundStyle(row.danger ? Color.red : Color.white)
                        .background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:14))
                }
            }
            Button("取消") { tray.close() }.frame(maxWidth:.infinity,minHeight:50)
        }.font(.body.weight(.medium)).buttonStyle(.plain).padding(.horizontal,20).padding(.vertical,12)
    }
}

private struct TrailTabs: View {
    @Binding var selection:Int
    var wide = false
    private let icons = ["location","map","cloud","gearshape"]
    private let names = ["记录","行程","同步","设置"]
    var body:some View {
        let layout = wide ? AnyLayout(VStackLayout(spacing:2)) : AnyLayout(HStackLayout(spacing:0))
        layout {
            ForEach(names.indices,id:\.self) { index in
                let active = index == selection
                Button { selection = index } label:{
                    VStack(spacing:4) {
                        Image(systemName:icons[index]).font(.system(size:20,weight:.medium))
                        Text(names[index]).font(.caption.bold())
                    }.frame(width:wide ? 48 : nil).frame(maxWidth:wide ? nil : .infinity,minHeight:wide ? 51 : 56)
                        .foregroundStyle(active ? Color.lime : .white)
                        .background(active ? Color.ink : Color.clear,in:Capsule())
                        .contentShape(Rectangle())
                }.accessibilityAddTraits(active ? .isSelected : [])
            }
        }.buttonStyle(.plain).padding(3)
            .background(LinearGradient(colors:[Color(white:0.18),.tile],startPoint:.leading,endPoint:.trailing),in:Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.25)))
            .padding(.horizontal,wide ? 6 : 11).padding(.vertical,4)
            .background(Color.ink)
    }
}

// A single foreground fix. This manager cannot append a trip or feed the camera.
@MainActor private final class PreviewLocation:NSObject,ObservableObject,CLLocationManagerDelegate {
    @Published private(set) var fix:Fix?
    @Published private(set) var note = "尚未定位"
    private var manager:CLLocationManager?
    func clear() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        fix = nil
        note = "尚未定位"
    }
    func refresh(force:Bool = false) {
        if !force && manager != nil { return }
        clear()
        let gps = CLLocationManager()
        guard [.authorizedAlways,.authorizedWhenInUse].contains(gps.authorizationStatus) else {
            note = "尚未授权定位"
            return
        }
        manager = gps
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        note = "正在定位…"
        gps.requestLocation()
    }
    func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {
        guard self.manager === manager else { return }
        clear()
        guard let p = locations.last, p.horizontalAccuracy >= 0,
              abs(p.timestamp.timeIntervalSinceNow) < 45 else { note = "点右上角重新定位"; return }
        fix = Fix(lat:p.coordinate.latitude,lon:p.coordinate.longitude,date:p.timestamp,accuracy:p.horizontalAccuracy,
                  altitude:p.verticalAccuracy >= 0 ? p.altitude : nil,speed:p.speed >= 0 ? p.speed : nil)
    }
    func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) {
        guard self.manager === manager else { return }
        clear()
        note = "定位失败，点右上角重试"
    }
}
