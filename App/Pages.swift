import SwiftUI

struct HistoryPage: View {
    @EnvironmentObject private var r: Recorder
    @State private var removing: Summary?
    @State private var details: Summary?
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
            .sheet(item: $details) { item in
                VStack(alignment: .leading, spacing: 16) {
                    TrackMap(paths: item.preview, interactive: true).clipShape(RoundedRectangle(cornerRadius: 18))
                    Text(item.date.formatted(date: .long, time: .shortened)).font(.title3.bold())
                    Text("\(km(item.meters)) km · \(clock(item.seconds)) · \(item.count) 个点 · \(item.marks) 个标记").foregroundStyle(.secondary)
                    Button("关闭") { details = nil }.buttonStyle(ActionStyle(bright: false))
                }.padding()
            }
            .confirmationDialog("删除后无法恢复这条本地轨迹。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
                Button("删除行程", role: .destructive) { r.remove(item) }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func card(_ item: Summary) -> some View {
        VStack(spacing: 0) {
            Button { details = item } label: {
                if item.preview.isEmpty {
                    Text("未采集到有效位置").frame(maxWidth: .infinity, minHeight: 94).foregroundStyle(.secondary)
                } else {
                    TrackMap(paths: item.preview).frame(height: 128).allowsHitTesting(false)
                }
            }.buttonStyle(.plain).accessibilityLabel("查看路线")
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).day().month().hour().minute())).font(.headline)
                    Text("\(km(item.meters)) km · \(clock(item.seconds))").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Menu {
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

struct TransferPage: View {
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
                    Text("手动传输").font(.title.bold())
                    Text("轨迹仅保存在本机。请导出 GPX 后手动导入途影。")
                        .font(.subheadline).foregroundStyle(.secondary)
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
                    if let item = r.history.first(where: { $0.meters >= 0.02 }) {
                        Button("导出最近行程 · \(km(item.meters)) km") { r.export(item) }.buttonStyle(ActionStyle())
                    }
                    Button("选择历史行程") { r.tab = 1 }.buttonStyle(ActionStyle(bright: false))
                    VStack(alignment: .leading, spacing: 14) {
                        Label("导出 GPX 并存储到「文件」", systemImage: "1.circle")
                        Label("将文件传到打开途影的设备", systemImage: "2.circle")
                        Label("智能剪辑 → 路线 → 实拍轨迹", systemImage: "3.circle")
                        Text("途影目前按成片进度展示路线。暂停期间移动过，请按行驶段导出，逐段使用。GPX 含精确位置和时间，请谨慎分享。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
                }.padding()
            }.background(Color.ink).navigationTitle("途影同步")
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var r: Recorder
    @AppStorage("economy") private var economy = false
    @AppStorage("walking") private var walking = false
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue

    var body: some View {
        NavigationStack {
            List {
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
                    NavigationLink {
                        AddressEditor(current: server)
                    } label: {
                        ServerLabel(value: server)
                    }
                } header: { Text("数据同步") } footer: {
                    Text("地址保存在本机，可从「同步」页打开。使用内网地址时请先连接家庭网络或 VPN。")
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
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var draft: String
    @FocusState private var editing: Bool

    init(current: String) { _draft = State(initialValue: current) }

    private var validAddress: String? { SyncAddress.normalized(draft) }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField(SyncAddress.defaultValue, text: $draft)
                        .accessibilityLabel("服务器地址")
                        .font(.body.monospaced())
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
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.borderless).accessibilityLabel("清空地址")
                    }
                }
                Button("恢复默认地址") {
                    draft = SyncAddress.defaultValue
                    editing = false
                }.disabled(draft == SyncAddress.defaultValue)
            } header: {
                Text("途影服务器")
            } footer: {
                if validAddress == nil {
                    Text("请输入完整的 HTTP 或 HTTPS 地址，检查主机名和端口。请勿包含账号、密码、查询参数或锚点。")
                        .foregroundStyle(.orange)
                } else {
                    Text("点击「保存」后生效。仅修改服务器地址，当前版本不会自动上传行程。")
                }
            }
        }
        .navigationTitle("同步地址")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(Color.ink)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let value = validAddress else { return }
                    server = value
                    dismiss()
                }.disabled(validAddress == nil)
            }
        }
    }
}
