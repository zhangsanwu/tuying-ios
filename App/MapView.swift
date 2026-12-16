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
                    Circle().fill(completed ? Color.lime : Color.black).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 3))
                }.annotationTitles(.hidden)
            }
            ForEach(marks.indices, id: \.self) { i in
                Annotation("标记", coordinate: marks[i].coordinate) {
                    Image(systemName: "flag.fill").foregroundStyle(.orange).shadow(radius: 3)
                }.annotationTitles(.hidden)
            }
            if let end = paths.last?.last {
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
        guard interactive, let focus else { return }
        position = .region(MKCoordinateRegion(center: focus.coordinate, latitudinalMeters: 1250, longitudinalMeters: 1250))
    }
}
