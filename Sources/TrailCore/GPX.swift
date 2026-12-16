import Foundation

enum GPX {
    static let byteLimit = 16 * 1024 * 1024 - 1

    static func encode(_ trip: Trip, separate: Bool = false, limit: Int = byteLimit) throws -> [Data] {
        guard trip.pointCount >= 2, trip.meters >= 0.02 else { throw TrailError.empty }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let locale = Locale(identifier: "en_US_POSIX")
        func decimal(_ n: Double) -> String { String(format: "%.8f", locale: locale, n) }
        func xml(_ p: Fix, marker: Bool = false) -> String {
            let tag = marker ? "wpt" : "trkpt"
            let ele = p.altitude.map { "<ele>\(decimal($0))</ele>" } ?? ""
            let name = marker ? "<name>精彩标记</name>" : ""
            return "<\(tag) lat=\"\(decimal(p.lat))\" lon=\"\(decimal(p.lon))\">\(ele)<time>\(formatter.string(from: p.date))</time>\(name)</\(tag)>\n"
        }
        let header = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1" creator="Tuying Trail">

        """
        let open = "<trk><name>途影轨迹</name><trkseg>\n"
        let close = "</trkseg></trk></gpx>\n"
        let divider = "</trkseg><trkseg>\n"
        var files = [Data]()
        func write(_ groups: ArraySlice<[Fix]>, _ begin: Int, _ end: Int) throws {
            guard let first = groups.first, let last = groups.last, !first.isEmpty, !last.isEmpty else { return }
            let from = first[begin].date
            let until = last[end - 1].date
            var data = Data(header.utf8)
            for p in trip.markers where p.date >= from && p.date <= until {
                data.append(contentsOf: xml(p, marker: true).utf8)
            }
            data.append(contentsOf: open.utf8)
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
