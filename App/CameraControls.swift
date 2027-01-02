import SwiftUI
import UIKit

struct CameraHeader: View {
    @ObservedObject var camera: CameraLink
    @Binding var showPanel: Bool
    @Binding var modeSlot: CameraSlot?
    @Binding var showMenu: Bool
    @EnvironmentObject private var recorder: Recorder

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Button { showPanel = true } label: {
                    HStack(spacing:10) {
                        if camera.ready {
                            CameraBadge().frame(width:54,height:34)
                            Text(camera.title).font(.headline)
                        } else {
                            BluetoothMark().stroke(.white.opacity(0.85),style:StrokeStyle(lineWidth:1.7,lineCap:.round,lineJoin:.round))
                                .frame(width:14,height:22).frame(width:38,height:38)
                                .background(.white.opacity(0.08),in:Circle())
                            Text(camera.bound == nil ? "iPhone 与大疆" : camera.title).font(.subheadline.bold())
                            Image(systemName:"chevron.right").font(.caption)
                        }
                        Spacer(minLength:0)
                        Label("多机位",systemImage:"square.stack.3d.up").font(.caption.bold()).foregroundStyle(Color.lime).lineLimit(1).layoutPriority(1)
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
            .padding(.leading,10).frame(height:camera.ready ? 42 : 58)
            .background(camera.ready ? Color.clear : Color(red:0.106,green:0.15,blue:0.19),in:RoundedRectangle(cornerRadius:15))
            if camera.ready {
                HStack(spacing:16) {
                    let mode = camera.reading?.mode
                    Button { modeSlot = camera.slot } label: {
                        HStack(spacing:5) {
                            Image(systemName:mode?.icon ?? "video")
                            Text(camera.slot.rawValue + " · " + (camera.reading?.modeLabel ?? "切换模式"))
                            if camera.canSwitch { Image(systemName:"chevron.down").font(.caption.bold()) }
                        }.padding(.horizontal,14).frame(height:31)
                            .foregroundStyle(.black).background(Color.lime,in:Capsule()).frame(height:36)
                    }.disabled(!camera.fresh || !camera.canSwitch || recorder.busy)
                    Divider().frame(height:18)
                    Text(camera.reading?.format ?? "—").foregroundStyle(.secondary)
                }.font(.subheadline.weight(.semibold))
            }
        }.padding(.horizontal,14).padding(.top,camera.ready ? 0 : 8).frame(height:78,alignment:.top)
            .buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.72)
    }
}

struct CaptureButtons: View {
    @ObservedObject var camera: CameraLink
    let plan: ShutterPlan
    let now: Date
    let compact: Bool
    @Binding var showPanel: Bool
    var previewAction:(() -> Void)? = nil
    @EnvironmentObject private var r: Recorder
    @Environment(\.openURL) private var openURL

    private var photo: Bool { !plan.multiple && camera.reading?.mode == .photo }
    private var filming: Bool { plan.stopping }
    private var paused: Bool { r.trip != nil && !r.active }
    private var title: String {
        if let pending = r.cameras.compactMap({ $0.pending }).first { return pending.label }
        if plan.multiple {
            if plan.action == nil { return "查看机位" }
            return filming ? "全部停止录像" : "全部开始录像"
        }
        if !camera.ready { return camera.connecting ? "查看连接" : camera.bound == nil ? "连接相机" : "重新连接" }
        if plan.action == nil { return "查看机位" }
        if filming { return "停止录像" }
        if photo { return "拍照" }
        return r.trip != nil && camera.movie.previous != nil ? "继续录像" : "开始录像"
    }
    private var hint: String {
        if r.denied { return "点左侧前往设置，允许精确定位" }
        if r.requesting { return "等待定位授权" }
        let offline = r.cameras.filter { !$0.ready && r.session.open.contains($0.slot) }
        if !offline.isEmpty {
            return offline.map { $0.slot.rawValue }.joined(separator:"、") + " 断连 · 请检查机身是否仍在录像"
        }
        if plan.multiple {
            let stale = plan.devices.filter { !$0.fresh }.map { $0.slot.rawValue }
            if !stale.isEmpty { return stale.joined(separator:"、") + " 状态待确认 · 长按单独控制" }
            if paused && !filming { return "请先恢复行程 · 长按单独控制" }
            if !filming {
                let skipped = plan.devices.filter { $0.action != .start }.map { $0.slot.rawValue }
                if !skipped.isEmpty { return skipped.joined(separator:"、") + " 无法开录 · 长按单独控制" }
            }
            return "\(camera.slot.rawValue) 机位计时 · 长按快门单独控制"
        }
        if !camera.ready { return r.active ? "手机继续记录行程" : camera.bound == nil ? "先打开相机电源，也可仅记录行程" : "请手动开机后重新连接" }
        if let warning = camera.reading?.warning { return warning }
        if r.standby != nil { return "联动待命 · 按机身录像键即可开始" }
        if paused { return "请先恢复行程" }
        if photo { return "拍照不会启动行程" }
        if filming && !r.active { return "手机尚未记录行程" }
        if r.active { return "手机行程记录中" }
        return "开录同步记录行程"
    }
    private var locked: Bool { r.busy || r.requesting }
    private var needsResume: Bool { (r.denied || paused) && plan.action == .start }

    private var state: String {
        if r.phone.recording && !camera.fresh && !plan.multiple { return "iPhone 后置录像中" }
        if plan.multiple {
            let slots = plan.devices.map { $0.slot.rawValue }.joined(separator:" ")
            return "\(slots)  ·  \(plan.recordingCount)/\(plan.devices.count) 台录像中"
        }
        if !camera.fresh { return r.linked || camera.ready ? "录像状态待确认" : "相机未连接" }
        if filming { return "录像中" }
        if photo { return "拍照模式" }
        if camera.movie.previous != nil { return "已停录" }
        return r.active ? "未录像" : "相机就绪"
    }

    private func readout(_ now:Date) -> some View {
        let known = camera.fresh
        let stopped = known && !filming && !photo && camera.movie.previous != nil
        return VStack(spacing:3) {
            HStack(spacing:7) {
                Image(systemName:filming && known ? "circle.fill" : photo ? "camera" : "video")
                    .foregroundStyle(filming && known ? Color.red : Color.white)
                Text(state).font(.subheadline.bold())
            }.padding(.horizontal,16).frame(height:31).background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
            if stopped { Text(camera.slot.rawValue + " · 上段录像").font(.caption).foregroundStyle(.secondary) }
            if let started = r.phone.started, !known {
                Text(started,style:.timer).monospacedDigit().foregroundStyle(Color.red)
                    .font(.title.bold()).multilineTextAlignment(.center)
            } else if known && !photo {
                Text(MovieClock.text(camera.movie.duration(at:now)))
                    .font(.system(size:compact ? 37 : 46,weight:.heavy,design:.rounded)).monospacedDigit()
            } else {
                Text(camera.ready ? photo ? "单张拍摄" : "等待相机更新" : camera.bound == nil ? "连接相机后可遥控录像" : "已绑定相机").font(.title3.bold())
            }
            if r.phone.recording {
                Button("停止 iPhone 录像",role:.destructive) { r.phone.stop() }.font(.footnote.bold())
            } else {
                Text(r.phone.enabled && !photo && camera.ready && !r.denied && !paused && !r.requesting ? "本机 · " + r.phone.status : hint).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
            }
        }.frame(height:compact ? 92 : 116)
    }

    var body: some View {
        VStack(spacing:0) {
            if previewAction == nil { readout(now) }
            HStack(alignment:.center,spacing:6) {
                if previewAction != nil { markButton } else { tripButton }
                if plan.multiple {
                    shutter.contextMenu {
                        ForEach(plan.devices) { device in
                            singleControl(device)
                        }
                        Button("管理机位",systemImage:"square.stack.3d.up") { showPanel = true }
                    }.accessibilityHint("长按可单独控制机位")
                } else {
                    shutter
                }
                if let previewAction {
                    side("手机取景","viewfinder",.white,doAction:previewAction)
                        .disabled(locked || (r.phone.locked && !r.phone.recording))
                } else { markButton }
            }.buttonStyle(.plain).padding(.horizontal,previewAction == nil ? 12 : 0)
        }.padding(.bottom,6)
    }

    private var markButton:some View {
        let count = r.trip?.markers.count ?? 0
        return side(count == 0 ? "标记" : "标记 \(count)","flag",previewAction == nil ? .yellow : .lime) { r.mark() }
            .disabled(!r.active || r.latest == nil)
    }

    private var tripButton:some View {
        side(leftLabel,leftIcon,paused ? .lime : .white) {
            r.toggleJourney(openURL)
        }.disabled(r.requesting || r.busy || (r.filming && r.active))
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
        let wide = previewAction != nil
        return Button(action:doAction) {
            VStack(spacing:wide ? 4 : 8) {
                Image(systemName:symbol).font(.system(size:wide ? 21 : 27,weight:.semibold)).foregroundStyle(symbol == "flag" && !r.active ? Color.white : color)
                    .frame(width:wide ? 44 : compact ? 64 : 76,height:wide ? 44 : compact ? 64 : 76)
                    .background(.white.opacity(0.09),in:Circle()).overlay(Circle().stroke(.white.opacity(0.14)))
                Text(label).font(wide ? .caption.bold() : .subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth:.infinity)
        }
    }
    private func singleControl(_ device: ShutterPlan.Device) -> some View {
        let name = r.cameras.first { $0.slot == device.slot }?.title ?? device.slot.rawValue
        let action = device.action
        let label = action == nil ? "暂不可用" : action == .stop ? "停止录像" : action == .photo ? "拍照" : "开始录像"
        let icon = action == .stop ? "stop.circle" : action == .photo ? "camera" : "video"
        return Button(name + " · " + label,systemImage:icon) {
            r.controlShutter(plan,only:device.slot)
        }.disabled(locked || action == nil || (action == .start && (r.denied || paused)))
    }

    private var shutter:some View {
        let size: CGFloat = previewAction != nil ? 58 : compact ? 96 : 119
        let unavailable = plan.action == nil && camera.ready
        let color:Color = locked || needsResume || unavailable ? .gray : filming ? .red : photo ? .white : .lime
        return Button {
            if plan.action == nil { showPanel = true }
            else if !needsResume { r.controlShutter(plan) }
        } label: {
            VStack(spacing:5) {
                ZStack {
                    if previewAction != nil {
                        Circle().strokeBorder(.white,lineWidth:3)
                        if unavailable || !camera.ready {
                            Image(systemName:"square.stack.3d.up").font(.title2)
                        } else if filming {
                            RoundedRectangle(cornerRadius:5).fill(.red).frame(width:24,height:24)
                        } else { Circle().fill(photo ? Color.white : Color.red).padding(7) }
                    } else {
                        Circle().strokeBorder(color,lineWidth:6)
                        Circle().fill(filming ? Color.black : color).padding(11)
                        if filming { Circle().strokeBorder(color,lineWidth:4).padding(10) }
                        if unavailable {
                            Image(systemName:"square.stack.3d.up").font(.title).foregroundStyle(filming ? Color.white : .black)
                        } else if !camera.ready {
                            BluetoothMark().stroke(.black,style:StrokeStyle(lineWidth:4,lineCap:.round,lineJoin:.round)).frame(width:23,height:36)
                        } else {
                            Image(systemName:filming ? "stop.fill" : photo ? "camera.fill" : "video.fill")
                                .font(.system(size:35,weight:.bold)).foregroundStyle(filming ? color : Color.black)
                        }
                    }
                }.frame(width:size,height:size)
                Text(title).font(previewAction == nil ? .headline : .caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
            }
        }.disabled(locked || needsResume)
    }
}

struct ModePicker: View {
    @ObservedObject var camera: CameraLink
    @EnvironmentObject private var r: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    @Environment(\.scenePhase) private var phase
    @State private var presetTask: Task<Void,Never>?
    @State private var targetName = ""
    @State private var confirmation: String?

    private func selectPreset(_ target: Int?) {
        guard presetTask == nil else { return }
        targetName = target.map { "C\($0)" } ?? "下一项"
        confirmation = nil
        error = nil
        presetTask = Task { @MainActor in
            error = await r.selectPreset(target,on:camera)
            if error == nil, let label = camera.reading?.modeLabel {
                confirmation = "机身已确认 · " + label
            }
            presetTask = nil
        }
    }

    private var presets: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("机身预设").font(.headline)
                Text("实验").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(camera.fresh ? camera.reading?.presetLabel ?? "等待状态" : "等待状态")
                    .foregroundStyle(Color.lime)
            }
            HStack(spacing:7) {
                ForEach(1...5,id:\.self) { n in
                    let selected = camera.fresh && camera.reading?.preset == n
                    Button { selectPreset(n) } label: {
                        Text("C\(n)").font(.headline)
                            .frame(maxWidth:.infinity,minHeight:46)
                            .foregroundStyle(selected ? Color.black : Color.white)
                            .background(selected ? Color.lime : Color.white.opacity(0.09),
                                        in:RoundedRectangle(cornerRadius:12))
                    }.disabled(selected)
                }
            }.disabled(!usable)
            if presetTask != nil {
                HStack {
                    ProgressView()
                    Text("切换到\(targetName) · QS 第 \(max(1,camera.presetStep)) 次").font(.subheadline)
                    Spacer()
                    Button("停止切换") { presetTask?.cancel() }.foregroundStyle(.orange)
                }.frame(minHeight:44)
            } else {
                HStack {
                    Button("QS 单步") { selectPreset(nil) }
                        .foregroundStyle(Color.lime).frame(minHeight:44).disabled(!usable)
                    Spacer()
                    if let confirmation { Text(confirmation).font(.footnote) }
                }
            }
            Text("请先在机身保存预设并加入 QS 快切列表。仅切换当前机位，途中可能经过其他模式。停止后保留最后到达的模式。")
                .font(.footnote).foregroundStyle(.secondary)
            if camera.reading?.qsPosition == nil {
                Text("请保持相机亮屏、空闲并关闭预录。未收到有效预设编号时无法切换。")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    private var usable: Bool {
        camera.fresh && camera.canSwitch && camera.reading?.qsPosition != nil && !r.busy && presetTask == nil
    }

    private func choice(_ mode: CaptureMode) -> some View {
        let selected = camera.reading?.mode == mode
        return Button {
            guard !selected else { return }
            confirmation = nil
            Task { error = await r.runCamera(.mode(mode),on:camera) }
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
        }.disabled(!camera.fresh || !camera.canSwitch || r.busy)
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text("拍摄模式").font(.title.bold())
                    Spacer()
                    Button { dismiss() } label: { Image(systemName:"xmark").padding(11).background(.thinMaterial,in:Circle()) }
                }
                Label(camera.ready ? camera.title : "相机已断开",systemImage:"circle.fill")
                    .font(.subheadline).foregroundStyle(camera.ready ? Color.lime : Color.orange)
                presets
                if let message = error { Text(message).font(.footnote).foregroundStyle(.orange) }
                Divider()
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:3),spacing:10) {
                    ForEach(Array(CaptureMode.allCases.dropLast()),id:\.rawValue) { choice($0) }
                }
                choice(.follow)
                if let pending = camera.pending { ProgressView(pending.label) }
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
        .onDisappear { presetTask?.cancel() }
        .onChange(of:phase) { _, value in if value != .active { presetTask?.cancel() } }
        .onChange(of:camera.reading?.modeLabel) { _, _ in confirmation = nil }
    }
}

struct BluetoothMark:Shape {
    func path(in rect:CGRect) -> Path {
        var p = Path()
        p.move(to:CGPoint(x:0,y:rect.height*0.25))
        p.addLine(to:CGPoint(x:rect.maxX,y:rect.height*0.76))
        p.addLine(to:CGPoint(x:rect.midX,y:rect.maxY))
        p.addLine(to:CGPoint(x:rect.midX,y:0))
        p.addLine(to:CGPoint(x:rect.maxX,y:rect.height*0.24))
        p.addLine(to:CGPoint(x:0,y:rect.height*0.75))
        return p
    }
}

struct CameraBadge:View {
    var body:some View {
        GeometryReader { geo in
            let d = geo.size.height
            HStack(spacing:1) {
                RoundedRectangle(cornerRadius:3).fill(LinearGradient(colors:[.gray.opacity(0.45),.black],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius:3).stroke(.white.opacity(0.13)))
                    .padding(.vertical,d*0.12)
                Circle().fill(RadialGradient(colors:[.indigo.opacity(0.5),.black,.gray.opacity(0.45),.black],center:.center,startRadius:0,endRadius:d*0.42))
                    .frame(width:d*0.8,height:d*0.8)
                    .overlay(Circle().stroke(.white.opacity(0.2)))
                    .overlay(Circle().fill(.white.opacity(0.52)).frame(width:d*0.1).offset(x: -d*0.1,y: -d*0.11))
            }.padding(.horizontal,4).frame(height:d)
                .background(LinearGradient(colors:[Color(white:0.24),.black],startPoint:.top,endPoint:.bottom),in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).stroke(.white.opacity(0.16)))
                .shadow(radius:3)
        }.accessibilityHidden(true)
    }
}

struct LandscapeDashboard:View {
    @EnvironmentObject private var r:Recorder
    @ObservedObject var phone:PhoneCapture
    @ObservedObject var focus:CameraLink
    let plan:ShutterPlan
    let now:Date
    let fix:Fix?
    let label:String
    @Binding var panel:Bool
    @Binding var menu:Bool
    @Binding var finder:Bool
    @Binding var mode:CameraSlot?
    @Environment(\.openURL) private var openURL

    private var tripAction:String {
        if r.denied { return "定位设置" }
        if r.standby != nil { return "退出待命" }
        return r.active ? "暂停行程" : r.trip == nil ? "仅记行程" : "恢复行程"
    }

    var body:some View {
        VStack(spacing:4) {
            HStack(spacing:7) {
                Circle().fill(r.filming ? Color.red : r.active ? .lime : .gray).frame(width:8,height:8)
                Text(r.filming && r.active ? "录制中" : label).font(.caption.bold())
                Text(clock(r.trip?.elapsed(at:now) ?? 0)).font(.headline.monospacedDigit())
                Spacer(minLength:0)
                Button { menu = true } label:{
                    Image(systemName:"ellipsis").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("行程操作").disabled(r.busy || r.requesting)
            }
            HStack(alignment:.center,spacing:7) {
                Text(fix?.speed.map { String(format:"%.0f",$0*3.6) } ?? "—")
                    .font(.system(size:48,weight:.bold,design:.rounded)).monospacedDigit()
                Text("km/h").font(.caption.bold()).foregroundStyle(Color.lime)
                Spacer(minLength:0)
                Divider().frame(height:34)
                VStack(alignment:.trailing,spacing:4) {
                    Text("里程  " + km(r.trip?.meters ?? 0) + " km")
                    Text("海拔  " + (fix?.altitude.map { String(format:"%.0f",$0) } ?? "—") + " m")
                }.font(.subheadline.monospacedDigit())
            }.frame(height:50)
            Divider()
            HStack {
                Button { panel = true } label:{
                    Label("机位管理",systemImage:"square.stack.3d.up").frame(minHeight:36)
                }
                Spacer()
                if !r.filming || !r.active {
                    Button(tripAction) {
                        r.toggleJourney(openURL)
                    }.disabled(r.requesting || r.busy).frame(minHeight:36)
                } else if r.uncertain {
                    Text("检查机身状态").foregroundStyle(.orange)
                }
            }.foregroundStyle(Color.lime).font(.subheadline.bold())
            ScrollView {
                VStack(spacing:0) {
                    ForEach(r.boundCameras,id:\.slot) { link in
                        cameraRow(link)
                    }
                    Button { panel = true } label:{
                        HStack {
                            Image(systemName:"iphone")
                            Text("iPhone")
                            Spacer()
                            Text(phone.recording || phone.working ? phone.status : phone.enabled ? "跟随联录" : "未加入联录")
                                .foregroundStyle(phone.recording ? Color.red : .secondary)
                        }.frame(minHeight:32).contentShape(Rectangle())
                    }
                }.font(.subheadline)
            }.scrollBounceBehavior(.basedOnSize)
            Divider()
            CaptureButtons(camera:focus,plan:plan,now:now,compact:true,showPanel:$panel,previewAction:{finder = true})
        }.lineLimit(1).minimumScaleFactor(0.72).buttonStyle(.plain)
            .padding(.horizontal,14).background(Color.ink)
    }

    private func cameraRow(_ link:CameraLink) -> some View {
        Button {
            if link.fresh && link.canSwitch && !r.busy { mode = link.slot }
            else { panel = true }
        } label:{
            HStack(spacing:6) {
                Circle().fill(!link.fresh ? Color.orange : link.recording ? .red : .lime).frame(width:7,height:7)
                Text(link.title).truncationMode(.tail)
                Spacer(minLength:0)
                Text(!link.fresh ? "待确认" : link.recording ? "录像中" : link.reading?.modeLabel ?? "就绪")
                    .foregroundStyle(.secondary)
                if link.fresh, let battery = link.reading?.battery {
                    Text("\(battery)%").monospacedDigit()
                }
            }.frame(minHeight:32).contentShape(Rectangle())
        }
    }
}

private extension Recorder {
    func toggleJourney(_ openURL:OpenURLAction) {
        guard !busy, !requesting, !(active && filming) else { return }
        if denied {
            if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
        } else if standby != nil { cameraUnavailable() }
        else if active { pause() }
        else { request() }
    }
}
