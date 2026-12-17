import SwiftUI
import UIKit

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

@main
struct TuyingApp: App {
    @StateObject private var maps = MapSettings()
    @StateObject private var recorder = Recorder.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    var body: some Scene {
        WindowGroup {
            TabView(selection: $recorder.tab) {
                RecordPage(camera: recorder.camera).tabItem { Label("记录", systemImage: "location.fill") }.tag(0)
                HistoryPage().tabItem { Label("行程", systemImage: "map") }.tag(1)
                TransferPage().tabItem { Label("同步", systemImage: "cloud") }.tag(2)
                SettingsPage(camera:recorder.camera).tabItem { Label("设置", systemImage: "gearshape") }.tag(3)
            }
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
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(bright ? Color.black : Color.white)
            .background(bright ? Color.lime : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct RecordPage: View {
    @ObservedObject var camera: CameraLink
    @State private var showModes = false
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

    @State private var showMenu = false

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
            let compact = geo.size.height < 660
            ScrollView {
                VStack(spacing:0) {
                    map.frame(height:max(190,geo.size.height - (compact ? 362 : 410)))
                    if let saved = r.justSaved {
                        savedView(saved)
                    } else {
                        instrumentBar
                        Divider().padding(.horizontal,18)
                        if r.blocked {
                            Button("重试恢复") { r.restore() }.buttonStyle(ActionStyle()).padding()
                        } else {
                            CameraHeader(camera:camera,showPanel:$cameraSheet,showModes:$showModes,showMenu:$showMenu)
                            CaptureButtons(camera:camera,compact:compact,showPanel:$cameraSheet)
                        }
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
        .background(LinearGradient(colors:[.tile,.ink],startPoint:.top,endPoint:.bottom))
        .sheet(isPresented:$cameraSheet) {
            CameraPanel(camera:camera).presentationDetents([.fraction(camera.ready ? 0.8 : 0.65),.large])
        }
        .sheet(isPresented:$showModes) { ModePicker(camera:camera).presentationDetents([.fraction(0.78),.large]) }
        .sheet(isPresented:$namingMarks) { MarkerNames() }
        .sheet(isPresented:$editingPlaces) { PlaceEditor(tripID:r.trip?.id,current:places) }
        .confirmationDialog("行程操作",isPresented:$showMenu,titleVisibility:.visible) {
            Button("编辑起终点") { editingPlaces = true }
            if let trip = r.trip, !trip.markers.isEmpty {
                Button("精彩标记 · \(trip.markers.count)") { namingMarks = true }
            }
            Button("相机设置") { cameraSheet = true }
            if r.trip != nil {
                Button("结束行程",role:.destructive) { confirm = true }
            }
            Button("取消",role:.cancel) {}
        }
        .confirmationDialog("结束本次行程？",isPresented:$confirm,titleVisibility:.visible) {
            if (r.linked && !camera.fresh) || (!camera.fresh && camera.recording) {
                Button("仅保存手机行程，请在机身确认录像状态") { r.finish() }
            } else {
                Button(camera.ready && camera.recording ? "停止录像并保存" : "结束并保存") {
                    Task { if let error = await r.endJourney() { r.message = error } }
                }
                if r.linked && !camera.recording && camera.reading?.idle != true {
                    Button("仅保存手机行程") { r.finish() }
                }
            }
            Button("取消",role:.cancel) {}
        }
    }

    private var map: some View {
        TrackMap(paths:r.justSaved?.preview ?? r.trip?.preview(maxPoints:1600) ?? [],
                 marks:r.trip?.markers ?? [],focus:r.latest ?? r.trip?.lastRecorded,
                 reset:r.recenter,interactive:true,completed:r.justSaved != nil)
            .id(r.justSaved?.id)
            .overlay(alignment:.top) {
                HStack(alignment:.top) {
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
                            .background(Color.ink.opacity(0.84),in:RoundedRectangle(cornerRadius:21))
                    }.buttonStyle(.plain).disabled(r.busy || r.requesting)
                    Spacer()
                    Button { r.recenter += 1 } label: {
                        Image(systemName:"location").frame(width:46,height:46).background(.regularMaterial,in:Circle())
                    }.tint(.white).accessibilityLabel("回到当前位置").disabled(r.latest == nil && r.trip?.lastRecorded == nil)
                }.padding(14)
            }
            .overlay(alignment:.bottomTrailing) {
                if r.active {
                    TimelineView(.periodic(from:.now,by:2)) { tick in
                        let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil }
                        Text(recent.map { "GPS ±\(Int(ceil($0.accuracy))) m" } ?? "等待定位")
                            .font(.caption).padding(7).background(.regularMaterial,in:Capsule())
                    }.padding(.bottom,16).padding(.trailing,12)
                }
            }
    }

    private var instrumentBar: some View {
        TimelineView(.periodic(from:.now,by:1)) { tick in
            let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil }
            HStack(spacing:0) {
                metric("road.lanes",km(r.trip?.meters ?? 0),"km")
                Divider().frame(height:20)
                metric("speedometer",recent?.speed.map { String(format:"%.0f",$0*3.6) } ?? "—","km/h")
                Divider().frame(height:20)
                metric("mountain.2",recent?.altitude.map { String(format:"%.0f",$0) } ?? "—","m")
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
                if let trip = recorder.trip {
                    ForEach(trip.markers.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(trip.markers[i].date, style: .time).font(.caption).foregroundStyle(.secondary)
                            TextField("精彩标记 \(i+1)", text: Binding(
                                get: { names[i] ?? trip.labels[i] ?? "" },
                                set: { names[i] = String($0.unicodeScalars.prefix(32)) }))
                        }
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
