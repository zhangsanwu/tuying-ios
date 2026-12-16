import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let lime = Color(red: 0.83, green: 1, blue: 0.32)
private let recordURL = URL(string: "tuyingtrail://record")

@main
struct TripLiveBundle: WidgetBundle {
    var body: some Widget { TripLive() }
}

private struct TripLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TrailAttributes.self) { context in
            let card = TripCard(context: context)
            VStack(spacing: 7) {
                HStack {
                    card.brand
                    Spacer()
                    card.status
                }
                Rectangle().fill(.white.opacity(0.14)).frame(height: 1)
                card.details
                card.metrics
                card.controls
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.06, green: 0.09, blue: 0.11).opacity(0.88))
            .activitySystemActionForegroundColor(lime)
            .widgetURL(recordURL)
        } dynamicIsland: { context in
            let card = TripCard(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { card.brand.padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { card.status.padding(.trailing, 6) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        card.metrics
                        card.controls
                    }.padding(.horizontal, 4).padding(.top, 4)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    card.symbol
                    Text(context.state.camera ?? (card.distance + " km")).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.66)
                }.foregroundStyle(card.tint)
            } compactTrailing: {
                card.timer(compact: true).font(.system(size: 14, weight: .semibold))
                    .frame(width: 58, alignment: .trailing)
            } minimal: {
                card.symbol
            }
            .widgetURL(recordURL)
            .keylineTint(card.tint)
        }
    }
}

private struct TripCard {
    let context: ActivityViewContext<TrailAttributes>
    private var state: LiveSnapshot { context.state }
    private var id: String { context.attributes.tripID }
    private var waiting: Bool { context.isStale || state.accuracy == nil }
    private var weak: Bool { (state.accuracy ?? 0) > 30 }
    var distance: String { String(format: "%.1f", state.meters / 1000) }
    var tint: Color { state.paused ? .orange : (waiting || weak ? .yellow : lime) }
    private var statusText: String {
        if state.waiting == true { return state.camera ?? "相机待命" }
        if state.paused { return "已暂停" }
        if let camera = state.camera, !context.isStale { return camera + " · 记录中" }
        if context.isStale { return "等待更新" }
        if waiting { return "定位中" }
        return weak ? "信号弱" : "记录中"
    }

    var symbol: some View {
        Image(systemName: state.waiting == true ? "video" : state.paused ? "pause.fill" : "location.fill")
            .font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
            .accessibilityLabel(statusText)
    }

    var brand: some View {
        HStack(spacing: 6) {
            Image(systemName: "mountain.2").foregroundStyle(lime)
            Text("途影轨迹")
            if let power = state.battery, !context.isStale {
                Text("\(power)%").font(.caption.monospacedDigit())
                    .foregroundStyle(power <= 20 ? Color.orange : lime)
            }
        }.font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
    }

    var status: some View {
        HStack(spacing: 5) {
            Circle().frame(width: 7, height: 7)
            Text(statusText)
        }.font(.system(size: 14, weight: .medium)).foregroundStyle(tint)
    }

    var details: some View {
        HStack(spacing: 12) {
            if let route = state.route {
                Text(route).truncationMode(.middle).privacySensitive()
            } else {
                Label("已标记 \(state.marks) 个点", systemImage: "flag")
            }
            Spacer(minLength: 0)
            if let accuracy = state.accuracy, !context.isStale {
                Text("GPS ±\(accuracy) m").monospacedDigit().fixedSize()
            } else {
                Text(state.waiting == true ? "等待录像" : state.paused ? "定位已暂停" : "等待定位").fixedSize()
            }
        }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
    }

    func timer(compact: Bool) -> some View {
        Group {
            if let start = state.timerStart {
                Text(timerInterval: start...Date.distantFuture, countsDown: false, showsHours: !compact || state.elapsed >= 3600)
                    .multilineTextAlignment(compact ? .trailing : .center)
            } else {
                let s = state.elapsed
                Text(compact && s < 3600
                     ? String(format: "%02d:%02d", s/60, s%60)
                     : String(format: "%02d:%02d:%02d", s/3600, s/60%60, s%60))
            }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.62).foregroundStyle(.white)
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.22)).frame(width: 1, height: 32)
    }

    private func metric<V: View>(_ caption: String, @ViewBuilder value: () -> V) -> some View {
        VStack(spacing: 2) {
            value().font(.system(size: 20, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.65).frame(height: 24)
            Text(caption).font(.system(size: 11)).foregroundStyle(.white.opacity(0.74))
        }.frame(maxWidth: .infinity)
    }

    var metrics: some View {
        let speed = waiting ? "—" : (state.speed.map { String(format: "%.0f", $0) } ?? "—")
        return HStack(spacing: 6) {
            metric("里程") {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(distance)
                    Text("km").font(.system(size: 12))
                }
            }
            separator
            metric("时速") {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(speed)
                    Text("km/h").font(.system(size: 12))
                }
            }
            separator
            metric("用时") { timer(compact: false) }
        }.foregroundStyle(.white)
    }

    private var primary: some View {
        Label(state.paused ? "继续" : "暂停", systemImage: state.paused ? "play.fill" : "pause.fill")
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(.black).background(lime, in: Capsule())
    }

    var controls: some View {
        HStack(spacing: 10) {
            if state.waiting == true {
                Text("按相机录像键开始行程").foregroundStyle(lime)
            } else if state.paused {
                Button(intent: ResumeTrailIntent(id: id)) { primary }
            } else {
                Button(intent: PauseTrailIntent(id: id)) { primary }
            }
            if state.waiting != true { Button(intent: MarkTrailIntent(id: id)) {
                Label(state.marks == 0 ? "标记" : "标记 \(state.marks)", systemImage: "flag")
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(.white)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1))
            }.disabled(!state.canMark || context.isStale)
                .opacity(state.canMark && !context.isStale ? 1 : 0.48) }
        }.buttonStyle(.plain).font(.system(size: 15, weight: .semibold)).lineLimit(1)
    }
}
