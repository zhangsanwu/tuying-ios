import SwiftUI

struct PlaceEditor: View {
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @AppStorage("placeSuggestions") private var enabled = true
    let tripID: UUID?
    @State private var start: String
    @State private var end: String
    @State private var query: Query?
    @State private var results: [PlaceSuggestion] = []
    @State private var status = ""
    @State private var failure: String?
    @FocusState private var focus: Field?

    private enum Field: Hashable { case start, end }
    private struct Query: Equatable {
        let field: Field
        let text: String
    }

    init(tripID: UUID?, current: TripPlaces) {
        self.tripID = tripID
        _start = State(initialValue: current.start)
        _end = State(initialValue: current.end)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button("取消") { dismiss() }.foregroundStyle(.white)
                Spacer()
                Text("起点和终点").font(.headline)
                Spacer()
                Button("保存") {
                    do {
                        try recorder.savePlaces(TripPlaces(start: start, end: end), for: tripID)
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }.bold()
            }.frame(minHeight: 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(spacing: 0) {
                        field(.start, value: $start)
                        Divider().padding(.leading, 22)
                        field(.end, value: $end)
                    }.padding(.horizontal, 14).background(Color.tile, in: RoundedRectangle(cornerRadius: 16))
                    Text("均可留空，不影响轨迹记录").font(.footnote).foregroundStyle(.secondary)
                    if let failure { Text(failure).foregroundStyle(.orange) }
                    Toggle("高德地点联想", isOn: $enabled).font(.headline).padding(.top, 6)
                    if enabled {
                        if let query {
                            suggestions(query)
                        } else {
                            Text("输入时将关键词发给途影服务器查询高德。关闭联想可仅在本机手填。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.bottom)
            }.scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, 18).padding(.top, 20)
        .background(Color.ink)
        .presentationDetents([.fraction(0.82), .large])
        .presentationDragIndicator(.visible)
        .onChange(of: focus) { _, next in
            if let next, next != query?.field { reset() }
        }
        .onChange(of: enabled) { _, _ in reset() }
        .task(id: query) { await lookup(query) }
    }

    private func field(_ kind: Field, value: Binding<String>) -> some View {
        let label = kind == .start ? "起点" : "终点"
        return HStack(spacing: 10) {
            Circle().fill(kind == .start ? Color.lime : Color.orange).frame(width: 10, height: 10)
            Text(label).foregroundStyle(.secondary)
            TextField("选填", text: Binding(get: { value.wrappedValue }, set: { text in
                value.wrappedValue = String(text.prefix(80))
                let keyword = TripPlaces.clean(value.wrappedValue)
                let next = Query(field: kind, text: keyword)
                if query != next {
                    reset()
                    if enabled, !keyword.isEmpty { query = next }
                }
            }))
            .accessibilityLabel(label)
            .focused($focus, equals: kind)
            .submitLabel(.done)
            .onSubmit { focus = nil }
            if !value.wrappedValue.isEmpty {
                Button {
                    reset()
                    value.wrappedValue = ""
                    focus = kind
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 38, height: 44)
                }.accessibilityLabel("清空" + label)
            }
        }.frame(minHeight: 56)
    }

    @ViewBuilder
    private func suggestions(_ current: Query) -> some View {
        if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
        if !results.isEmpty {
            VStack(spacing: 0) {
                ForEach(results.indices, id: \.self) { i in
                    let place = results[i]
                    if i > 0 { Divider() }
                    Button { choose(place.name, for: current.field) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "mappin.and.ellipse")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(place.name).font(.body.weight(.medium))
                                if !place.address.isEmpty {
                                    Text(place.address).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer()
                        }.multilineTextAlignment(.leading).padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 14).background(Color.tile, in: RoundedRectangle(cornerRadius: 16))
        }
        Button { choose(current.text, for: current.field) } label: {
            Label("直接使用「\(current.text)」", systemImage: "pencil").lineLimit(2).frame(minHeight: 44)
        }
    }

    private func reset() {
        query = nil
        results = []
        status = ""
    }

    private func choose(_ value: String, for field: Field) {
        reset()
        if field == .start {
            start = value
            focus = end.isEmpty ? .end : nil
        } else {
            end = value
            focus = nil
        }
    }

    @MainActor
    private func lookup(_ current: Query?) async {
        guard enabled, let current else { return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, query == current else { return }
            status = "正在搜索…"
            let places = try await PlaceSearch.search(server: server, keyword: current.text)
            guard !Task.isCancelled, query == current else { return }
            results = places
            status = places.isEmpty ? "没有匹配地点，可直接保存手填名称。" : ""
        } catch {
            guard !Task.isCancelled, query == current else { return }
            status = "联想暂不可用，可直接保存。请检查网络、同步地址和途影的高德配置。"
        }
    }
}
