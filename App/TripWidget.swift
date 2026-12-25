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
            VStack(spacing: 4) {
                HStack { card.brand; Spacer(); card.battery }
                Rectangle().fill(.white.opacity(0.14)).frame(height:1)
                card.summary
                card.metrics
                card.details
                card.controls
            }
            .padding(.horizontal,16).padding(.vertical,7)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.06, green: 0.09, blue: 0.11).opacity(0.88))
            .activitySystemActionForegroundColor(lime)
            .widgetURL(recordURL)
        } dynamicIsland: { context in
            let card = TripCard(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { card.brand.padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { card.battery.padding(.trailing, 6) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 7) {
                        card.summary
                        card.metrics
                        card.controls
                    }.padding(.horizontal, 4).padding(.top, 4)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    card.symbol
                    Text(card.compactTitle).font(.system(size:13,weight:.semibold))
                        .lineLimit(1).minimumScaleFactor(0.72)
                }.foregroundStyle(card.tint)
            } compactTrailing: {
                card.compactValue.font(.system(size:14,weight:.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65).frame(width:65,alignment:.trailing)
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
    private var lost: Bool { context.isStale || state.lostLink == true }
    private var filming: Bool { state.movieStart != nil && !lost }
    var tint: Color {
        if lost || state.paused { return .orange }
        if filming { return .red }
        if state.waiting == true { return .white }
        if weak || waiting || (state.battery ?? 100) <= 20 { return .orange }
        return lime
    }
    var compactTitle: String {
        if context.isStale { return "待更新" }
        if state.lostLink == true { return "断连" }
        if state.waiting == true { return "待命" }
        if state.paused { return "暂停" }
        if filming { return "录像" }
        return waiting ? "定位中" : weak ? "弱定位" : "行程"
    }

    @ViewBuilder var compactValue: some View {
        if context.isStale { Text("待确认") }
        else if lost { Text(state.paused ? "已暂停" : "行程中") }
        else if state.waiting == true { Text("相机") }
        else if let start = state.movieStart {
            movieTimer(start)
        } else if state.paused { timer(compact:true) }
        else if waiting || weak { Text("行程中") }
        else { Text(distance + " km") }
    }

    private func movieTimer(_ start:Date) -> some View {
        Text(timerInterval:start...Date.distantFuture,countsDown:false,showsHours:Date().timeIntervalSince(start) >= 3600)
            .monospacedDigit().multilineTextAlignment(.trailing).minimumScaleFactor(0.7)
    }

    var symbol: some View {
        Image(systemName:lost ? "antenna.radiowaves.left.and.right.slash" :
                state.waiting == true ? "video" : state.paused ? "pause.fill" :
                filming ? "video.fill" : waiting || weak ? "exclamationmark.circle" : state.previousMovie != nil ? "video" : "location")
            .font(.system(size:13,weight:.bold)).foregroundStyle(tint)
            .accessibilityLabel(compactTitle)
    }

    var brand: some View {
        HStack(spacing:5) {
            Image(systemName:"mountain.2").foregroundStyle(lime)
            Text("途影轨迹")
        }.font(.system(size:13,weight:.semibold)).foregroundStyle(.white).lineLimit(1)
    }

    @ViewBuilder var battery:some View {
        if let power = state.battery, !lost {
            Label("\(power)%",systemImage:"video").font(.caption.monospacedDigit())
                .foregroundStyle(power <= 20 ? Color.orange : .white)
        } else if lost {
            Image(systemName:"antenna.radiowaves.left.and.right.slash").foregroundStyle(.orange)
        }
    }

    var summary:some View {
        HStack(spacing:4) {
            Label(state.waiting == true ? "联动待命" : state.paused ? "行程已暂停" : context.isStale ? "等待更新" : "行程记录中",
                  systemImage:state.paused ? "pause.fill" : "location")
                .font(.system(size:13,weight:.semibold)).foregroundStyle(state.paused || context.isStale ? Color.orange : lime)
            Spacer(minLength:0)
            status
        }.lineLimit(1).minimumScaleFactor(0.7)
    }

    var status: some View {
        HStack(spacing:4) {
            if context.isStale { Text("等待更新") }
            else if lost { Text("断连 · 录像未知") }
            else if let issue = state.cameraIssue { Text(issue) }
            else if state.waiting == true { Text("等待开录") }
            else if let start = state.movieStart {
                Text("● 录像中")
                movieTimer(start).frame(width:65)
            } else if state.paused { Text("定位已暂停") }
            else if let s = state.previousMovie {
                Text("已停录 · 上段 " + (s < 3600 ? String(format:"%02d:%02d",s/60,s%60) : String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)))
            } else { Text(waiting ? "定位中" : weak ? "信号弱" : state.canFilm == true ? "未录像" : "仅记行程") }
        }.foregroundStyle(weak || lost || filming || waiting ? tint : Color.white.opacity(0.82)).font(.system(size:14,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.74)
    }

    var details: some View {
        HStack(spacing: 12) {
            if let route = state.route {
                Text(route).truncationMode(.middle).privacySensitive()
            } else {
                Label("已隐藏起终点",systemImage:"point.topleft.down.to.point.bottomright.curvepath")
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
            metric("里程 km") { Text(distance) }
            separator
            metric("时速 km/h") { Text(speed) }
            separator
            metric(state.paused ? "行程暂停" : "行程用时") { timer(compact: false) }
        }.foregroundStyle(.white)
    }

    private var primary: some View {
        Label(state.paused ? "恢复行程" : "暂停行程", systemImage: state.paused ? "play.fill" : "pause.fill")
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(.black).background(lime, in: Capsule())
    }

    var controls: some View {
        HStack(spacing: 10) {
            if state.waiting == true {
                Text("按相机录像键开始行程").foregroundStyle(lime)
            } else if filming {
                Button(intent:CameraTrailIntent(id:id,start:false,slot:state.slot)) {
                    Label((state.slot ?? "A") + " 停止录像",systemImage:"stop.fill")
                        .frame(maxWidth:.infinity,minHeight:36)
                        .foregroundStyle(Color(red:1,green:0.54,blue:0.55)).background(Color.red.opacity(0.24),in:Capsule())
                }
            } else if state.paused {
                Button(intent: ResumeTrailIntent(id: id)) { primary }
            } else {
                Button(intent: PauseTrailIntent(id: id)) { primary }.disabled(lost)
                if state.canFilm == true && !lost {
                    Button(intent:CameraTrailIntent(id:id,start:true,slot:state.slot)) {
                        Label(state.slot ?? "A",systemImage:"video.fill").frame(minWidth:56,minHeight:36)
                            .background(.white.opacity(0.15),in:Capsule())
                    }.accessibilityLabel("开始录像")
                }
            }
            if state.waiting != true { Button(intent: MarkTrailIntent(id: id)) {
                Label(state.marks == 0 ? "标记" : "标记 \(state.marks)", systemImage: "flag")
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(.white)
                    .background(Color.white.opacity(0.13),in:Capsule())
            }.disabled(!state.canMark || context.isStale)
                .opacity(state.canMark && !context.isStale ? 1 : 0.48) }
        }.buttonStyle(.plain).font(.system(size: 15, weight: .semibold)).lineLimit(1)
    }
}
