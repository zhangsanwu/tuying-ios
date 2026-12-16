import SwiftUI

struct HistoryPage: View {
    @EnvironmentObject private var r: Recorder
    @State private var removing: Summary?
    @State private var details: UUID?
    private var months: [Date] {
        Set(r.history.compactMap { Calendar.current.dateInterval(of: .month, for: $0.date)?.start }).sorted(by: >)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 16) {
                    if r.trip != nil {
                        Button { r.tab = 0 } label: {
                            Label(r.active ? "返回记录中的行程" : "继续未完成的行程", systemImage: "location.fill")
                        }
                    }
                    if r.history.isEmpty {
                        ContentUnavailableView("还没有已保存的行程", systemImage: "map", description: Text("在记录页开始，暂停后选择结束并保存。"))
                            .padding(.top, 84)
                    }
                    ForEach(months, id: \.self) { month in
                        let items = r.history.filter { Calendar.current.isDate($0.date, equalTo: month, toGranularity: .month) }
                        HStack {
                            Text(month.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month())).font(.headline)
                            Spacer()
                            Text("\(items.count) 次行程　\(km(items.reduce(0) { $0 + $1.meters })) km")
                                .foregroundStyle(.secondary).font(.subheadline)
                        }.padding(.top, 6)
                        ForEach(items) { item in card(item) }
                    }
                }.padding()
            }
            .background(Color.ink)
            .navigationTitle("历史行程")
            .navigationDestination(item: $details) { id in
                if let item = r.history.first(where: { $0.id == id }) {
                    TripDetail(item: item)
                }
            }
            .confirmationDialog("删除后无法恢复这条本地轨迹。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
                Button("删除行程", role: .destructive) { r.remove(item) }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func card(_ item: Summary) -> some View {
        VStack(spacing: 0) {
            Button { details = item.id } label: {
                if item.preview.isEmpty {
                    Text("未采集到有效位置").frame(maxWidth: .infinity, minHeight: 94).foregroundStyle(.secondary)
                } else {
                    TrackMap(paths: item.preview, completed: true).frame(height: 128).allowsHitTesting(false)
                }
            }.buttonStyle(.plain).accessibilityLabel("查看路线")
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    if let places = r.namedTrips[item.id] {
                        Text(places.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    }
                    Text(item.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).day().month().hour().minute())).font(.headline)
                    Text("\(km(item.meters)) km · \(clock(item.seconds))").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Menu {
                    Button("查看行程与编辑起终点", systemImage: "pencil") { details = item.id }
                    if let address = r.outbox.confirmed {
                        let sent = r.outbox.delivered.contains(TripTransfer(id: item.id, server: address))
                        Button(sent ? "已传至途影" : "传至途影", systemImage: "icloud.and.arrow.up") { r.queue(item) }
                            .disabled(sent || item.meters < 0.02 || r.sending == item.id)
                    }
                    Button("导出完整 GPX", systemImage: "square.and.arrow.up") { r.export(item) }.disabled(item.meters < 0.02)
                    if item.preview.count > 1 {
                        Button("按有效行驶段导出", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { r.export(item, separate: true) }
                    }
                    Button("删除行程", systemImage: "trash", role: .destructive) { removing = item }
                } label: {
                    Image(systemName: "square.and.arrow.up").font(.title3).frame(width: 44, height: 44)
                }.tint(.white).accessibilityLabel("导出或删除")
            }.padding(.horizontal, 15).padding(.vertical, 12)
        }.background(Color.tile).clipShape(RoundedRectangle(cornerRadius: 17))
    }
}

private struct TripDetail: View {
    @EnvironmentObject private var r: Recorder
    let item: Summary
    @State private var editing = false
    private var places: TripPlaces { r.namedTrips[item.id] ?? TripPlaces() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if item.preview.isEmpty {
                    ContentUnavailableView("未采集到有效位置", systemImage: "map")
                } else {
                    TrackMap(paths: item.preview, interactive: true, completed: true)
                        .frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 18))
                }
                HStack {
                    Text(item.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day()))
                        .font(.title2.bold())
                    Spacer()
                    Button { editing = true } label: {
                        Label("编辑起终点", systemImage: "pencil").frame(minHeight: 44)
                    }.disabled(r.preparing)
                }
                VStack(alignment: .leading, spacing: 16) {
                    place(places.start, label: "起点", color: .lime)
                    place(places.end, label: "终点", color: .orange)
                }
                Divider()
                HStack {
                    metric("里程 km", km(item.meters))
                    Divider()
                    metric("用时", clock(item.seconds))
                }
                Text("\(item.count) 个点 · \(item.marks) 个标记").font(.footnote).foregroundStyle(.secondary)
                Button { r.export(item) } label: {
                    Label("导出 GPX", systemImage: "square.and.arrow.up")
                }.buttonStyle(ActionStyle(bright: false)).disabled(item.meters < 0.02 || r.preparing)
                if item.meters < 0.02 {
                    Text("未记录到有效位移，无法导出 GPX。").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding()
        }.background(Color.ink).navigationTitle("行程详情").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("分享", systemImage: "square.and.arrow.up") { r.export(item) }
                    .disabled(item.meters < 0.02 || r.preparing)
            }
        }
        .sheet(isPresented: $editing) { PlaceEditor(tripID: item.id, current: places) }
    }

    private func place(_ text: String, label: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 11, height: 11)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(text.isEmpty ? "未填写" : text).foregroundStyle(text.isEmpty ? Color.gray : Color.white)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TransferPage: View {
    @State private var confirming = false
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @EnvironmentObject private var r: Recorder
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ZStack {
                        ForEach(0..<3, id: \.self) { i in
                            Circle().stroke(Color.lime.opacity(0.6 - Double(i)*0.18), style: StrokeStyle(lineWidth: 1.4, dash: [1, 7]))
                                .frame(width: CGFloat(136 + 36*i))
                        }
                        Image(systemName: "icloud.and.arrow.up").font(.system(size: 75, weight: .light)).foregroundStyle(Color.lime)
                    }.frame(height: 220)
                    VStack(alignment: .leading, spacing: 12) {
                        let enabled = r.outbox.confirmed == server
                        let count = r.outbox.waiting.filter { $0.server == server }.count
                        Toggle("行程结束后自动上传", isOn: Binding(get: { enabled }, set: { on in
                            if on { confirming = true } else { r.confirmServer(nil) }
                        })).font(.headline)
                        Text("仅上传开启后保存的新行程。旧行程可从分享菜单上传。服务器地址变更后需重新确认。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if enabled {
                            Text(r.sending == nil ? "待上传 \(count) 条" : "正在上传至途影…").foregroundStyle(Color.lime)
                            if !r.syncMessage.isEmpty { Text(r.syncMessage).font(.footnote) }
                            if count > 0 {
                                Button("立即重试") { r.sendWaiting() }.disabled(r.sending != nil)
                            }
                            Text("VPN 不通时保留队列。回到前台会重试，前台每分钟再次检查。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
                    .alert("确认自动上传到此服务器？", isPresented: $confirming) {
                        Button("取消", role: .cancel) {}
                        Button("确认开启") { r.confirmServer(server) }
                    } message: {
                        Text("\(server)\n将发送完整 GPX，含位置、时间、地名和标记。免登录网页的访问者均可查看。请只使用自己的可信 VPN 或 HTTPS 地址。")
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink {
                            AddressEditor(current: server)
                        } label: {
                            ServerLabel(value: server)
                        }.buttonStyle(.plain)
                        if let address = SyncAddress.normalized(server), let url = URL(string: address) {
                            Divider()
                            Link(destination: url) {
                                Label("在浏览器中打开途影", systemImage: "arrow.up.right.square")
                            }
                        }
                    }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
                    Text("手动导出").font(.title3.bold())
                    if let item = r.history.first(where: { $0.meters >= 0.02 }) {
                        Button("导出最近行程 · \(km(item.meters)) km") { r.export(item) }.buttonStyle(ActionStyle())
                    }
                    Button("选择历史行程") { r.tab = 1 }.buttonStyle(ActionStyle(bright: false))
                    VStack(alignment: .leading, spacing: 14) {
                        Label("导出 GPX 并存储到「文件」", systemImage: "1.circle")
                        Label("将文件传到打开途影的设备", systemImage: "2.circle")
                        Label("行程管理 → 导入 GPX → 用于剪辑", systemImage: "3.circle")
                        Text("途影目前按成片进度展示路线。暂停期间移动过，请按行驶段导出，逐段使用。GPX 含精确位置和时间，请谨慎分享。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
                }.padding()
            }.background(Color.ink).navigationTitle("途影同步")
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var maps: MapSettings
    @EnvironmentObject private var r: Recorder
    @AppStorage("economy") private var economy = false
    @AppStorage("walking") private var walking = false
    @State private var showCamera = false
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    var body: some View {
        NavigationStack {
            List {
                LiveSettings(live: r.live)
                Section("相机与语音") {
                    Button("相机联动") { showCamera = true }
                        .sheet(isPresented:$showCamera) { CameraPanel(camera:r.camera) }
                    Text("试试对 Siri 说「用途影轨迹开始录像」「用途影轨迹标记精彩片段」或「让途影轨迹切换到超级夜景」。首次使用请先连接相机。")
                        .font(.footnote).foregroundStyle(.secondary)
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
                Section {
                    AddressForm(current: server)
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
            }.scrollContentBackground(.hidden).background(Color.ink).navigationTitle("系统设置")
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
