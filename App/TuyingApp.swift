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
                SettingsPage().tabItem { Label("设置", systemImage: "gearshape") }.tag(3)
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

    var status: String {
        if r.blocked { return "记录已中断" }
        if r.requesting { return "等待授权" }
        if r.denied { return "需要精确定位" }
        if r.linked && !camera.ready { return "蓝牙断连" }
        if camera.ready && camera.recording { return "录像中" }
        if r.standby != nil { return r.cameraStatus ?? "待命" }
        if camera.ready && r.trip == nil { return "相机已连接" }
        if camera.connecting { return "连接中" }
        if r.active { return r.latest == nil ? "定位中" : "记录中" }
        return r.trip == nil ? "准备出发" : "已暂停"
    }

    var body: some View {
        VStack(spacing: 0) {
            TrackMap(paths: r.trip?.preview(maxPoints: 1600) ?? [], marks: r.trip?.markers ?? [],
                     focus: r.latest ?? r.trip?.lastRecorded, reset: r.recenter, interactive: true)
                .overlay(alignment: .top) {
                    HStack {
                        HStack(spacing: 9) {
                            Circle().fill(camera.ready && camera.recording ? Color.red : Color.lime).frame(width: 10, height: 10).shadow(color: .lime.opacity(0.55), radius: 5)
                            Text(status).font(.headline).foregroundStyle(camera.ready && camera.recording ? Color.white : Color.lime)
                        }.padding(.horizontal, 16).frame(height: 46).background(.ultraThinMaterial, in: Capsule())
                        Spacer()
                        if !maps.usingAMap && !r.active {
                            Button("启用高德") { maps.showSetup = true }
                                .font(.subheadline).padding(.horizontal, 12).frame(height: 44)
                                .background(.regularMaterial, in: Capsule())
                        }
                        Button { r.recenter += 1 } label: {
                            Image(systemName: "location").frame(width: 46, height: 46).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("回到当前位置").tint(.white).disabled(r.trip?.lastRecorded == nil)
                    }.padding()
                }
                .overlay(alignment: .bottomLeading) {
                    if !r.blocked && !camera.ready && (r.trip == nil || r.linked) {
                        Button { cameraSheet = true } label: {
                            Label(r.standby != nil ? "联动设置" : (r.cameraStatus ?? "相机联动"),
                                  systemImage: r.cameraStatus == "录像中" ? "video.fill" : "video")
                                .font(.subheadline.bold()).padding(.horizontal, 14).frame(height: 44)
                                .background(.regularMaterial, in: Capsule())
                        }.padding(.leading, 14).padding(.bottom, 30).disabled(r.requesting)
                    }
                }
                .sheet(isPresented: $cameraSheet) {
                    CameraPanel(camera: r.camera).presentationDetents([.medium, .large])
                }
                .overlay(alignment: .bottomTrailing) {
                    if r.active {
                        TimelineView(.periodic(from: .now, by: 2)) { tick in
                            let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) <= 10 ? $0 : nil }
                            Text(recent.map { "定位 ±\(Int(ceil($0.accuracy))) 米" } ?? "等待定位")
                                .font(.caption.monospacedDigit()).padding(8)
                                .background(.regularMaterial, in: Capsule())
                        }.padding(.trailing, 12).padding(.bottom, 36)
                    }
                }
            VStack(spacing: 11) {
                Capsule().fill(.secondary).frame(width: 45, height: 4)
                if useCamera {
                    CameraHeader(camera:camera, showPanel:$cameraSheet, showModes:$showModes)
                }
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let recent = r.latest.flatMap { tick.date.timeIntervalSince($0.date) < 10 ? $0 : nil }
                    VStack(spacing: 10) {
                        Text(clock(r.trip?.elapsed(at: tick.date) ?? 0))
                            .font(.system(size: 49, weight: .bold, design: .rounded)).monospacedDigit()
                        HStack(spacing: 0) {
                            metric("里程 km", km(r.trip?.meters ?? 0))
                            Divider().frame(height: 42)
                            metric("时速 km/h", recent?.speed.map { String(format: "%.0f", $0 * 3.6) } ?? "—")
                            Divider().frame(height: 42)
                            metric("海拔 m", recent?.altitude.map { String(format: "%.0f", $0) } ?? "—")
                        }
                    }
                }
                if !r.active && !r.blocked && !useCamera {
                    if let trip = r.trip, !trip.markers.isEmpty {
                        Button { namingMarks = true } label: {
                            Label("编辑精彩标记 · \(trip.markers.count)", systemImage: "flag")
                        }.font(.subheadline)
                    }
                    Button { editingPlaces = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "mappin.and.ellipse")
                            Text(places.empty ? "起点和终点" : places.title).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(places.empty ? "选填" : "编辑").font(.subheadline).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }.padding(.horizontal, 16).frame(minHeight: 50)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain).disabled(r.requesting)
                }
                if r.blocked {
                    Button("重试恢复") { r.restore() }.buttonStyle(ActionStyle())
                } else if useCamera {
                    CaptureButtons(camera: camera, confirm:$confirm, places:$editingPlaces)
                } else if r.standby != nil {
                    Button("退出待命") { r.camera.close() }.buttonStyle(ActionStyle(bright: false))
                } else if r.active {
                    HStack(spacing: 12) {
                        Button { r.pause() } label: { Label("暂停", systemImage: "pause.fill") }.buttonStyle(ActionStyle())
                        Button { r.mark() } label: {
                            let count = r.trip?.markers.count ?? 0
                            Label(count == 0 ? "标记" : "标记 \(count)", systemImage: "flag")
                        }.buttonStyle(ActionStyle(bright: false)).frame(maxWidth: 136)
                    }
                } else {
                    HStack {
                        Button {
                            if r.denied, let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            else { r.request() }
                        } label: {
                            Label(r.denied ? "定位设置" : (r.trip == nil ? "开始记录" : "继续记录"), systemImage: "play.fill")
                        }.buttonStyle(ActionStyle()).disabled(r.requesting)
                        if r.trip != nil {
                            Button("结束") { confirm = true }.buttonStyle(ActionStyle(bright: false)).frame(maxWidth: 110)
                        }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 10)
            .background(LinearGradient(colors: [.tile, .ink], startPoint: .top, endPoint: .bottom))
        }
        .background(Color.ink)
        .sheet(isPresented: $showModes) { ModePicker(camera:camera).presentationDetents([.fraction(0.78),.large]) }
        .sheet(isPresented: $namingMarks) { MarkerNames() }
        .sheet(isPresented: $editingPlaces) {
            PlaceEditor(tripID: r.trip?.id, current: places)
        }
        .confirmationDialog("结束本次行程并保存？", isPresented: $confirm, titleVisibility: .visible) {
            Button(r.linked && camera.recording ? "停止录像并保存" : "结束并保存") {
                Task { if let error = await r.endJourney() { r.message = error } }
            }
            if r.linked && (!camera.fresh || camera.reading?.idle != true) {
                Button("仅保存行程，机身需自行停录") { r.finish() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var useCamera: Bool {
        !r.blocked && (camera.ready || r.linked) && (r.linked || r.trip == nil)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 7) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
        }.frame(maxWidth: .infinity)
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
