import SwiftUI
import UIKit

struct CameraHeader: View {
    @ObservedObject var camera: CameraLink
    @Binding var showPanel: Bool
    @Binding var showModes: Bool
    @Binding var showMenu: Bool
    @EnvironmentObject private var recorder: Recorder

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Button { showPanel = true } label: {
                    HStack(spacing:10) {
                        Image(systemName:camera.ready ? "camera.fill" : "antenna.radiowaves.left.and.right")
                            .font(.title3).frame(width:48,height:33)
                            .background(Color.black.opacity(0.4),in:RoundedRectangle(cornerRadius:8))
                        Text(camera.bound != nil || camera.ready ? "Action 5 Pro" : "连接大疆相机").font(.headline)
                        Spacer(minLength:0)
                        if camera.ready, let power = camera.reading?.battery {
                            Image(systemName:power <= 20 ? "battery.25" : "battery.75")
                                .foregroundStyle(power <= 20 ? Color.orange : .lime)
                            Text("\(power)%").monospacedDigit()
                        } else if !camera.ready {
                            Text(camera.connecting ? "连接中" : "未连接").foregroundStyle(Color.lime).font(.subheadline)
                        }
                    }.contentShape(Rectangle())
                }
                Button { showMenu = true } label: {
                    Image(systemName:"ellipsis").font(.headline).frame(width:44,height:44).contentShape(Rectangle())
                }.disabled(recorder.busy || recorder.requesting).accessibilityLabel("行程操作")
            }
            if camera.ready {
                HStack(spacing:16) {
                    let mode = camera.reading?.mode
                    Button { showModes = true } label: {
                        HStack(spacing:5) {
                            Image(systemName:mode?.icon ?? "video")
                            Text(mode?.name ?? "切换模式")
                            if camera.canSwitch { Image(systemName:"chevron.down").font(.caption.bold()) }
                        }.padding(.horizontal,14).frame(height:31)
                            .foregroundStyle(.black).background(Color.lime,in:Capsule()).frame(height:40)
                    }.disabled(!camera.canSwitch || recorder.busy)
                    Divider().frame(height:18)
                    Text(camera.reading?.format ?? "—").foregroundStyle(.secondary)
                }.font(.subheadline.weight(.semibold))
            }
        }.padding(.leading,22).padding(.trailing,12).padding(.top,4)
            .buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.72)
    }
}

struct CaptureButtons: View {
    @ObservedObject var camera: CameraLink
    let compact: Bool
    @Binding var showPanel: Bool
    @EnvironmentObject private var r: Recorder
    @Environment(\.openURL) private var openURL

    private var photo: Bool { camera.reading?.mode == .photo }
    private var filming: Bool { camera.ready && camera.recording }
    private var action: CameraCommand { filming ? .stop : photo ? .photo : .start }
    private var paused: Bool { r.trip != nil && !r.active }
    private var title: String {
        if let pending = camera.pending { return pending.label }
        if !camera.ready { return camera.connecting ? "查看连接" : "连接相机" }
        if filming { return "停止录像" }
        if photo { return "拍照" }
        return r.trip != nil && camera.movie.previous != nil ? "继续录像" : "开始录像"
    }
    private var hint: String {
        if r.denied { return "点左侧前往设置，允许精确定位" }
        if r.requesting { return "等待定位授权" }
        if !camera.ready { return r.active ? "手机继续记录行程" : "请打开相机电源，也可仅记录行程" }
        if let warning = camera.reading?.warning { return warning }
        if r.standby != nil { return "联动待命 · 按机身录像键即可开始" }
        if paused { return "请先恢复行程" }
        if photo { return "拍照不会启动行程" }
        if filming && !r.active { return "手机尚未记录行程" }
        if r.linked && camera.gpsSharing { return camera.gpsStatus }
        if r.active { return "手机行程记录中" }
        return "开录同步记录行程"
    }
    private var allowed: Bool {
        guard !r.busy && !r.requesting else { return false }
        guard camera.ready else { return true }
        if action == .start && (r.denied || paused) { return false }
        guard let reading = camera.reading else { return false }
        return action.allowed(reading,recording:camera.recording)
    }

    private func readout(_ now:Date) -> some View {
        let known = camera.fresh
        let stopped = known && !filming && !photo && camera.movie.previous != nil
        let state = !known ? (r.linked || camera.ready ? "录像状态待确认" : "相机未连接") :
            filming ? "录像中" : photo ? "拍照模式" : stopped ? "已停录" : r.active ? "未录像" : "相机就绪"
        return VStack(spacing:3) {
            HStack(spacing:7) {
                Image(systemName:filming && known ? "circle.fill" : photo ? "camera" : "video")
                    .foregroundStyle(filming && known ? Color.red : Color.white)
                Text(state).font(.subheadline.bold())
            }.padding(.horizontal,16).frame(height:31).background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
            if stopped { Text("上段录像").font(.caption).foregroundStyle(.secondary) }
            if known && !photo {
                Text(MovieClock.text(camera.movie.duration(at:now)))
                    .font(.system(size:compact ? 37 : 46,weight:.heavy,design:.rounded)).monospacedDigit()
            } else {
                Text(camera.ready ? photo ? "单张拍摄" : "等待相机更新" : "连接相机后可遥控录像").font(.title3.bold())
            }
            Text(hint).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(height:compact ? 110 : 128)
    }

    var body: some View {
        VStack(spacing:4) {
            TimelineView(.periodic(from:.now,by:1)) { tick in readout(tick.date) }
            HStack(alignment:.center,spacing:6) {
                side(leftLabel,leftIcon,paused ? .lime : .white) {
                    if r.denied {
                        if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                    } else if r.standby != nil { r.cameraUnavailable() }
                    else if r.active { r.pause() }
                    else { r.request() }
                }.disabled(r.requesting || r.busy || (filming && r.active))
                shutter
                let count = r.trip?.markers.count ?? 0
                side(count == 0 ? "标记" : "标记 \(count)","flag",.yellow) { r.mark() }
                    .disabled(!r.active || r.latest == nil)
            }.buttonStyle(.plain).padding(.horizontal,12)
        }.padding(.bottom,10)
    }

    private var leftLabel:String {
        if r.denied { return "定位设置" }
        if r.standby != nil { return "退出待命" }
        if r.active { return "暂停行程" }
        return paused ? "恢复行程" : filming ? "开始行程" : "仅记行程"
    }
    private var leftIcon:String {
        if r.denied { return "gearshape" }
        if r.standby != nil { return "xmark" }
        return r.active ? "pause.fill" : paused ? "play.fill" : "mappin.circle.fill"
    }

    private func side(_ label:String,_ symbol:String,_ color:Color,doAction:@escaping ()->Void) -> some View {
        Button(action:doAction) {
            VStack(spacing:8) {
                Image(systemName:symbol).font(.system(size:28,weight:.semibold)).foregroundStyle(color)
                    .frame(width:compact ? 64 : 76,height:compact ? 64 : 76)
                    .background(.white.opacity(0.09),in:Circle()).overlay(Circle().stroke(.white.opacity(0.14)))
                Text(label).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth:.infinity)
        }
    }
    private var shutter:some View {
        let size: CGFloat = compact ? 98 : 117
        let color:Color = !allowed ? .gray : filming ? .red : photo ? .white : .lime
        return Button {
            if camera.ready { r.control(action) } else { showPanel = true }
        } label: {
            VStack(spacing:6) {
                ZStack {
                    Circle().strokeBorder(color,lineWidth:5)
                    Circle().fill(filming ? Color.black : color).padding(11)
                    if filming { Circle().strokeBorder(color,lineWidth:4).padding(10) }
                    Image(systemName:filming ? "stop.fill" : !camera.ready ? "antenna.radiowaves.left.and.right" : photo ? "camera.fill" : "video.fill")
                        .font(.system(size:35,weight:.bold)).foregroundStyle(filming ? color : Color.black)
                }.frame(width:size,height:size)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
            }
        }.disabled(!allowed)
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
