import Foundation

// A completed newline is a commit boundary. Recovery never joins two drives.
struct Journal {
    let root: URL
    private let fm = FileManager.default

    init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var folder = root
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                             ofItemAtPath: root.path)
        #endif
    }

    func url(_ id: UUID, _ ext: String = "log") -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension(ext)
    }

    private func atomic(_ data: Data, to path: URL) throws {
        #if os(iOS)
        try data.write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: path, options: .atomic)
        #endif
    }

    // Names are independent of GPS data and the regenerable summary cache.
    func places(_ id: UUID) -> TripPlaces {
        guard let data = try? Data(contentsOf: url(id, "places")),
              let value = try? JSONDecoder().decode(TripPlaces.self, from: data) else { return TripPlaces() }
        return value
    }

    func savePlaces(_ value: TripPlaces, for id: UUID) throws {
        let file = url(id, "places")
        if value.empty {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        } else {
            try atomic(try JSONEncoder().encode(value), to: file)
        }
    }

    func start(_ date: Date, id: UUID = UUID(), places: TripPlaces = TripPlaces()) throws -> Trip {
        var trip = Trip(id: id)
        let entry = Entry.begin(date)
        if !places.empty { try savePlaces(places, for: trip.id) }
        do {
            try atomic(try JSONEncoder().encode(entry) + Data([10]), to: url(trip.id))
        } catch {
            if !places.empty { try? savePlaces(TripPlaces(), for: trip.id) }
            throw error
        }
        trip.apply(entry)
        return trip
    }

    func append(_ event: Entry, to trip: inout Trip) throws {
        guard !trip.finished else { throw TrailError.conflict }
        let handle = try FileHandle(forWritingTo: url(trip.id))
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        do {
            try handle.write(contentsOf: try JSONEncoder().encode(event) + Data([10]))
            try handle.synchronize()
        } catch {
            try? handle.truncate(atOffset: offset)
            throw error
        }
        trip.apply(event)
    }

    func read(_ id: UUID, repair: Bool = false) throws -> Trip {
        let data = try Data(contentsOf: url(id))
        guard let end = data.lastIndex(of: 10) else { throw TrailError.broken }
        var trip = Trip(id: id)
        let decoder = JSONDecoder()
        for row in data[..<end].split(separator: 10) {
            try trip.apply(decoder.decode(Entry.self, from: Data(row)))
        }
        guard trip.started != nil else { throw TrailError.broken }
        if repair && end + 1 < data.count {
            try atomic(Data(data[...end]), to: url(id))
        }
        return trip
    }

    func cache(_ trip: Trip) throws {
        guard trip.finished else { throw TrailError.conflict }
        try atomic(try JSONEncoder().encode(trip.summary), to: url(trip.id, "index"))
    }

    func open() throws -> (Trip?, [Summary]) {
        var pending: Trip?
        var history: [Summary] = []
        for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "log" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            if let data = try? Data(contentsOf: url(id, "index")),
               let item = try? JSONDecoder().decode(Summary.self, from: data), item.id == id {
                history.append(item)
                continue
            }
            var trip = try read(id, repair: true)
            if trip.finished {
                history.append(trip.summary)
                try? cache(trip)
            } else {
                guard pending == nil else { throw TrailError.conflict }
                if trip.active { try append(.pause(trip.lastEvent), to: &trip) }
                pending = trip
            }
        }
        return (pending, history.sorted { $0.date > $1.date })
    }

    func remove(_ id: UUID) throws {
        let index = url(id, "index")
        if fm.fileExists(atPath: index.path) { try fm.removeItem(at: index) }
        try savePlaces(TripPlaces(), for: id)
        try fm.removeItem(at: url(id))
    }
}
