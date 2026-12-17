import SwiftUI

private enum TransferState: String {
    case sent = "已同步", waiting = "待同步", sending = "同步中", local = "仅本机"
    var color: Color {
        switch self {
        case .sent: return .lime
        case .waiting: return .orange
        case .sending: return .cyan
        case .local: return .secondary
        }
    }
    var icon:String {
        switch self {
        case .sent: return "checkmark"
        case .waiting: return "clock"
        case .sending: return "arrow.triangle.2.circlepath"
        case .local: return "iphone"
        }
    }
    var badge: some View {
        Label(rawValue,systemImage:icon).font(.caption.bold()).foregroundStyle(color)
            .padding(.horizontal,8).padding(.vertical,5).background(color.opacity(0.1),in:Capsule())
    }
}

private extension Recorder {
    func transfer(_ id:UUID,_ server:String) -> TransferState {
        if sending == id { return .sending }
        let item = TripTransfer(id:id,server:server)
        if outbox.delivered.contains(item) { return .sent }
        return outbox.waiting.contains(item) ? .waiting : .local
    }
    func name(_ item:Summary) -> String {
        namedTrips[item.id]?.title ?? "行程 " + stamp(item.date)
    }
}

private func stamp(_ date:Date) -> String {
    date.formatted(.dateTime.locale(Locale(identifier:"zh_CN")).month().day().hour().minute())
}

struct HistoryPage: View {
    @EnvironmentObject private var r:Recorder
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var searching = false
    @State private var query = ""
    @State private var filter = "全部"
    @State private var removing:Summary?
    @FocusState private var focused:Bool

    private var results:[Summary] {
        r.history.filter { item in
            let text = r.name(item) + stamp(item.date) + item.date.formatted(.iso8601)
            let match = query.isEmpty || text.localizedCaseInsensitiveContains(query)
            let status = r.transfer(item.id,server)
            return match && (filter == "全部" || (filter == "已标记" && item.marks > 0)
                || (filter == "待同步" && (status == .waiting || status == .sending))
                || (filter == "已同步" && status == .sent))
        }
    }
    private var monthly:[Summary] {
        r.history.filter { Calendar.current.isDate($0.date,equalTo:Date(),toGranularity:.month) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing:14) {
                    if searching {
                        TextField("搜索起终点或日期",text:$query).focused($focused).textFieldStyle(.roundedBorder)
                    }
                    if r.trip != nil {
                        Button(r.active ? "返回记录中的行程" : "继续未完成的行程") { r.tab = 0 }
                            .buttonStyle(ActionStyle(bright:false))
                    }
                    overview
                    HStack(spacing:7) {
                        ForEach(["全部","已标记","待同步","已同步"],id:\.self) { label in
                            Button(label) { filter = label }
                                .font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                                .padding(.horizontal,12).frame(height:36)
                                .foregroundStyle(filter == label ? Color.lime : Color.secondary)
                                .background((filter == label ? Color.lime : .white).opacity(0.1),in:Capsule())
                        }
                        Spacer(minLength:0)
                    }
                    let items = results
                    if items.isEmpty {
                        ContentUnavailableView(r.history.isEmpty ? "还没有行程" : "没有匹配的行程",systemImage:"map")
                    }
                    ForEach(items) { item in
                        Button { r.detailID = item.id } label: { card(item) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("查看详情") { r.detailID = item.id }
                                Button("导出 GPX") { r.export(item) }.disabled(item.meters < 0.02)
                                Button("删除本机行程",role:.destructive) { removing = item }
                            }
                    }
                }.padding(.horizontal,17).padding(.vertical,12)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.ink).navigationTitle("行程")
            .toolbar {
                Button {
                    searching.toggle()
                    if searching { focused = true } else { query = "" }
                } label: { Image(systemName:searching ? "xmark" : "magnifyingglass") }
                .accessibilityLabel(searching ? "取消搜索" : "搜索行程")
            }
            .navigationDestination(item:$r.detailID) { id in
                if let item = r.history.first(where: { $0.id == id }) { TripDetail(item:item) }
            }
            .confirmationDialog("确定删除本机行程？删除后无法恢复。",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { item in
                Button("删除",role:.destructive) { r.remove(item) }
            }
        }
    }

    private var overview:some View {
        let list = monthly
        let total = list.reduce(0.0) { $0 + $1.meters }
        let hours = list.reduce(0.0) { $0 + $1.seconds } / 3600
        let cal = Calendar.current
        let days = (0..<10).reversed().compactMap { cal.date(byAdding:.day,value:-$0,to:Date()) }
        let sums = days.map { day in list.filter { cal.isDate($0.date,inSameDayAs:day) }.reduce(0.0) { $0+$1.meters } }
        return HStack {
            VStack(alignment:.leading,spacing:5) {
                Text("本月行驶里程").font(.subheadline).foregroundStyle(.secondary)
                HStack(alignment:.firstTextBaseline) {
                    Text(km(total)).font(.system(size:36,weight:.bold,design:.rounded))
                    Text("km").foregroundStyle(.secondary)
                }
                Text("\(list.count) 次行程  ·  \(String(format:"%.1f",hours)) 小时").foregroundStyle(.secondary).font(.footnote)
            }
            Spacer()
            HStack(alignment:.bottom,spacing:5) {
                ForEach(sums.indices,id:\.self) { i in
                    Capsule().fill(sums[i] > 0 ? Color.lime : Color.gray)
                        .frame(width:7,height:CGFloat(4 + 64*sums[i]/max(1,sums.max() ?? 1)))
                }
            }.accessibilityLabel("本月近十天里程")
        }.padding(17).background(LinearGradient(colors:[Color.white.opacity(0.13),.tile],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:19))
    }

    private func card(_ item:Summary) -> some View {
        VStack(spacing:0) {
            ZStack(alignment:.topLeading) {
                if item.preview.isEmpty {
                    Color.tile.frame(height:112).overlay(Text("暂无有效位置"))
                } else {
                    TrackMap(paths:item.preview,completed:true).frame(height:112).allowsHitTesting(false)
                }
                Text(stamp(item.date)).font(.caption).padding(6).background(.black.opacity(0.68),in:Capsule()).padding(9)
            }
            VStack(spacing:7) {
                HStack {
                    Text(r.name(item)).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    r.transfer(item.id,server).badge.fixedSize()
                }
                HStack {
                    Text("\(km(item.meters)) km  ·  \(clock(item.seconds))").monospacedDigit()
                    Spacer()
                    Label("\(item.marks)",systemImage:"flag")
                }.font(.subheadline).foregroundStyle(.secondary)
            }.padding(13)
        }.background(Color.tile).clipShape(RoundedRectangle(cornerRadius:18))
    }
}

private struct TripDetail:View {
    @EnvironmentObject private var r:Recorder
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    let item:Summary
    @State private var trip:Trip?
    @State private var selected:Int?
    @State private var editing = false
    @State private var removing = false
    @State private var uploadTarget:String?
    @State private var exporting = false
    @State private var reset = 0
    @State private var failed = false
    private var places:TripPlaces { r.namedTrips[item.id] ?? TripPlaces() }
    private var focus:Fix? {
        if let selected, let trip, trip.markers.indices.contains(selected) { return trip.markers[selected] }
        return nil
    }
    private var state:TransferState { r.transfer(item.id,server) }

    var body:some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing:14) {
                    if !item.preview.isEmpty {
                        TrackMap(paths:item.preview,marks:trip?.markers ?? [],focus:focus,reset:reset,interactive:true,completed:true,selectedMark:selected,onMark:{ i in selected = i })
                            .frame(height:246).id("map")
                            .overlay(alignment:.topTrailing) {
                                if selected != nil {
                                    Button("全程") { selected = nil; reset += 1 }.padding(10).background(.regularMaterial,in:Capsule()).padding()
                                }
                            }
                    }
                    VStack(spacing:14) {
                        HStack {
                            Text(stamp(item.date)).font(.caption).foregroundStyle(.secondary)
                            state.badge
                            Spacer()
                            Button { editing = true } label: { Label("编辑起终点",systemImage:"pencil").font(.footnote) }
                        }
                        place(places.start,color:.lime,fallback:"起点未填写")
                        place(places.end,color:.orange,fallback:"终点未填写")
                        HStack(spacing:2) {
                            metric("里程 km",km(item.meters))
                            metric("行程用时",clock(item.seconds))
                            metric("录像段数",trip.map { String($0.cameraEvents.filter { $0.kind == .start }.count) } ?? "—")
                        }.padding(.vertical,16).background(Color.tile,in:RoundedRectangle(cornerRadius:16))
                        HStack {
                            Text("精彩标记").font(.headline)
                            Spacer()
                            Text("\(item.count) 个点 · \(item.marks) 个标记").foregroundStyle(.secondary).font(.footnote)
                        }
                        if let trip {
                            ForEach(trip.markers.indices,id:\.self) { i in
                                Button {
                                    selected = i
                                    reset += 1
                                    withAnimation { proxy.scrollTo("map",anchor:.top) }
                                } label: {
                                    HStack {
                                        Image(systemName:"flag.fill").foregroundStyle(.yellow)
                                        Text(trip.labels[i] ?? "标记 \(i+1)")
                                        Spacer()
                                        Text(trip.markers[i].date,style:.time).monospacedDigit()
                                    }.font(.subheadline).padding(12)
                                        .background(selected == i ? Color.lime.opacity(0.15) : Color.tile,in:RoundedRectangle(cornerRadius:12))
                                }.buttonStyle(.plain)
                            }
                        } else if failed { Text("行程明细读取失败").foregroundStyle(.orange) }
                        actions
                    }.padding(.horizontal,16)
                }.padding(.bottom,20)
            }
        }.background(Color.ink).navigationTitle("行程详情").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("编辑起终点") { editing = true }
                Button("删除本机行程",role:.destructive) { removing = true }
            } label: { Image(systemName:"ellipsis") }
        }
        .task(id:item.id) {
            do { trip = try await r.readTrip(item.id) } catch { failed = true }
        }
        .sheet(isPresented:$editing) { PlaceEditor(tripID:item.id,current:places) }
        .confirmationDialog("删除本机行程后无法恢复。",isPresented:$removing,titleVisibility:.visible) {
            Button("确认删除",role:.destructive) {
                r.remove(item)
                if !r.history.contains(where:{ $0.id == item.id }) { dismiss() }
            }
        }
    }

    private var actions:some View {
        HStack {
            Button { exporting = true } label:{ Label("导出 GPX",systemImage:"square.and.arrow.up") }
                .buttonStyle(ActionStyle(bright:false))
                .confirmationDialog("导出行程",isPresented:$exporting) {
                    Button("导出完整 GPX") { r.export(item) }
                    if item.preview.count > 1 { Button("按行驶段导出") { r.export(item,separate:true) } }
                }
            Button(state == .sent || state == .sending ? "查看同步" : "传至途影") {
                if state == .sent || state == .sending { r.tab = 2 }
                else { uploadTarget = server }
            }.buttonStyle(ActionStyle())
            .disabled(r.sending != nil && r.sending != item.id)
            .confirmationDialog("确认上传完整 GPX 到 \(uploadTarget ?? "")？",isPresented:Binding(get:{ uploadTarget != nil },set:{ if !$0 { uploadTarget = nil } }),titleVisibility:.visible,presenting:uploadTarget) { address in
                Button("确认上传") { r.sendOnce(item,to:address); r.tab = 2 }
            } message:{ _ in Text("包含位置、时间、地名和标记。免登录网页的访问者可以查看。") }
        }.disabled(item.meters < 0.02 || r.preparing)
    }
    private func metric(_ label:String,_ value:String)->some View {
        VStack { Text(value).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity)
    }
    private func place(_ name:String,color:Color,fallback:String)->some View {
        HStack {
            Circle().fill(color).frame(width:10,height:10)
            Text(name.isEmpty ? fallback : name).font(.headline)
            Spacer()
        }
    }
}

struct TransferPage:View {
    @EnvironmentObject private var r:Recorder
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var confirming = false
    private var automatic:Bool { r.outbox.confirmed == server }
    private var waiting:Int { r.outbox.waiting.filter { $0.server == server }.count }
    private var delivered:Int { r.outbox.delivered.filter { $0.server == server }.count }
    private var records:[Summary] {
        let items = r.history.filter { r.transfer($0.id,server) != .local }
        return items.filter { r.transfer($0.id,server) != .sent } + items.filter { r.transfer($0.id,server) == .sent }
    }
    private var title:String {
        if r.sending != nil { return r.transferProgress >= 1 ? "等待服务器确认" : "正在同步" }
        if r.lastUploadFailed { return "同步未完成" }
        if waiting > 0 { return "\(waiting) 条行程待同步" }
        return delivered > 0 ? "同步完成" : "暂无同步记录"
    }
    private func pick() { r.detailID = nil; r.tab = 1 }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing:16) {
                    hero
                    VStack(spacing:14) {
                        Toggle("行程结束后自动同步",isOn:Binding(get:{automatic},set:{ on in
                            if on { confirming = true } else { r.confirmServer(nil) }
                        }))
                        Divider()
                        NavigationLink { AddressEditor(current:server) } label:{
                            HStack {
                                Label("同步地址",systemImage:"server.rack")
                                Spacer()
                                Text(URL(string:server)?.host ?? server).foregroundStyle(.secondary).lineLimit(1)
                                Image(systemName:"chevron.right").font(.caption)
                            }
                        }.buttonStyle(.plain)
                    }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:17))
                    if !r.syncMessage.isEmpty {
                        Text(r.syncMessage).font(.footnote).foregroundStyle(r.lastUploadFailed ? Color.orange : Color.secondary)
                    }
                    HStack {
                        Text("同步记录").font(.headline)
                        Spacer()
                        Button("选择行程 ›") { pick() }.font(.subheadline)
                    }
                    ForEach(records) { item in
                        Button { r.detailID = item.id; r.tab = 1 } label: {
                            HStack(spacing:12) {
                                Image(systemName:"point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Color.lime)
                                    .frame(width:42,height:42).background(Color.lime.opacity(0.08),in:RoundedRectangle(cornerRadius:11))
                                VStack(alignment:.leading,spacing:5) {
                                    Text(r.name(item)).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                                    Text("\(stamp(item.date)) · \(km(item.meters)) km").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                r.transfer(item.id,server).badge.fixedSize()
                            }.padding(12).background(Color.tile,in:RoundedRectangle(cornerRadius:15))
                        }.buttonStyle(.plain)
                    }
                    if let item = r.history.first(where:{ $0.meters >= 0.02 }) {
                        Button("导出最近行程 GPX") { r.export(item) }.buttonStyle(ActionStyle(bright:false))
                    }
                    if let url = URL(string:server) { Link("打开途影网页",destination:url) }
                    Text("自动同步仅上传开启后保存的新行程。断网时保留队列，回到前台会重试。关闭后可在详情中单次上传。").font(.footnote).foregroundStyle(.secondary)
                }.padding(17)
            }.background(Color.ink).navigationTitle("同步")
            .alert("确认自动上传到此服务器？",isPresented:$confirming) {
                Button("取消",role:.cancel) {}
                Button("确认开启") { r.confirmServer(server) }
            } message: {
                Text("\(server)\n将发送完整 GPX，含位置、时间、地名和标记。免登录网页的访问者均可查看。请仅使用可信 VPN 或 HTTPS 地址。")
            }
        }
    }

    private var hero:some View {
        VStack(spacing:11) {
            ZStack {
                ForEach(0..<2,id:\.self) { i in
                    Ellipse().stroke(Color.lime.opacity(0.34),style:StrokeStyle(lineWidth:1,dash:[3,5]))
                        .frame(width:150,height:74).rotationEffect(.degrees(i == 0 ? 17 : -17))
                }
                Image(systemName:r.lastUploadFailed ? "exclamationmark.icloud" : "icloud.and.arrow.up")
                    .font(.system(size:50,weight:.light)).foregroundStyle(r.lastUploadFailed ? Color.orange : Color.lime)
            }.frame(height:98)
            Text(title).font(.title2.bold())
            Text("\(delivered) 条已同步  ·  同步后保留本机行程").font(.footnote).foregroundStyle(.secondary)
            if r.sending != nil {
                ProgressView(value:r.transferProgress).tint(.lime)
                Text("上传 \(Int(r.transferProgress * 100))%").font(.footnote).monospacedDigit()
            } else {
                Button(waiting > 0 && automatic ? "立即重试" : "选择行程") {
                    if waiting > 0 && automatic { r.sendWaiting() } else { pick() }
                }.buttonStyle(ActionStyle())
            }
        }.padding().background(LinearGradient(colors:[Color.lime.opacity(0.09),.tile],startPoint:.top,endPoint:.bottom),in:RoundedRectangle(cornerRadius:21))
    }
}
struct SettingsPage: View {
    @ObservedObject var camera:CameraLink
    @State private var speech = false
    @EnvironmentObject private var maps: MapSettings
    @EnvironmentObject private var r: Recorder
    @AppStorage("economy") private var economy = false
    @AppStorage("walking") private var walking = false
    @State private var showCamera = false
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showCamera = true } label: {
                        HStack(spacing:14) {
                            Image(systemName:"camera.fill").font(.title).foregroundStyle(.white)
                                .frame(width:59,height:46).background(Color.black.opacity(0.4),in:RoundedRectangle(cornerRadius:12))
                            VStack(alignment:.leading,spacing:5) {
                                Text("Action 5 Pro").font(.title3.bold()).foregroundStyle(.white)
                                Text(camera.ready ? "● 已连接" + (camera.reading?.battery.map { "  电量 \($0)%" } ?? "") : "点击连接")
                                    .font(.subheadline)
                            }
                            Spacer()
                            Image(systemName:"chevron.right").foregroundStyle(.secondary)
                        }.padding(.vertical,7)
                    }.sheet(isPresented:$showCamera) { CameraPanel(camera:camera) }
                }
                Section("相机与语音") {
                    Toggle("打开 App 自动连接",isOn:$camera.autoConnect)
                    Toggle("开录后推送 GPS",isOn:$camera.pushOnRecord)
                    DisclosureGroup("Siri 语音控制",isExpanded:$speech) {
                        Text("用途影轨迹开始录像\n用途影轨迹标记精彩片段\n让途影轨迹切换到超级夜景")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section("地图显示") {
                    Button { maps.showSetup = true } label: {
                        HStack {
                            Label("高德地图", systemImage: "map").foregroundStyle(.white)
                            Spacer()
                            Text(maps.usingAMap ? "已启用" : "设置 iOS Key")
                            Image(systemName: "chevron.right").font(.footnote)
                        }
                    }
                }
                Section {
                    Picker(selection: $economy) {
                        Text("高精度").tag(false)
                        Text("约十米").tag(true)
                    } label: { Label("定位精度", systemImage: "location") }
                    Picker(selection: $walking) {
                        Text("自驾").tag(false)
                        Text("步行").tag(true)
                    } label: { Label("活动类型", systemImage: "figure.walk") }
                    LabeledContent("自动暂停", value: "关闭")
                } header: { Text("轨迹记录") } footer: {
                    Text("下次开始或继续时生效。锁屏期间仍会定位，可能增加耗电。GPS 信号和系统调度会影响采样频率。")
                }
                LiveSettings(live:r.live)
                Section {
                    NavigationLink { AddressEditor(current:server) } label: { ServerLabel(value:server) }
                    if let address = SyncAddress.normalized(server), let url = URL(string: address) {
                        Link(destination: url) {
                            Label("在浏览器中打开途影", systemImage: "safari")
                        }
                    }
                } header: { Text("数据同步") } footer: {
                    Text("请到「同步」页开启自动上传。地点联想通过此地址查询，使用内网地址时请连接家庭网络或 VPN。")
                }
                Section("本地存储") {
                    LabeledContent("已保存行程", value: "\(r.history.count) 次")
                    Button { r.tab = 1 } label: { Label("管理并导出 GPX", systemImage: "square.and.arrow.up") }
                    Button { r.tab = 2 } label: { Label("传到途影", systemImage: "arrow.up.circle") }
                }
                Section {
                    Text("定位仅在你启动记录后使用。路线文件不参与云备份。卸载前请先导出需要保留的行程。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } header: { Text("隐私") }
                HStack {
                    Spacer()
                    Image(systemName: "mountain.2").foregroundStyle(Color.lime)
                    Text("途影轨迹  " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")).foregroundStyle(.secondary)
                    Spacer()
                }.listRowBackground(Color.clear)
            }.scrollContentBackground(.hidden).background(Color.ink).navigationTitle("设置")
        }
    }
}

private struct ServerLabel: View {
    let value: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "server.rack").foregroundStyle(Color.lime)
            VStack(alignment: .leading, spacing: 4) {
                Text("同步地址").foregroundStyle(.primary)
                Text(verbatim: value).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }
}

private struct AddressEditor: View {
    let current: String
    var body: some View {
        Form { AddressForm(current: current) }
            .navigationTitle("同步地址")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.ink)
    }
}

private struct AddressForm: View {
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var draft: String
    @FocusState private var editing: Bool
    @State private var saved = false

    init(current: String) { _draft = State(initialValue: current) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("同步地址", systemImage: "server.rack")
            HStack {
                TextField(SyncAddress.defaultValue, text: $draft)
                    .accessibilityLabel("服务器地址")
                    .font(.callout.monospaced())
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { editing = false }
                if !draft.isEmpty {
                    Button {
                        draft = ""
                        editing = true
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless).accessibilityLabel("清空地址")
                }
            }.padding(.horizontal, 10).frame(minHeight: 44)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            let normalized = SyncAddress.normalized(draft)
            HStack {
                Button("恢复默认") {
                    draft = SyncAddress.defaultValue
                    editing = false
                }.buttonStyle(.borderless).tint(.white)
                Spacer()
                Button(saved ? "已保存" : "保存") {
                    guard let value = normalized else { return }
                    server = value
                    draft = value
                    editing = false
                    saved = true
                }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(normalized == nil)
            }
            if normalized == nil {
                Text("请输入 HTTP 或 HTTPS 地址，不含账号、密码或查询参数。").font(.footnote).foregroundStyle(.orange)
            } else if normalized != server {
                Text("点击保存后生效").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: server) { _, value in draft = value }
        .onChange(of: draft) { _, value in if value != server { saved = false } }
    }
}

private struct LiveSettings: View {
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.scenePhase) private var phase
    @ObservedObject var live: LiveCoordinator

    var body: some View {
        Section {
            Toggle("灵动岛与锁屏", isOn: $live.enabled)
                .onChange(of: live.enabled) { _, on in
                    live.checkAvailability()
                    live.refresh(recorder, start: on)
                }
            if live.enabled {
                Toggle("锁屏显示起终点", isOn: $live.showRoute)
                    .onChange(of: live.showRoute) { _, _ in live.refresh(recorder) }
                if let issue = live.issue {
                    Text(issue).font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("实时活动")
        } footer: {
            Text("记录时显示里程、时速和用时。开启起终点后，锁屏可能显示你填写的地点。关闭实时活动不影响定位。")
        }
        .onAppear { live.checkAvailability() }
        .onChange(of: phase) { _, value in if value == .active { live.checkAvailability() } }
    }
}
