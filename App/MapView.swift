import SwiftUI
import MapKit

extension Fix {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

struct TrackMap: View {
    let paths: [[Fix]]
    var marks: [Fix] = []
    var focus: Fix?
    var reset: Int = 0
    var interactive = false
    var completed = false
    var selectedMark: Int? = nil
    var onMark: ((Int) -> Void)? = nil
    @EnvironmentObject private var maps: MapSettings

    var body: some View {
        #if targetEnvironment(simulator)
        systemMap
        #else
        if maps.usingAMap {
            NativeTrailMap(paths: paths, marks: marks, focus: focus, reset: reset,
                           interactive: interactive, completed: completed, selectedMark:selectedMark, onMark:onMark)
                .id(maps.generation)
        } else {
            systemMap
        }
        #endif
    }

    private var systemMap: some View {
        SystemTrackMap(paths: paths, marks: marks, focus: focus, reset: reset,
                       interactive: interactive, completed: completed, selectedMark:selectedMark, onMark:onMark)
    }
}

#if !targetEnvironment(simulator)
private struct NativeTrailMap: UIViewRepresentable {
    let paths: [[Fix]]
    var marks: [Fix] = []
    var focus: Fix?
    var reset: Int = 0
    var interactive = false
    var completed = false
    var selectedMark: Int? = nil
    var onMark: ((Int) -> Void)? = nil

    final class Coordinator {
        var paths: [[Fix]]?
        var marks: [Fix] = []
        var focus: Fix?
        var reset = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> TYTrailMap { TYTrailMap(frame: CGRect(x: 0, y: 0, width: 320, height: 180)) }

    func updateUIView(_ view: TYTrailMap, context: Context) {
        view.onMark = { index in onMark?(Int(index)) }
        let previous = context.coordinator
        let geometryChanged = previous.paths != paths || previous.marks != marks
        guard geometryChanged || previous.focus != focus || previous.reset != reset else { return }
        if geometryChanged {
            view.display(paths: paths.map { $0.map(location) }, marks: marks.map(location),
                         focus: focus.map(location), reset: reset, interactive: interactive, completed: completed)
        } else {
            view.moveCursor(focus.map(location), reset: reset)
        }
        previous.paths = paths
        previous.marks = marks
        previous.focus = focus
        previous.reset = reset
    }

    private func location(_ fix: Fix) -> CLLocation {
        CLLocation(latitude: fix.lat, longitude: fix.lon)
    }

    static func dismantleUIView(_ view: TYTrailMap, coordinator: Coordinator) { view.detach() }
}
#endif

private struct SystemTrackMap: View {
    let paths: [[Fix]]
    var marks: [Fix] = []
    var focus: Fix?
    var reset: Int = 0
    var interactive = false
    var completed = false
    var selectedMark: Int? = nil
    var onMark: ((Int) -> Void)? = nil
    @State private var position: MapCameraPosition = .automatic
    @State private var following = true

    var body: some View {
        Map(position: $position, interactionModes: interactive ? [.pan, .zoom] : []) {
            ForEach(paths.indices, id: \.self) { index in
                if paths[index].count > 1 {
                    MapPolyline(coordinates: paths[index].map(\.coordinate))
                        .stroke(Color.lime, style: StrokeStyle(lineWidth: interactive ? 4 : 3, lineCap: .round, lineJoin: .round))
                }
            }
            if let start = paths.first?.first {
                Annotation("起点", coordinate: start.coordinate) {
                    Circle().fill(Color.black).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 3))
                }.annotationTitles(.hidden)
            }
            ForEach(marks.indices, id: \.self) { i in
                Annotation("标记", coordinate: marks[i].coordinate) {
                    Button { onMark?(i) } label: {
                        Text("\(i+1)").font(.caption.bold()).foregroundStyle(.black)
                            .padding(.horizontal,7).padding(.vertical,3)
                            .background(selectedMark == i ? Color.lime : Color.yellow,in:RoundedRectangle(cornerRadius:4))
                            .overlay(alignment:.bottomLeading) { Rectangle().fill(.yellow).frame(width:2,height:12).offset(y:11) }
                            .padding(8).shadow(radius:2).offset(x:10,y:-20)
                    }.buttonStyle(.plain).accessibilityLabel("标记 \(i+1)")
                }.annotationTitles(.hidden)
            }
            if let end = completed ? paths.last?.last : (focus ?? paths.last?.last) {
                Annotation(completed ? "终点" : "当前位置", coordinate: end.coordinate) {
                    if interactive && !completed {
                        Image(systemName: "location.north.fill").font(.title3).foregroundStyle(Color.lime)
                            .padding(12).background(Color.lime.opacity(0.18), in: Circle()).shadow(radius: 4)
                    } else {
                        Circle().fill(completed ? Color.orange : Color.lime).frame(width: 10, height: 10).overlay(Circle().stroke(.white))
                    }
                }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { }
        .onAppear { center() }
        .onChange(of: position.positionedByUser) { _, manual in if manual { following = false } }
        .onChange(of: focus) { _, _ in if following { center() } }
        .onChange(of: reset) { _, _ in following = true; center() }
    }

    func center() {
        guard interactive else { return }
        guard let focus else { if completed { position = .automatic }; return }
        position = .region(MKCoordinateRegion(center: focus.coordinate, latitudinalMeters: 1250, longitudinalMeters: 1250))
    }
}
