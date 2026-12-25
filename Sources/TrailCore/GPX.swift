import Foundation

enum GPX {
    static let byteLimit = 16 * 1024 * 1024 - 1

    static func encode(_ trip: Trip, separate: Bool = false, limit: Int = byteLimit, places: TripPlaces = TripPlaces()) throws -> [Data] {
        guard trip.pointCount >= 2, trip.meters >= 0.02 else { throw TrailError.empty }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let locale = Locale(identifier: "en_US_POSIX")
        func decimal(_ n: Double) -> String { String(format: "%.8f", locale: locale, n) }
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        func xml(_ p: Fix, label: String? = nil, marker: Bool = false) -> String {
            let tag = label == nil ? "trkpt" : "wpt"
            let ele = p.altitude.map { "<ele>\(decimal($0))</ele>" } ?? ""
            let name = label.map { "<name>\(escaped($0))</name>" } ?? ""
            var detail = ""
            if label == nil {
                var fields = "accuracyM=\"\(decimal(p.accuracy))\""
                if let s = p.speed, s.isFinite, s >= 0 { fields += " speedMps=\"\(decimal(s))\"" }
                if let c = p.course, (0..<360).contains(c) { fields += " courseDeg=\"\(decimal(c))\"" }
                detail = "<extensions><ty:fix \(fields)/></extensions>"
            } else if marker {
                detail = "<type>highlight</type>"
            }
            return "<\(tag) lat=\"\(decimal(p.lat))\" lon=\"\(decimal(p.lon))\">\(ele)<time>\(formatter.string(from: p.date))</time>\(name)\(detail)</\(tag)>\n"
        }
        let header = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" xmlns:ty="urn:tuying:trail:1" version="1.1" creator="Tuying Trail">

        """
        let open = "<trk><name>\(escaped(places.title))</name>"
        let close = "</trkseg></trk></gpx>\n"
        let divider = "</trkseg><trkseg>\n"
        var files = [Data]()
        func write(_ groups: ArraySlice<[Fix]>, _ begin: Int, _ end: Int) throws {
            guard let first = groups.first, let last = groups.last, !first.isEmpty, !last.isEmpty else { return }
            let from = first[begin].date
            let until = last[end - 1].date
            var data = Data(header.utf8)
            if !places.start.isEmpty, from == trip.segments.first?.first?.date {
                data.append(contentsOf: xml(first[begin], label: places.start).utf8)
            }
            if !places.end.isEmpty, until == trip.lastRecorded?.date {
                data.append(contentsOf: xml(last[end - 1], label: places.end).utf8)
            }
            // Assign each tap to one chunk, including taps just after the last accepted fix.
            let next = end < last.count ? last[end].date :
                (groups.endIndex < trip.segments.count ? trip.segments[groups.endIndex].first?.date : nil)
            for (index, p) in trip.markers.enumerated() where p.date >= from {
                if end < last.count && p.date >= until { continue }
                if let next, p.date >= next { continue }
                data.append(contentsOf: xml(p, label: trip.labels[index] ?? "精彩标记", marker: true).utf8)
            }
            data.append(contentsOf: open.utf8)
            let events = trip.cameraEvents.filter { e in
                guard from == trip.segments.first?.first?.date || e.date >= from else { return false }
                if end < last.count { return e.date < until }
                return next.map { e.date < $0 } ?? true
            }
            if !events.isEmpty {
                data.append(contentsOf: "<extensions>".utf8)
                for e in events {
                    // Legacy editors consume only the primary camera for clock calibration.
                    let element = e.channel == .a ? "camera" : "auxCamera"
                    let slot = e.channel == .a ? "" : " slot=\"\(e.channel.rawValue)\""
                    let tag = "<ty:\(element) kind=\"\(e.kind.rawValue)\" time=\"\(formatter.string(from: e.date))\" elapsed=\"\(e.elapsed)\" mode=\"\(e.mode)\"\(slot)/>"
                    data.append(contentsOf: tag.utf8)
                }
                data.append(contentsOf: "</extensions>".utf8)
            }
            data.append(contentsOf: "<trkseg>\n".utf8)
            outer: for k in groups.indices {
                if k != groups.startIndex { data.append(contentsOf: divider.utf8) }
                let lo = k == groups.startIndex ? begin : 0
                let hi = k == groups.endIndex - 1 ? end : groups[k].count
                for p in groups[k][lo..<hi] {
                    data.append(contentsOf: xml(p).utf8)
                    if data.count > limit { break outer }
                }
            }
            data.append(contentsOf: close.utf8)
            if data.count <= limit {
                files.append(data)
            } else if groups.count > 1 {
                let mid = groups.startIndex + groups.count / 2
                try write(groups[..<mid], begin, groups[mid - 1].count)
                try write(groups[mid...], 0, end)
            } else if end - begin > 2 {
                let mid = (begin + end) / 2
                try write(groups, begin, mid + 1)
                try write(groups, mid, end)
            } else {
                throw TrailError.tooLarge
            }
        }
        if separate {
            for i in trip.segments.indices {
                let line = trip.segments[i]
                guard line.count >= 2, let first = line.first, line.contains(where: { first.meters(to: $0) >= 0.02 }) else { continue }
                try write(trip.segments[i...i], 0, line.count)
            }
        } else {
            try write(trip.segments[...], 0, trip.segments.last?.count ?? 0)
        }
        guard !files.isEmpty else { throw TrailError.empty }
        return files
    }
}
