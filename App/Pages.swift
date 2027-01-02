import SwiftUI

private enum TransferState: String {
    case sent = "已同步", waiting = "待同步", sending = "同步中", local = "仅本机"
    var uploadLabel: String {
        switch self {
        case .sent: return "重新推送"
        case .sending: return "查看同步"
        default: return "传至途影"
        }
    }
    var uploadNotice: String {
        let privacy = "完整 GPX 含位置、时间、地名和标记，免登录网页的访问者可查看。"
        guard self == .sent else { return privacy }
        return "网页已删除的行程可重新添加。相同文件会跳过，修改过地名或标记可能新增行程。\n" + privacy
    }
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
        Label(rawValue,systemImage:icon).labelStyle(.titleAndIcon).font(.caption.weight(.medium)).foregroundStyle(color)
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
    @Environment(\.verticalSizeClass) private var vertical
    @State private var selection:UUID?
    @EnvironmentObject private var tray:ActionTray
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
            Group {
                if vertical == .compact { wideHistory }
                else { historyList }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.ink).toolbar(.hidden,for:.navigationBar)
            #if DEBUG && targetEnvironment(simulator)
            .task {
                if ProcessInfo.processInfo.environment["TRAIL_CAPTURE"] == "detail" || ProcessInfo.processInfo.environment["TRAIL_CAPTURE"] == "detailMenu" { r.detailID = r.history.first?.id }
            }
            #endif
            .navigationDestination(item:$r.detailID) { id in
                if let item = r.history.first(where: { $0.id == id }) { TripDetail(item:item) }
            }
            .confirmationDialog("确定删除本机行程？删除后无法恢复。",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { item in
                Button("删除",role:.destructive) { r.remove(item) }
            }
        }
    }

    private var wideHistory:some View {
        let items = results
        let current = items.first { $0.id == selection } ?? items.first
        return HStack(spacing:13) {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text("行程").font(.title2.bold())
                        Menu(filter) {
                            ForEach(["全部","已标记","待同步","已同步"],id:\.self) { value in
                                Button(value) { filter = value }
                            }
                        }.font(.subheadline)
                        Spacer()
                        Button {
                            searching.toggle()
                            if searching { focused = true } else { query = "" }
                        } label:{ RoundTool(symbol:searching ? "xmark" : "magnifyingglass") }
                            .accessibilityLabel(searching ? "取消搜索" : "搜索行程")
                    }
                    if searching {
                        TextField("搜索起终点或日期",text:$query).focused($focused).textFieldStyle(.roundedBorder)
                    }
                    if r.trip != nil {
                        Button("返回行程记录") { r.tab = 0 }.font(.footnote.bold()).frame(minHeight:36)
                    }
                    ForEach(items) { item in
                        wideRow(item,active:item.id == current?.id)
                    }
                    if !r.history.isEmpty { overview }
                }
            }.frame(maxWidth:285)
            if let current {
                VStack(spacing:8) {
                    if current.preview.isEmpty {
                        Color.tile.overlay(Text("暂无有效位置"))
                    } else {
                        TrackMap(paths:current.preview,interactive:true,completed:true).id(current.id)
                    }
                    HStack {
                        Text(r.name(current)).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        r.transfer(current.id,server).badge.fixedSize()
                    }.padding(.horizontal,12)
                    HStack {
                        Text(clock(current.seconds)).monospacedDigit()
                        Label(String(current.marks),systemImage:"flag")
                        Spacer()
                        Button("查看详情") { r.detailID = current.id }.frame(minHeight:42)
                        Button { showTripActions(current) } label:{ Image(systemName:"ellipsis").frame(width:38,height:42) }
                            .accessibilityLabel("行程操作")
                    }.padding(.horizontal,12).font(.subheadline)
                }.background(Color.tile,in:RoundedRectangle(cornerRadius:17)).clipShape(RoundedRectangle(cornerRadius:17))
            } else {
                ContentUnavailableView(r.history.isEmpty ? "还没有行程" : "没有匹配的行程",systemImage:"map")
            }
        }.padding(12)
    }

    private func wideRow(_ item:Summary,active:Bool) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(r.name(item)).font(.headline).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(active ? Color.lime : .white)
            Text(stamp(item.date) + " · " + km(item.meters) + " km").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
            .background(active ? Color.lime.opacity(0.12) : Color.tile,in:RoundedRectangle(cornerRadius:13))
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration:0.45).exclusively(before:TapGesture()).onEnded { action in
                switch action {
                case .first: showTripActions(item)
                case .second: selection = item.id
                }
            })
            .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton)
            .accessibilityAction { selection = item.id }
            .accessibilityAction(named:"更多操作") { showTripActions(item) }
    }

    private var historyList:some View {
            ScrollView {
                LazyVStack(spacing:14) {
                    HStack {
                        Text("行程").font(.largeTitle.bold())
                        Spacer()
                        Button {
                            searching.toggle()
                            if searching { focused = true } else { query = "" }
                        } label: { RoundTool(symbol:searching ? "xmark" : "magnifyingglass") }
                        .accessibilityLabel(searching ? "取消搜索" : "搜索行程")
                    }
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
                        card(item)
                            .contentShape(Rectangle())
                            .gesture(LongPressGesture(minimumDuration:0.45).exclusively(before:TapGesture())
                                .onEnded { action in
                                    switch action {
                                    case .first: showTripActions(item)
                                    case .second: r.detailID = item.id
                                    }
                                })
                            .accessibilityElement(children:.combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { r.detailID = item.id }
                            .accessibilityAction(named:"更多操作") { showTripActions(item) }
                    }
                }.padding(.horizontal,17).padding(.vertical,12)
            }
    }

    private func showTripActions(_ item:Summary) {
        focused = false
        var actions = [TrayItem("map","查看详情") { r.detailID = item.id }]
        if item.meters >= 0.02 {
            actions.append(TrayItem("square.and.arrow.up","导出 GPX") { r.export(item) })
        }
        actions.append(TrayItem("trash","删除本机行程",danger:true) { removing = item })
        tray.show(r.name(item),actions)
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
                Text("\(cal.component(.month,from:Date())) 月行驶里程").font(.subheadline).foregroundStyle(.secondary)
                HStack(alignment:.firstTextBaseline) {
                    Text(km(total)).font(.system(size:36,weight:.bold,design:.rounded))
                    Text("km").foregroundStyle(.secondary)
                }
                Text("\(list.count) 次行程  ·  " + (hours > 0 && hours < 0.1 ? "\(max(1,Int(hours*60))) 分钟" : "\(String(format:"%.1f",hours)) 小时")).foregroundStyle(.secondary).font(.footnote)
            }
            Spacer()
            HStack(alignment:.bottom,spacing:5) {
                ForEach(sums.indices,id:\.self) { i in
                    Capsule().fill(LinearGradient(colors:sums[i] > 0 ? [Color.lime,Color.lime.opacity(0.42)] : [.gray,.gray],startPoint:.top,endPoint:.bottom))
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
    @EnvironmentObject private var tray:ActionTray
    @State private var uploadTarget:String?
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
                    routeMap.id("map")
                    VStack(spacing:14) {
                        HStack {
                            Text(stamp(item.date)).font(.caption).foregroundStyle(.secondary)
                            state.badge
                            Spacer()
                            Button { editing = true } label: { Label("编辑起终点",systemImage:"pencil").font(.footnote) }
                        }
                        VStack(spacing:9) {
                            place(places.start,color:.lime,fallback:"起点未填写")
                            place(places.end,color:.orange,fallback:"终点未填写")
                        }.background(alignment:.leading) {
                            Rectangle().fill(.white.opacity(0.35)).frame(width:1,height:22).padding(.leading,4)
                        }
                        HStack(spacing:2) {
                            metric("里程 km",km(item.meters))
                            Divider().frame(height:36)
                            metric("行程用时",clock(item.seconds))
                            Divider().frame(height:36)
                            metric("录像段数",trip.map { String($0.cameraEvents.filter { $0.kind == .start }.count) } ?? "—")
                        }.padding(.vertical,16).background(Color.tile,in:RoundedRectangle(cornerRadius:16))
                        HStack {
                            Text("精彩标记").font(.headline)
                            Spacer()
                            Text("\(item.marks) 个").foregroundStyle(.secondary).font(.footnote)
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
                                        Text(trip.labels[i] ?? String(format:"标记 %02d",i+1))
                                        Spacer()
                                        Text(clock(trip.markerOffsets[i])).monospacedDigit()
                                    }.font(.subheadline).padding(12)
                                        .background(selected == i ? Color.lime.opacity(0.15) : Color.tile,in:RoundedRectangle(cornerRadius:12))
                                }.buttonStyle(.plain)
                            }
                        } else if failed { Text("行程明细读取失败").foregroundStyle(.orange) }
                        actions
                    }.padding(.horizontal,16)
                }.padding(.bottom,20)
            }
        }.background(Color.ink).toolbar(.hidden,for:.navigationBar)
        .task(id:item.id) {
            do { trip = try await r.readTrip(item.id) } catch { failed = true }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["TRAIL_CAPTURE"] == "detailMenu" { options() }
            #endif
        }
        .sheet(isPresented:$editing) { PlaceEditor(tripID:item.id,current:places) }
    }

    private var routeMap:some View {
        ZStack(alignment:.top) {
            if !item.preview.isEmpty {
                TrackMap(paths:item.preview,marks:trip?.markers ?? [],focus:focus,reset:reset,interactive:true,completed:true,selectedMark:selected,onMark:{ i in selected = i })
            } else {
                Color.tile.overlay(Text("暂无有效位置"))
            }
            HStack {
                Button { dismiss() } label: { RoundTool(symbol:"chevron.left") }.accessibilityLabel("返回行程")
                Spacer()
                if selected != nil {
                    Button("全程") { selected = nil; reset += 1 }
                        .padding(10).background(Color.ink.opacity(0.88),in:Capsule())
                }
                Button { options() } label:{ RoundTool(symbol:"ellipsis") }.accessibilityLabel("行程操作")
            }.padding(16)
        }.frame(height:item.preview.isEmpty ? 132 : 249)
    }

    private func options() {
        tray.show("行程操作",[
            TrayItem("pencil","编辑起终点") { editing = true },
            TrayItem("trash","删除本机行程",danger:true) {
                tray.show("删除本机行程后无法恢复",[
                    TrayItem("trash","确认删除",danger:true) {
                        r.remove(item)
                        if !r.history.contains(where:{ $0.id == item.id }) { dismiss() }
                    }
                ])
            }
        ])
    }

    private var actions:some View {
        HStack {
            Button {
                var rows = [TrayItem("square.and.arrow.up","导出完整 GPX") { r.export(item) }]
                if item.preview.count > 1 { rows.append(TrayItem("point.topleft.down.to.point.bottomright.curvepath","按行驶段导出") { r.export(item,separate:true) }) }
                tray.show("导出 GPX",rows)
            } label:{ Label("导出 GPX",systemImage:"square.and.arrow.up") }
                .buttonStyle(ActionStyle(bright:false))
            Button(state.uploadLabel) {
                if state == .sending { r.tab = 2 }
                else { uploadTarget = server }
            }.buttonStyle(ActionStyle())
            .disabled(r.sending != nil && r.sending != item.id)
            .confirmationDialog("确认发送至 \(uploadTarget ?? "")？",isPresented:Binding(get:{ uploadTarget != nil },set:{ if !$0 { uploadTarget = nil } }),titleVisibility:.visible,presenting:uploadTarget) { address in
                Button(state.uploadLabel) { r.sendOnce(item,to:address); r.tab = 2 }
            } message:{ _ in Text(state.uploadNotice) }
        }.disabled(item.meters < 0.02 || r.preparing)
    }
    private func metric(_ label:String,_ value:String)->some View {
        VStack { Text(value).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity)
    }
    private func place(_ name:String,color:Color,fallback:String)->some View {
        HStack {
            Circle().strokeBorder(color,lineWidth:3).frame(width:10,height:10)
            Text(name.isEmpty ? fallback : name).font(.headline)
            Spacer()
        }
    }
}

struct TransferPage:View {
    @Environment(\.verticalSizeClass) private var vertical
    @EnvironmentObject private var r:Recorder
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var confirming = false
    @State private var picking = false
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
    private func pick() { picking = true }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing:16) {
                    HStack {
                        Text("同步").font(.largeTitle.bold())
                        Spacer()
                        NavigationLink { AddressEditor(current:server) } label:{
                            HStack(spacing:5) {
                                Circle().frame(width:7,height:7)
                                Text(r.lastUploadFailed ? "同步失败" : r.sending != nil ? "同步中" : automatic ? "自动同步" : "手动同步")
                                Image(systemName:"chevron.right")
                            }.font(.footnote).foregroundStyle(r.lastUploadFailed ? Color.orange : .lime)
                        }
                    }
                    let layout = vertical == .compact
                        ? AnyLayout(HStackLayout(alignment:.top,spacing:16))
                        : AnyLayout(VStackLayout(spacing:16))
                    layout {
                        VStack(alignment:.leading,spacing:16) {
                            RecordingSyncEntry(phone:r.phone)
                            hero
                        }.frame(maxWidth:.infinity)
                        VStack(alignment:.leading,spacing:16) {
                            VStack(spacing:14) {
                                Toggle(isOn:Binding(get:{automatic},set:{ on in
                                    if on { confirming = true } else { r.confirmServer(nil) }
                                })) { Label("行程结束后自动同步",systemImage:"arrow.triangle.2.circlepath") }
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
                                Text("行程同步记录").font(.headline)
                                Spacer()
                                Button("选择行程 ›") { pick() }.font(.subheadline)
                            }
                            LazyVStack(spacing:0) {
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
                                    }.padding(12).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            }.background(Color.tile,in:RoundedRectangle(cornerRadius:16))
                            if let item = r.history.first(where:{ $0.meters >= 0.02 }) {
                                Button("导出最近行程 GPX") { r.export(item) }.buttonStyle(ActionStyle(bright:false))
                            }
                            if let url = URL(string:server) { Link("打开途影网页",destination:url) }
                            Text("自动同步仅上传开启后保存的新行程。断网时保留队列，回到前台会重试。关闭后可在详情中单次上传。").font(.footnote).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity)
                    }
                }.padding(17)
            }.background(Color.ink).toolbar(.hidden,for:.navigationBar)
            .sheet(isPresented:$picking) { TransferPicker(server:server) }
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
                Button(waiting > 0 && automatic ? (r.lastUploadFailed ? "立即重试" : "立即同步") : "选择行程", systemImage:"icloud.and.arrow.up") {
                    if waiting > 0 && automatic { r.sendWaiting() } else { pick() }
                }.buttonStyle(ActionStyle())
            }
        }.padding().background(LinearGradient(colors:[Color.lime.opacity(0.09),.tile],startPoint:.top,endPoint:.bottom),in:RoundedRectangle(cornerRadius:21))
    }
}
struct RoundTool:View {
    let symbol:String
    var body:some View {
        Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundStyle(.white)
            .frame(width:42,height:42).background(Color(red:0.12,green:0.15,blue:0.18).opacity(0.94),in:Circle())
            .overlay(Circle().stroke(.white.opacity(0.16))).frame(width:44,height:44)
    }
}

private struct TransferPicker:View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var r:Recorder
    @State private var selected:Summary?
    let server:String
    private var eligible:[Summary] {
        r.history.filter { $0.meters >= 0.02 }
    }
    var body:some View {
        ScrollView {
            VStack(spacing:12) {
                HStack {
                    Text("选择行程").font(.title2.bold())
                    Spacer()
                    Button("取消") { dismiss() }
                }
                if eligible.isEmpty { Text("没有可上传的行程").padding(.vertical,36) }
                else {
                    Text("网页删除后，点已同步的行程可重新推送。")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                }
                ForEach(eligible) { item in
                    Button { selected = item } label:{
                        HStack {
                            VStack(alignment:.leading,spacing:5) {
                                Text(r.name(item)).font(.headline)
                                Text("\(stamp(item.date)) · \(km(item.meters)) km").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            let status = r.transfer(item.id,server)
                            if status == .sent {
                                Label(status.uploadLabel,systemImage:"arrow.clockwise")
                                    .font(.footnote.bold()).foregroundStyle(Color.lime).fixedSize()
                            } else { status.badge.fixedSize() }
                        }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:15))
                    }.buttonStyle(.plain).disabled(r.sending != nil)
                }
            }.padding(20)
        }.background(Color.ink).presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        .alert("确认发送至 \(server)？",isPresented:Binding(get:{selected != nil},set:{ if !$0 { selected = nil } }),presenting:selected) { item in
            Button("取消",role:.cancel) {}
            Button(r.transfer(item.id,server).uploadLabel) { r.sendOnce(item,to:server); dismiss() }
        } message:{ item in Text("\(r.name(item))\n\(r.transfer(item.id,server).uploadNotice)") }
    }
}

struct SettingsPage: View {
    @Environment(\.verticalSizeClass) private var vertical
    @AppStorage(ScreenPreference.key) private var direction:ScreenPreference = .automatic
    @ObservedObject var camera:CameraLink
    @EnvironmentObject private var maps:MapSettings
    @EnvironmentObject private var r:Recorder
    @EnvironmentObject private var tray:ActionTray
    @AppStorage("locationMode") private var locationMode: LocationMode = LocationMode.preference(.standard)
    @AppStorage("walking") private var walking = false
    @State private var showCamera = false
    @State private var info:InfoPanel?
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    enum InfoPanel:String,Identifiable {
        case privacy = "隐私与数据", voice = "Siri 语音控制"
        var id:String { rawValue }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    HStack {
                        Text("设置").font(.largeTitle.bold())
                        Spacer()
                        Button { info = .privacy } label:{ RoundTool(symbol:"checkmark.shield") }.accessibilityLabel("隐私与数据")
                    }
                    let layout = vertical == .compact
                        ? AnyLayout(HStackLayout(alignment:.top,spacing:16))
                        : AnyLayout(VStackLayout(spacing:14))
                    layout {
                        VStack(alignment:.leading,spacing:14) {
                            device
                            group("屏幕方向") {
                                Picker("屏幕方向",selection:$direction) {
                                    ForEach(ScreenPreference.allCases,id:\.rawValue) { item in
                                        Text(item.rawValue).tag(item)
                                    }
                                }.pickerStyle(.segmented)
                                Text("横放时使用左右布局。旋转屏幕不会改变已开始录像的文件方向。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            group("相机与语音") {
                                Toggle(isOn:$camera.autoConnect) { row("antenna.radiowaves.left.and.right","A 机位自动连接") }
                                Divider()
                                Button { info = .voice } label:{ row("waveform","Siri 语音控制","查看口令") }
                            }
                        }.frame(maxWidth:.infinity)
                        VStack(alignment:.leading,spacing:14) {
                            group("地图与记录") {
                                Button { maps.showSetup = true } label:{ row("map","地图显示",maps.usingAMap ? "高德地图" : "系统地图") }
                                Divider()
                                Button { tray.show("定位精度 · 下次开始或继续时生效",[
                                    TrayItem("sparkles","智能 · 自驾接电自动增强") { locationMode = .smart },
                                    TrayItem("location.fill","高精度") { locationMode = .high },
                                    TrayItem("location.north.line.fill","导航级 · 仅接电生效") { locationMode = .navigation },
                                    TrayItem("location.circle","约十米") { locationMode = .economy }
                                ]) } label:{ row("location","定位精度",locationMode.title) }
                                Divider()
                                Button { tray.show("活动类型 · 下次开始或继续时生效",[
                                    TrayItem("car","自驾") { walking = false },
                                    TrayItem("figure.walk","步行") { walking = true }
                                ]) } label:{ row(walking ? "figure.walk" : "car","活动类型",walking ? "步行" : "自驾") }
                                Divider()
                                LiveSettings(live:r.live)
                            }
                            group("同步与本机数据") {
                                NavigationLink { AddressEditor(current:server) } label:{
                                    row("server.rack","同步地址",URL(string:server)?.host ?? server)
                                }
                                Divider()
                                Button { r.tab = 2 } label:{ row("cloud","行程同步",r.outbox.confirmed == server ? "自动" : "手动") }
                                Divider()
                                Button { r.detailID = nil; r.tab = 1 } label:{ row("externaldrive","本机行程","\(r.history.count) 次") }
                                if let address = SyncAddress.normalized(server),let url = URL(string:address) {
                                    Divider()
                                    Link(destination:url) { row("safari","打开途影网页","浏览器") }
                                }
                            }
                        }.frame(maxWidth:.infinity)
                    }
                    Text("途影轨迹  " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""))
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical)
                }.padding(.horizontal,18).padding(.vertical,12)
            }.background(Color.ink).toolbar(.hidden,for:.navigationBar)
            .sheet(isPresented:$showCamera) { CameraPanel(camera:camera) }
            .sheet(item:$info) { panel in infoView(panel) }
        }
    }

    private var device:some View {
        Button { showCamera = true } label:{
            HStack(spacing:14) {
                CameraBadge().frame(width:67,height:43)
                VStack(alignment:.leading,spacing:6) {
                    Text("相机与多机位").font(.title3.bold())
                    HStack {
                        Text(camera.ready ? "● 已连接" : camera.connecting ? "连接中…" : "点击连接").foregroundStyle(Color.lime)
                        if camera.ready,let battery = camera.reading?.battery { Text("电量 \(battery)%").foregroundStyle(.secondary) }
                    }.font(.footnote)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(17).background(LinearGradient(colors:[Color(white:0.18),Color.tile],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:17))
        }.buttonStyle(.plain)
    }

    private func row(_ icon:String,_ label:String,_ value:String? = nil) -> some View {
        HStack(spacing:10) {
            Image(systemName:icon).frame(width:20).foregroundStyle(.secondary)
            Text(label)
            if let value {
                Spacer()
                Text(value).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(minHeight:49).contentShape(Rectangle())
    }

    private func group<Rows:View>(_ title:String,@ViewBuilder rows:()->Rows) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            VStack(spacing:0) { rows() }.buttonStyle(.plain).font(.subheadline.weight(.medium))
                .padding(.horizontal,14).background(Color.tile,in:RoundedRectangle(cornerRadius:16))
        }
    }

    private func infoView(_ panel:InfoPanel) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Text(panel.rawValue).font(.title2.bold())
                if panel == .voice {
                    ForEach(["用途影轨迹开始录像","用途影轨迹停止录像","用途影轨迹继续录像","用途影轨迹全部开始录像","用途影轨迹全部停止录像","用途影轨迹标记精彩片段","查询途影轨迹相机状态","让途影轨迹切换到超级夜景","用途影轨迹结束行程"],id:\.self) { phrase in
                        Label(phrase,systemImage:"waveform").frame(maxWidth:.infinity,alignment:.leading)
                    }
                } else {
                    Text("授权后在记录页单次定位，仅显示地图。记录行程或联动待命会持续定位，锁屏后仍有耗电。")
                    Text("锁屏显示起终点时，他人可能看到地名。")
                    Text("轨迹默认保存在本机。同步会发送完整 GPX 至所选服务器。地点联想也会使用此地址。卸载前请导出需要保留的行程。")
                }
                Button("完成") { info = nil }.buttonStyle(ActionStyle())
            }.padding(22)
        }.background(Color.ink).presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
    }
}

private struct AddressEditor: View {
    let current: String
    var body: some View {
        Form { AddressForm(current: current) }
            .toolbar(.visible,for:.navigationBar)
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
        VStack(spacing:0) {
            Toggle(isOn:$live.enabled) { Label("灵动岛与锁屏实时活动",systemImage:"rectangle.topthird.inset.filled") }.frame(minHeight:49)
                .onChange(of: live.enabled) { _, on in
                    live.checkAvailability()
                    live.refresh(recorder, start: on)
                }
            if live.enabled {
                Divider()
                Toggle(isOn:$live.showRoute) { Label("锁屏显示起终点",systemImage:"eye") }.frame(minHeight:49)
                    .onChange(of: live.showRoute) { _, _ in live.refresh(recorder) }
                if let issue = live.issue {
                    Text(issue).font(.footnote).foregroundStyle(.orange)
                }
            }
        }
        .onAppear { live.checkAvailability() }
        .onChange(of: phase) { _, value in if value == .active { live.checkAvailability() } }
    }
}
