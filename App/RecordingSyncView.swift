import SwiftUI
import AVKit

private func videoBytes(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

private func slotLabel(_ slot: String) -> String { slot.isEmpty ? "未指定" : slot + " 机位" }

struct RecordingSyncEntry: View {
    @ObservedObject var phone: PhoneCapture
    @StateObject private var sync = RecordingSync()
    @State private var opened = false
    var body: some View {
        Button { opened = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "video.fill").foregroundStyle(Color.lime)
                    .frame(width: 42, height: 42).background(Color.lime.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("本机录像").font(.headline)
                    Text(phone.locked ? "请先完成本机录像" : sync.complete ? "同步完成" :
                            sync.job == nil ? "通过 Wi-Fi 手动同步到素材中心" : "查看未完成的同步")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(14).background(Color.tile, in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain).disabled(phone.locked)
            .fullScreenCover(isPresented: $opened) { RecordingSyncPage(sync: sync).preferredColorScheme(.dark) }
    }
}

private struct RecordingSyncPage: View {
    @Environment(\.verticalSizeClass) private var vertical
    @ObservedObject var sync: RecordingSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var serverSheet = false
    @State private var slotSheet = false
    @State private var preview: LocalRecording?
    @State private var abandon = false
    private var selected: [LocalRecording] { sync.pending.filter { sync.selection.contains($0.id) } }
    private var status: String {
        !sync.wifi ? "等待 Wi-Fi" : sync.checking ? "检测中" : sync.online ? "已连接" : "无法连接"
    }
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(sync.job == nil ? "本机录像" : "录像同步").font(.headline)
                HStack {
                    Button { dismiss() } label: {
                        HStack(spacing: 2) { Image(systemName: "chevron.left"); Text("同步") }.frame(minHeight: 44)
                    }
                    Spacer()
                    if !sync.showSent, sync.job == nil, !sync.pending.isEmpty {
                        let all = selected.count == sync.pending.count
                        Button(all ? "取消全选" : "全选") {
                            sync.selection = all ? [] : Set(sync.pending.map(\.id))
                        }.frame(minHeight: 44)
                    }
                }.font(.subheadline).foregroundStyle(Color.lime)
            }.padding(.horizontal, 17)
            if vertical == .compact {
                HStack(alignment:.top,spacing:0) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            connection
                            footer
                        }.padding(.horizontal,12)
                    }.frame(maxWidth:310)
                    Divider()
                    clipList
                }
            } else {
                clipList
                footer
            }
        }
        .background(Color.ink.ignoresSafeArea()).buttonStyle(.plain).tint(.lime)
        .task { sync.appear(); await sync.refresh() }
        .onDisappear { sync.disappear() }
        .onChange(of: phase) { _, value in
            if value == .background { sync.disappear() }
            if value == .active { sync.appear() }
        }
        .sheet(isPresented: $serverSheet) { VideoAddress(sync: sync).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $slotSheet) { slots.presentationDetents([.medium, .large]) }
        .sheet(item: $preview) { item in
            RecordingPlayer(item: item, sync: sync).presentationDetents([.medium, .large])
        }
        .confirmationDialog("结束本次同步？已上传的录像和本机原片都会保留。", isPresented: $abandon, titleVisibility: .visible) {
            Button("返回录像列表") { sync.leaveBatch() }
        }
    }

    @ViewBuilder private var connection:some View {
        server
        if !sync.online && sync.wifi && !sync.checking {
            Text("请检查本地网络权限，点上方服务器设置家庭内网地址。").font(.footnote).foregroundStyle(.orange)
        }
        if !sync.message.isEmpty { Text(sync.message).font(.footnote).foregroundStyle(.secondary) }
    }

    private var clipList:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if vertical != .compact { connection }
                if let batch = sync.job { queue(batch) }
                else { library }
            }.padding(.horizontal,17).padding(.vertical,10)
        }.refreshable { sync.check(); await sync.refresh() }
    }

    private var server: some View {
        Button { serverSheet = true } label: {
            HStack(spacing: 11) {
                Image(systemName: sync.wifi ? "wifi" : "wifi.slash").font(.title3)
                    .frame(width: 42, height: 42).foregroundStyle(Color.lime)
                    .background(Color.lime.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("途影服务器").font(.subheadline.bold())
                    Text(sync.address).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(status).font(.caption.bold()).foregroundStyle(sync.online ? Color.lime : .orange)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.padding(14).background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
        }.disabled(sync.running)
    }

    @ViewBuilder private var library: some View {
        let clips = sync.clips.filter { (sync.receipt($0.file) != nil) == sync.showSent }
        HStack(spacing: 24) {
            ForEach([false, true], id: \.self) { sent in
                let active = sync.showSent == sent
                Button { sync.showSent = sent } label: {
                    HStack {
                        Text(sent ? "已同步" : "待同步").font(.subheadline.bold())
                        Text(String(sent ? sync.clips.count - sync.pending.count : sync.pending.count))
                            .font(.caption.monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(active ? Color.lime : .secondary)
                            .background((active ? Color.lime : .white).opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }.frame(minHeight: 44).overlay(alignment: .bottom) {
                        if active { Capsule().fill(Color.lime).frame(height: 2) }
                    }
                }.foregroundStyle(active ? Color.primary : .secondary)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .bottom) { Divider() }
        if sync.loading { ProgressView("正在读取本机录像").frame(maxWidth: .infinity).padding() }
        else if clips.isEmpty {
            ContentUnavailableView(sync.showSent ? "暂无同步记录" : sync.clips.isEmpty ? "暂无本机录像" : "本机录像已全部同步",
                                   systemImage: sync.clips.isEmpty ? "video" : "checkmark.circle",
                                   description: Text(sync.clips.isEmpty ? "使用途影的 iPhone 车外机位录制后，在这里选择录像。" : "同步记录按当前服务器区分。"))
        } else {
            let groups = Dictionary(grouping: clips) { Calendar.current.startOfDay(for: $0.date) }
            ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                HStack(alignment: .firstTextBaseline) {
                    if Calendar.current.isDateInToday(day) { Text("今天").font(.headline) }
                    else if Calendar.current.isDateInYesterday(day) { Text("昨天").font(.headline) }
                    Text(day, format: .dateTime.year().month().day()).font(.footnote).foregroundStyle(.secondary)
                }.padding(.top, 4)
                ForEach(groups[day] ?? []) { item in row(item) }
            }
        }
    }

    private func row(_ item: LocalRecording) -> some View {
        HStack(spacing: 12) {
            Button { preview = item } label: { RecordingPoster(item: item) }
                .accessibilityLabel("预览录像").disabled(sync.running)
            Button {
                if sync.job == nil && !sync.showSent { sync.toggle(item) }
                else { preview = item }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                            .font(.headline.monospacedDigit())
                        Text(item.format + " · " + videoBytes(item.file.size)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let receipt = sync.receipt(item.file) {
                        Text(receipt.duplicate ? "已存在" : slotLabel(receipt.slot)).font(.caption).foregroundStyle(Color.lime)
                    } else if sync.job != nil {
                        Text(item.file == sync.current ? (sync.running ? "处理中" : "已暂停") : "等待中").font(.caption)
                    } else {
                        let chosen = sync.selection.contains(item.id)
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(chosen ? Color.lime : .secondary)
                            .accessibilityLabel(chosen ? "已选" : "未选")
                    }
                }.frame(minHeight: 54).contentShape(Rectangle())
            }.disabled(sync.running)
        }
    }

    private var stageText: String {
        guard sync.running else { return sync.wifi ? "已暂停" : "等待 Wi-Fi" }
        switch sync.stage {
        case .checking(let n): return "校验原片 \(Int(Double(n) * 100 / Double(max(1, sync.current?.size ?? 1))))%"
        case .sending: return "正在同步"
        case .confirming: return "服务器正在入库"
        }
    }
    @ViewBuilder private func queue(_ job: RecordingBatch) -> some View {
        let total = job.files.reduce(0) { $0 + $1.size }
        let fraction = min(1, Double(sync.sentBytes) / Double(max(1, total)))
        VStack(alignment: .leading, spacing: 13) {
            if sync.complete {
                Label("同步完成", systemImage: "checkmark.circle.fill").font(.title2.bold()).foregroundStyle(Color.lime)
                Text("已处理 \(job.files.count) 段，本机原片已保留。").font(.subheadline)
                if job.files.contains(where: { sync.receipt($0)?.duplicate == true }) {
                    Text("重复录像沿用服务器原有机位，如未显示请检查素材中心回收站。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text(stageText).font(.headline)
                    Spacer()
                    Text(fraction, format: .percent.precision(.fractionLength(0))).font(.title2.bold().monospacedDigit()).foregroundStyle(Color.lime)
                }
                ProgressView(value: fraction)
            }
            HStack {
                Text(videoBytes(sync.sentBytes) + " / " + videoBytes(total))
                Spacer()
                Text(slotLabel(job.slot))
            }.font(.caption).foregroundStyle(.secondary)
        }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 17))
        ForEach(job.files, id: \.name) { file in
            if let clip = sync.clips.first(where: { $0.file == file }) { row(clip) }
            else if !sync.loading { Text("未找到 " + file.name).font(.footnote).foregroundStyle(.orange) }
        }
    }

    @ViewBuilder private var footer: some View {
        if sync.job != nil || (!sync.showSent && !sync.pending.isEmpty) {
            VStack(spacing: 10) {
                Divider()
                if sync.job == nil {
                    Button { slotSheet = true } label: {
                        HStack {
                            Label("导入机位", systemImage: "video")
                            Spacer()
                            Text(slotLabel(sync.slot)).foregroundStyle(Color.lime)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    let bytes = selected.reduce(0) { $0 + $1.file.size }
                    let enabled = sync.online && !selected.isEmpty && !sync.loading
                    Button { sync.start() } label: {
                        Label(selected.isEmpty ? "请选择录像" : "同步 \(selected.count) 段 · " + videoBytes(bytes), systemImage: "arrow.up.to.line")
                    }.buttonStyle(ActionStyle()).disabled(!enabled).opacity(enabled ? 1 : 0.45)
                    Text("仅通过 Wi-Fi 同步，保留本机原片").font(.caption).foregroundStyle(.secondary)
                } else if sync.complete {
                    Button("完成") { sync.leaveBatch() }.buttonStyle(ActionStyle())
                } else if sync.running {
                    Button("暂停同步") { sync.pause() }.buttonStyle(ActionStyle(bright: false))
                    Text("请保持前台，离开页面或断网会暂停").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(sync.online ? "继续同步" : "重新检测连接") {
                        if sync.online { sync.start() } else { sync.check() }
                    }.buttonStyle(ActionStyle()).disabled(!sync.wifi || sync.loading || sync.checking)
                    Button("返回录像列表") { abandon = true }.font(.subheadline).frame(minHeight: 36)
                }
            }.padding(.horizontal, 17).padding(.bottom, 10).background(Color.tile.opacity(0.6).ignoresSafeArea(edges: .bottom))
        }
    }
    private var slots: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("选择导入机位").font(.title2.bold())
                Text("应用到本次选择的 \(selected.count) 段录像").font(.footnote).foregroundStyle(.secondary)
                ForEach(CameraSlot.allCases.map(\.rawValue) + [""], id: \.self) { slot in
                    Button {
                        sync.slot = slot
                        slotSheet = false
                    } label: {
                        HStack {
                            Text(slotLabel(slot))
                            Spacer()
                            if sync.slot == slot { Image(systemName: "checkmark").foregroundStyle(Color.lime) }
                        }.frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
            }.padding(22)
        }.presentationDragIndicator(.visible).presentationBackground(Color.tile)
    }
}

private struct VideoAddress: View {
    @ObservedObject var sync: RecordingSync
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("录像同步地址") {
                    TextField("http://服务器地址:8787", text: $text).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(sync.job != nil)
                    if sync.job != nil { Text("本次同步已锁定地址。返回录像列表后可修改。") }
                    else {
                        Text("仅用于手动同步录像，不影响行程同步。使用 HTTP 时请确保连接的是可信 Wi-Fi。")
                        Button("沿用当前行程地址") {
                            text = UserDefaults.standard.string(forKey: SyncAddress.key) ?? SyncAddress.defaultValue
                        }
                    }
                }.font(.subheadline)
            }.navigationTitle("连接设置").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(sync.job == nil ? "保存并检测" : "重新检测") {
                            if sync.job == nil { sync.setAddress(text) } else { sync.check() }
                            dismiss()
                        }.disabled(SyncAddress.normalized(text) == nil)
                    }
                }
        }.onAppear { text = sync.address }.tint(.lime)
    }
}

private struct RecordingPoster: View {
    let item: LocalRecording
    @State private var poster: UIImage?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.tile
            if let poster { Image(uiImage: poster).resizable().scaledToFill().frame(width: 100, height: 58).clipped() }
            Text(item.duration < 3600 ? String(clock(item.duration).suffix(5)) : clock(item.duration))
                .font(.caption2.monospacedDigit()).padding(3).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4)).padding(4)
        }.frame(width: 100, height: 58).clipShape(RoundedRectangle(cornerRadius: 9))
            .task(id: item.file) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 320, height: 320)
                if let result = try? await generator.image(at: .zero), !Task.isCancelled { poster = UIImage(cgImage: result.image) }
            }
    }
}

private struct RecordingPlayer: View {
    let item: LocalRecording
    @ObservedObject var sync: RecordingSync
    @State private var player = AVPlayer()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 14) {
            VideoPlayer(player: player).aspectRatio(16/9, contentMode: .fit)
            Text(item.file.name).font(.footnote).lineLimit(1).truncationMode(.middle)
            if sync.job == nil && sync.receipt(item.file) == nil {
                Button(sync.selection.contains(item.id) ? "取消选择" : "选中此段") {
                    sync.toggle(item); dismiss()
                }.buttonStyle(ActionStyle())
            }
        }.padding().presentationDragIndicator(.visible).presentationBackground(Color.tile)
            .onAppear { player.replaceCurrentItem(with: AVPlayerItem(url: item.url)) }
            .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
    }
}
