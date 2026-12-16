import SwiftUI
import UIKit

struct CameraHeader: View {
    @ObservedObject var camera: CameraLink
    @Binding var showPanel: Bool
    @Binding var showModes: Bool
    @EnvironmentObject private var recorder: Recorder

    var body: some View {
        HStack(spacing: 12) {
            Button { showPanel = true } label: {
                Image(systemName: "camera.fill").font(.title2)
                    .frame(width:54,height:44).background(Color.black.opacity(0.42),in: RoundedRectangle(cornerRadius:11))
            }.accessibilityLabel("相机设置")
            VStack(alignment: .leading, spacing: 5) {
                Button { showPanel = true } label: {
                    HStack {
                        Text("Action 5 Pro").font(.headline)
                        Spacer()
                        if let battery = camera.reading?.battery {
                            Image(systemName: "battery.75").foregroundStyle(battery <= 20 ? Color.orange : Color.lime)
                            Text("\(battery)%").monospacedDigit()
                        }
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing:12) {
                    let mode = camera.reading?.mode
                    Button { showModes = true } label: {
                        HStack(spacing:6) {
                            Image(systemName:mode?.icon ?? "video")
                            Text(mode?.name ?? "切换模式")
                            if camera.canSwitch { Image(systemName:"chevron.down").font(.caption2.bold()) }
                        }.padding(.horizontal,11).frame(height:30)
                            .foregroundStyle(Color.black).background(Color.lime,in:Capsule())
                    }.disabled(!camera.canSwitch || recorder.busy)
                    Text(camera.reading?.format ?? "重连中").foregroundStyle(.secondary)
                }.font(.subheadline.weight(.medium))
            }
        }.buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.72)
    }
}

struct CaptureButtons: View {
    @ObservedObject var camera: CameraLink
    @Binding var confirm: Bool
    @Binding var places: Bool
    @EnvironmentObject private var r: Recorder
    @Environment(\.openURL) private var openURL

    private var photo: Bool { camera.reading?.mode == .photo }
    private var action: CameraCommand { camera.recording ? .stop : (photo ? .photo : .start) }
    private var title: String {
        if let pending = camera.pending { return pending.label }
        if !camera.ready { return "正在重连" }
        if camera.recording { return "停止录像" }
        if photo { return "拍照" }
        return r.trip == nil ? "开始录像" : "继续录像"
    }
    private var detail: String {
        if !camera.ready { return "蓝牙断开，等待重连" }
        if let warning = camera.reading?.warning { return warning }
        if r.requesting { return "等待精确定位授权" }
        if r.denied { return "请在设置中开启精确定位" }
        if r.standby != nil { return "已待命 · 可按机身录像键" }
        if !r.linked {
            if camera.recording { return "相机已在录像，手机未记录行程" }
            if photo { return "拍照不会启动行程" }
            return camera.pushOnRecord ? "开录后自动记录行程并推送 GPS" : "开录后仅记录行程，不推送 GPS"
        }
        if !r.active { return "行程已暂停" }
        if camera.gpsSharing { return camera.gpsStatus + " · 行程记录中" }
        return "行程记录中 · 未推送 GPS"
    }
    private var allowed: Bool {
        guard let reading = camera.reading, camera.ready, !r.busy, !r.requesting else { return false }
        if action == .start && (r.denied || (r.trip != nil && !r.active)) { return false }
        return action.allowed(reading,recording:camera.recording)
    }
    var body: some View {
        VStack(spacing: 8) {
            Label(detail,systemImage:camera.reading?.warning == nil ? "location.fill" : "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(camera.reading?.warning == nil ? Color.secondary : Color.orange)
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing:10) {
                Button { r.control(action) } label: {
                    Label(title, systemImage:camera.recording ? "stop.fill" : (photo ? "camera.fill" : "circle.fill"))
                        .font(.headline).frame(maxWidth:.infinity,minHeight:54)
                        .foregroundStyle(camera.recording && camera.ready ? Color.white : Color.black)
                        .background(camera.recording && camera.ready ? Color.red : Color.lime,in:RoundedRectangle(cornerRadius:18))
                }.disabled(!allowed).opacity(allowed ? 1 : 0.52)
                if r.active {
                    Button { r.mark() } label: {
                        let n = r.trip?.markers.count ?? 0
                        Label(n == 0 ? "标记" : "标记 \(n)",systemImage:"flag")
                    }.buttonStyle(ActionStyle(bright:false)).frame(maxWidth:120)
                }
            }
            HStack(spacing:22) {
                if r.trip != nil {
                    if !camera.recording || !camera.ready {
                        Button(r.active ? "暂停行程" : "继续记录") {
                            if r.active { r.pause() } else { r.request() }
                        }
                    }
                    Button("结束行程") { confirm = true }
                } else if r.standby != nil {
                    Button("退出待命") { r.cameraUnavailable() }
                } else {
                    Button("起点和终点") { places = true }
                    Button("仅记录行程") { r.request() }.disabled(r.denied)
                }
                if r.denied {
                    Button("定位设置") {
                        if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }.font(.subheadline).foregroundStyle(.secondary).frame(minHeight:34)
                .disabled(r.busy || r.requesting)
        }.buttonStyle(.plain)
    }
}

struct ModePicker: View {
    @ObservedObject var camera: CameraLink
    @EnvironmentObject private var r: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private func choice(_ mode: CaptureMode) -> some View {
        let selected = camera.reading?.mode == mode
        return Button {
            guard !selected else { return }
            Task { error = await r.runCamera(.mode(mode)) }
        } label: {
            VStack(spacing:9) {
                Image(systemName:mode.icon).font(.title2)
                Text(mode.name).font(.subheadline.bold())
            }.frame(maxWidth:.infinity,minHeight:mode == .follow ? 68 : 90)
                .foregroundStyle(selected ? Color.lime : Color.white)
                .background(selected ? Color.lime.opacity(0.09) : Color.white.opacity(0.055),
                            in:RoundedRectangle(cornerRadius:14))
                .overlay(RoundedRectangle(cornerRadius:14).stroke(selected ? Color.lime : Color.white.opacity(0.11)))
                .overlay(alignment:.topTrailing) {
                    if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.lime).padding(7) }
                }
        }.disabled(!camera.canSwitch || r.busy)
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text("拍摄模式").font(.title.bold())
                    Spacer()
                    Button { dismiss() } label: { Image(systemName:"xmark").padding(11).background(.thinMaterial,in:Circle()) }
                }
                Label(camera.ready ? "Action 5 Pro" : "相机已断开",systemImage:"circle.fill")
                    .font(.subheadline).foregroundStyle(camera.ready ? Color.lime : Color.orange)
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:3),spacing:10) {
                    ForEach(Array(CaptureMode.allCases.dropLast()),id:\.rawValue) { choice($0) }
                }
                choice(.follow)
                if let pending = camera.pending { ProgressView(pending.label) }
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                if let value = camera.reading {
                    Divider()
                    LabeledContent("当前参数") { Label(value.format,systemImage:"lock") }
                    LabeledContent("剩余录像时间",value:value.time)
                    if let mb = value.capacity { LabeledContent("可用空间",value:String(format:"%.1f GB",Double(mb)/1024)) }
                    if let warning = value.warning { Text(warning).foregroundStyle(.orange) }
                    Text("分辨率和帧率请在相机上调整").font(.footnote).foregroundStyle(.secondary)
                    if [.slow,.motion,.lapse].contains(value.mode ?? .video) {
                        Text("此模式请使用手机 GPX，机内运动数据可能不可用。").font(.footnote)
                    }
                }
                Button("完成") { dismiss() }.buttonStyle(ActionStyle()).disabled(r.busy)
            }.padding(20)
        }.buttonStyle(.plain).background(Color.ink).presentationDragIndicator(.visible)
    }
}
