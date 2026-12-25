import Foundation
import XCTest
@testable import TrailCore

final class TrailTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_700_000_000)
    private func device(_ slot: CameraSlot, mode: UInt8 = 1, recording: Bool = false,
                        fresh: Bool = true, session: UUID = UUID(), seconds: UInt8 = 0) -> ShutterPlan.Device {
        let reading = CameraReadout([mode,recording ? 3 : 1,16,6,0,seconds,0])
        return ShutterPlan.Device(slot:slot,session:session,reading:fresh ? reading : nil,recording:recording)
    }

    func testSingleShutterFollowsConnectedDevice() {
        XCTAssertNil(ShutterPlan(devices:[]).action)
        let b = ShutterPlan(devices:[device(.b)])
        XCTAssertEqual(b.focus,.b)
        XCTAssertEqual(b.action,.start)
        XCTAssertNil(b.single(.a).action)
        XCTAssertEqual(ShutterPlan(devices:[device(.c,mode:5)]).action,.photo)
        XCTAssertEqual(ShutterPlan(devices:[device(.d,recording:true)]).action,.stop)
    }

    func testGroupShutterStopsFirstAndAllowsIndividualStart() {
        let a = device(.a)
        let idle = ShutterPlan(devices:[a,device(.b,mode:40)])
        XCTAssertEqual(idle.action,.start)
        let mixed = ShutterPlan(devices:[a,device(.b,recording:true)])
        XCTAssertEqual(mixed.action,.stop)
        XCTAssertEqual(mixed.recordingCount,1)
        XCTAssertEqual(mixed.focus,.b)
        XCTAssertEqual(mixed.single(.a).action,.start)
        XCTAssertEqual(mixed.single(.b).action,.stop)
        let all = ShutterPlan(devices:CameraSlot.allCases.map { device($0,recording:true) })
        XCTAssertEqual(all.recordingCount,4)
        XCTAssertEqual(all.action,.stop)
    }

    func testGroupShutterNeverConvertsVideoToPhoto() {
        let photo = device(.a,mode:5)
        let mixed = ShutterPlan(devices:[photo,device(.b)])
        XCTAssertEqual(mixed.action,.start)
        XCTAssertEqual(mixed.focus,.b)
        XCTAssertEqual(mixed.single(.a).action,.photo)
        XCTAssertNil(ShutterPlan(devices:[photo,device(.b,mode:5)]).action)
        XCTAssertNil(ShutterPlan(devices:[device(.a,mode:255),device(.b,fresh:false)]).action)
    }

    func testStaleRecordingDoesNotInvertGroupIntent() {
        let stale = device(.a,recording:true,fresh:false)
        XCTAssertNil(ShutterPlan(devices:[stale,device(.b)]).action)
        let plan = ShutterPlan(devices:[stale,device(.b,recording:true)])
        XCTAssertEqual(plan.focus,.b)
        XCTAssertEqual(plan.action,.stop)
        XCTAssertNil(plan.single(.a).action)
    }

    func testShutterSelectionExpiresOnReconnectOrModeChangeButNotClockTick() {
        let id = UUID()
        let plan = ShutterPlan(devices:[device(.a),device(.b,recording:true,session:id)])
        let selection = plan.single(.b)
        XCTAssertNotEqual(plan,selection)
        XCTAssertEqual(selection,ShutterPlan(devices:[device(.b,recording:true,session:id,seconds:5)]))
        XCTAssertNotEqual(selection,ShutterPlan(devices:[device(.b,recording:true)]))
        XCTAssertNotEqual(selection,ShutterPlan(devices:[device(.b,mode:40,recording:true,session:id)]))
        XCTAssertNotEqual(selection,ShutterPlan(devices:[device(.b,session:id)]))
    }

    func testMultiCameraBindingsAndModelGate() {
        XCTAssertEqual(CameraSlot.a.key("bound"), "osmo.bound")
        for field in ["bound","auto","preflight","push","name"] {
            XCTAssertEqual(Set(CameraSlot.allCases.map { $0.key(field) }).count, 4)
        }
        XCTAssertEqual(CameraModel.supported([0x44,0xff,0,0]), .action5Pro)
        XCTAssertNil(CameraModel.supported([0,0,0,0]))
    }

    func testIndependentShuttersAndDisconnect() throws {
        var session = CameraSession()
        var a = RecordingDetector()
        var b = RecordingDetector()
        let frame: [UInt8] = [1,3,0,0,0,0,0]
        var second = frame
        second[5] = 1
        XCTAssertNil(a.update(frame,now:t))
        XCTAssertNil(b.update(frame,now:t))
        session.observe(try XCTUnwrap(a.update(second,now:t.addingTimeInterval(1))).tagged(.a))
        session.observe(try XCTUnwrap(b.update(second,now:t.addingTimeInterval(1.2))).tagged(.b))
        b.disconnected()
        session.observe(CameraEvent(kind:.lost,date:t,slot:.b))
        session.observe(CameraEvent(kind:.stop,date:t,slot:.a))
        XCTAssertEqual(session.open, [.b])
        XCTAssertEqual(session.started, [.a,.b])
        XCTAssertFalse(session.tracks(CameraEvent(kind:.lost,date:t,slot:.c)))
        session.observe(CameraEvent(kind:.restored,date:t,slot:.b))
        XCTAssertTrue(session.open.contains(.b))
        let idle: [UInt8] = [1,1,0,0,0,0,0]
        XCTAssertNil(b.update(idle,now:t))
        XCTAssertNil(b.update(idle,now:t))
        session.observe(try XCTUnwrap(b.update(idle,now:t)).tagged(.b))
        XCTAssertTrue(session.open.isEmpty)
    }

    func testOneGPXWithIndependentCameraEvents() throws {
        var trip = Trip(id:UUID())
        trip.apply(.begin(t))
        trip.apply(.sample(fix(0,0)))
        let legacy = CameraEvent(kind:.start,date:t)
        let previous = try JSONEncoder().encode(legacy)
        XCTAssertEqual(try JSONDecoder().decode(CameraEvent.self,from:previous).channel, .a)
        trip.apply(.camera(legacy))
        for slot in [CameraSlot.b,.c,.d] {
            trip.apply(.camera(legacy.tagged(slot)))
            trip.apply(.camera(CameraEvent(kind:.stop,date:t.addingTimeInterval(1),slot:slot)))
        }
        trip.apply(.sample(fix(2,0.0001)))
        let xml = String(decoding:try GPX.encode(trip)[0],as:UTF8.self)
        XCTAssertEqual(xml.components(separatedBy:"<ty:camera ").count-1,1)
        XCTAssertEqual(xml.components(separatedBy:"<ty:auxCamera ").count-1,6)
        XCTAssertEqual(xml.components(separatedBy:"<trkpt ").count-1,2)
        XCTAssertTrue(xml.contains("slot=\"D\""))
    }

    func testSmartLocationPolicyAndMigration() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LocationMode.preference(defaults), .smart)
        defaults.set(true, forKey: "economy")
        XCTAssertEqual(LocationMode.preference(defaults), .economy)
        defaults.set("smart", forKey: "locationMode")
        XCTAssertEqual(LocationMode.preference(defaults), .smart)
        for plugged in [true, false] {
            for saving in [true, false] {
                for walking in [true, false] {
                    for stopped in [true, false] {
                        func resolve(_ mode: LocationMode) -> LocationMode {
                            mode.effective(powered: plugged, lowPower: saving, walking: walking, longStop: stopped)
                        }
                        XCTAssertEqual(resolve(.smart), plugged && !saving && !walking && !stopped ? .navigation : .high)
                        XCTAssertEqual(resolve(.navigation), plugged ? .navigation : .high)
                        XCTAssertEqual(resolve(.high), .high)
                        XCTAssertEqual(resolve(.economy), .economy)
                    }
                }
            }
        }
    }

    func testTrafficLightKeepsTimestampsWithoutMileageAndResumesAtCrawl() throws {
        var trip = Trip(id: UUID())
        var drive = DriveFilter()
        trip.apply(.begin(t))
        trip.apply(.sample(fix(0, 0)))
        trip.apply(.sample(fix(1, 0.0001)))
        let meters = trip.meters
        for i in 2...61 {
            var raw = fix(Double(i), i.isMultiple(of: 2) ? 0.00011 : 0.00009)
            raw.speed = 0.08
            raw.course = 120
            let p = try XCTUnwrap(drive.sample(raw, speedAccuracy: 0.2, received: t.addingTimeInterval(62), trip: trip))
            trip.apply(.sample(p))
            XCTAssertEqual(p.date, raw.date)
            XCTAssertNil(p.course)
            XCTAssertEqual(drive.parked, i >= 3)
            XCTAssertEqual(drive.longStop, i >= 17)
            if i >= 3 { XCTAssertEqual(p.speed, 0) }
        }
        XCTAssertEqual(trip.segments.count, 1)
        XCTAssertEqual(trip.pointCount, 62)
        XCTAssertEqual(trip.meters, meters)
        let xml = String(decoding: try GPX.encode(trip)[0], as: UTF8.self)
        XCTAssertTrue(xml.contains("speedMps=\"0.00000000\""))
        XCTAssertEqual(xml.components(separatedBy: "<trkpt ").count - 1, 62)
        for i in 62...63 {
            var slow = fix(Double(i), i == 62 ? 0.000105 : 0.00011)
            slow.speed = 0.55
            let accepted = try XCTUnwrap(drive.sample(slow, speedAccuracy: 0.2, received: slow.date, trip: trip))
            trip.apply(.sample(accepted))
            XCTAssertEqual(drive.parked, i == 62)
        }
        XCTAssertGreaterThan(trip.meters, meters)
        XCTAssertFalse(drive.longStop)
    }

    func testDriveDoesNotFillOutagesOrConfuseUnknownSpeedWithZero() throws {
        var trip = Trip(id: UUID())
        var drive = DriveFilter()
        trip.apply(.begin(t))
        func read(_ seconds: Double, _ lon: Double, _ speed: Double, _ quality: Double = 0.2) -> Fix? {
            var p = fix(seconds, lon)
            p.speed = speed
            return drive.sample(p, speedAccuracy: quality, received: p.date, trip: trip)
        }
        for i in 0...3 {
            let p = try XCTUnwrap(read(Double(i), 0, 0))
            trip.apply(.sample(p))
        }
        XCTAssertTrue(drive.parked)
        XCTAssertNil(read(2, 0, 10))
        XCTAssertNil(read(4, 0.001, 0))
        XCTAssertNil(read(4, 0.0002, 0))
        let unknown = try XCTUnwrap(read(5, 0, 12, -1))
        XCTAssertNil(unknown.speed)
        trip.apply(.sample(unknown))
        let moving = try XCTUnwrap(read(6, 0.00002, 2))
        XCTAssertFalse(drive.parked)
        trip.apply(.sample(moving))
        let afterGap = try XCTUnwrap(read(38, 0.01, 10))
        trip.apply(.sample(afterGap))
        XCTAssertEqual(trip.segments.map { $0.count }, [6, 1])
        trip.apply(.pause(t.addingTimeInterval(39)))
        trip.apply(.resume(t.addingTimeInterval(40)))
        let afterPause = try XCTUnwrap(read(41, 0.02, 10))
        trip.apply(.sample(afterPause))
        XCTAssertEqual(trip.segments.count, 3)
        XCTAssertLessThan(trip.meters, 3)
    }

    func testMarkerTimeExcludesPausesDuringReplay() {
        var trip = Trip(id:UUID())
        trip.apply(.begin(t))
        trip.apply(.mark(fix(7,0)))
        trip.apply(.pause(t.addingTimeInterval(10)))
        trip.apply(.resume(t.addingTimeInterval(100)))
        trip.apply(.mark(fix(104,0)))
        trip.apply(.end(t.addingTimeInterval(120)))
        XCTAssertEqual(trip.markerOffsets,[7,14])
        XCTAssertEqual(trip.markers[1].date,t.addingTimeInterval(104))
    }

    func testSeparateMovieAndTripClocks() throws {
        let readout = try XCTUnwrap(CameraReadout([1,3,16,6,0,5,1]))
        var movie = MovieClock()
        movie.observe(seconds:readout.elapsed,at:t)
        XCTAssertEqual(movie.duration(at:t),261)
        movie.observe(seconds:261,at:t.addingTimeInterval(0.8))
        XCTAssertEqual(movie.duration(at:t.addingTimeInterval(1)),262)
        movie.stop(seconds:263)
        XCTAssertEqual(movie.duration(at:t.addingTimeInterval(100)),263)
        movie.observe(seconds:1,at:t.addingTimeInterval(200))
        XCTAssertEqual(movie.duration(at:t.addingTimeInterval(200)),1)
        movie.lost()
        XCTAssertNil(movie.start)
        XCTAssertEqual(movie.previous,263)
        XCTAssertEqual(MovieClock.text(263),"04:23")
        XCTAssertEqual(MovieClock.text(3765),"01:02:45")
    }

    private func fix(_ offset: Double, _ lon: Double, _ height: Double? = nil) -> Fix {
        Fix(lat: 0, lon: lon, date: t.addingTimeInterval(offset), accuracy: 5, altitude: height, speed: 10)
    }

    func testGPSWireFormatAndChinaRollover() throws {
        var feed = CameraGPS()
        feed.start(at: t)
        let p = Fix(lat: 2.5, lon: -1.25, date: t, accuracy: 5,
                    altitude: -4.5, speed: 10, course: 0)
        feed.offer(p, verticalAccuracy: 1.25, speedAccuracy: 0.25, now: t)
        // Synthetic vector computed independently, including the two CRCs.
        let expected = Data([
            170, 66, 0, 0, 0, 0, 0, 0, 3, 0, 210, 221, 0, 23, 203, 179, 52, 1, 136, 239,
            0, 0, 224, 67, 65, 255, 64, 120, 125, 1, 108, 238, 255, 255, 0, 0, 122, 68,
            0, 0, 0, 0, 0, 0, 0, 0, 226, 4, 0, 0, 136, 19, 0, 0, 25, 0, 0, 0, 0, 0, 0, 0,
            128, 151, 65, 25
        ])
        XCTAssertEqual(feed.packet(at: t, sequence: 3), expected)
        var decoder = OsmoDecoder()
        let frame = try XCTUnwrap(decoder.feed(expected).first)
        XCTAssertEqual(frame.command, 0x17)
        XCTAssertEqual(frame.body.count, 48)
        XCTAssertEqual(frame.type, 0)
        let probe = try XCTUnwrap(feed.packet(at:t,sequence:4,requestReply:true))
        let request = try XCTUnwrap(decoder.feed(probe).first)
        XCTAssertEqual(request.type, 1)
        XCTAssertEqual(request.body, frame.body)
    }

    func testGPSReceiptsRequireFreshMatchingCameraReplies() {
        var receipts = GPSReceipts()
        func reply(_ sequence: UInt16, _ code: UInt8 = 0) -> OsmoFrame {
            OsmoFrame(group:0,command:0x17,type:32,sequence:sequence,body:[code])
        }
        XCTAssertTrue(receipts.shouldRequest(at:t))
        receipts.sent(10, at:t, requestedReply:true)
        XCTAssertFalse(receipts.shouldRequest(at:t.addingTimeInterval(1)))
        XCTAssertTrue(receipts.shouldRequest(at:t.addingTimeInterval(2)))
        XCTAssertNil(receipts.receive(reply(9), at:t))
        XCTAssertFalse(receipts.confirmed(at:t))
        XCTAssertEqual(receipts.receive(reply(10),at:t),0)
        XCTAssertNil(receipts.receive(reply(10,1),at:t))
        XCTAssertTrue(receipts.confirmed(at:t))
        XCTAssertFalse(receipts.confirmed(at:t.addingTimeInterval(5)))
        receipts.sent(11,at:t,requestedReply:false)
        XCTAssertNil(receipts.receive(reply(11),at:t.addingTimeInterval(4)))
        receipts.sent(12,at:t,requestedReply:false)
        XCTAssertEqual(receipts.receive(reply(12,4),at:t),4)
        XCTAssertEqual(receipts.count,1)
        XCTAssertFalse(receipts.confirmed(at:t))
        receipts = GPSReceipts()
        XCTAssertNil(receipts.receive(reply(12),at:t))
    }

    func testGPSPreflightRequiresConsentForCurrentCamera() {
        XCTAssertFalse(CameraGPS.preflight(enabled: true, bound: nil, consent: nil))
        XCTAssertFalse(CameraGPS.preflight(enabled: true, bound: "A", consent: nil))
        XCTAssertFalse(CameraGPS.preflight(enabled: true, bound: "B", consent: "A"))
        XCTAssertFalse(CameraGPS.preflight(enabled: false, bound: "A", consent: "A"))
        XCTAssertTrue(CameraGPS.preflight(enabled: true, bound: "A", consent: "A"))
    }

    func testGPSFreshnessPauseAndReconnection() throws {
        var feed = CameraGPS()
        let p = fix(0,0)
        feed.offer(p, verticalAccuracy: -1, speedAccuracy: -1, now: t)
        XCTAssertNil(feed.packet(at:t, sequence:0))
        feed.start(at:t)
        let poor = Fix(lat:0,lon:0,date:t,accuracy:45)
        feed.offer(poor, verticalAccuracy:0, speedAccuracy:0, now:t)
        XCTAssertNil(feed.packet(at:t, sequence:0))
        feed.offer(p, verticalAccuracy: -1, speedAccuracy: -1, now: t)
        let first = try XCTUnwrap(feed.packet(at:t, sequence:1))
        XCTAssertEqual(Array(first[46..<50]),[255,255,255,255])
        XCTAssertEqual(Array(first[54..<58]),[255,255,255,255])
        XCTAssertEqual(Array(first[58..<62]),[0,0,0,0])
        feed.offer(fix(1,1), verticalAccuracy:1, speedAccuracy:1, now:t.addingTimeInterval(1))
        XCTAssertEqual(first, feed.packet(at:t.addingTimeInterval(1),sequence:1))
        XCTAssertNil(feed.packet(at:t.addingTimeInterval(2.5),sequence:2))
        feed.stop()
        XCTAssertNil(feed.packet(at:t,sequence:3))
        let resumed = t.addingTimeInterval(2)
        feed.start(at:resumed)
        feed.offer(p, verticalAccuracy:1, speedAccuracy:1, now:resumed)
        XCTAssertNil(feed.packet(at:resumed,sequence:4))
        var moving = fix(2,0)
        moving.course = 90
        feed.offer(moving, verticalAccuracy:1, speedAccuracy:1, now:resumed)
        let east = try XCTUnwrap(feed.packet(at:resumed,sequence:5))
        XCTAssertEqual(Array(east[38..<42]),[0,0,122,68])
    }

    func testRepeatedTransmissionsPreserveGPX() throws {
        var feed = CameraGPS()
        feed.start(at:t)
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        for i in 0...2 {
            let p = fix(Double(i),Double(i)*0.0001,4)
            trip.apply(.sample(p))
            feed.offer(p,verticalAccuracy:2,speedAccuracy:1,now:p.date)
            for tick in 0..<10 {
                let instant = p.date.addingTimeInterval(Double(tick)/10)
                XCTAssertNotNil(feed.packet(at:instant,sequence:UInt16(tick)))
            }
        }
        feed.stop()
        trip.apply(.sample(fix(3,0.0003)))
        let xml = String(decoding:try GPX.encode(trip)[0],as:UTF8.self)
        XCTAssertEqual(xml.components(separatedBy:"<trkpt ").count-1,4)
        XCTAssertTrue(xml.contains("2023-11-14T22:13:23.000Z"))
    }

    func testRealStatusFieldsAndPreviewMode() throws {
        var body = [UInt8](repeating:0,count:38)
        body[0] = 40
        body[1] = 1
        body[2] = 16
        body[3] = 3
        body[16] = 4
        body[23] = 0x90
        body[24] = 0x24
        body[37] = 84
        let state = try XCTUnwrap(CameraReadout(body))
        XCTAssertEqual(state.mode,.night)
        XCTAssertEqual(state.format,"4K · 30 fps")
        XCTAssertEqual(state.battery,84)
        XCTAssertEqual(state.remaining,9360)
        XCTAssertEqual(state.capacity,1024)
        XCTAssertNil(state.warning)
        body[29] = 1
        XCTAssertNil(CameraReadout(body))
        XCTAssertNil(CameraReadout([1,1]))
        let minimal = try XCTUnwrap(CameraReadout([1,1,16,6,0,0,0]))
        XCTAssertNil(minimal.battery)
        XCTAssertNil(minimal.remaining)
        XCTAssertEqual(minimal.format,"4K · 60 fps")
    }

    func testStartAndStopAreDirectional() throws {
        let id: [UInt8] = [1,2,3,4,5,6]
        let idle = try XCTUnwrap(CameraReadout([1,1,16,6,0,0,0]))
        let video = try XCTUnwrap(CameraReadout([1,3,16,6,0,1,0]))
        let photo = try XCTUnwrap(CameraReadout([5,1,4,0,0,0,0]))
        let begin = CameraCommand.start.frame(identity:id,sequence:3)
        XCTAssertEqual(begin.body,[1,2,3,4,0,0,0,0,0])
        XCTAssertEqual(begin.command,3)
        XCTAssertEqual(begin.group,29)
        XCTAssertEqual(CameraCommand.stop.frame(identity:id,sequence:4).body,[1,2,3,4,1,0,0,0,0])
        XCTAssertTrue(CameraCommand.start.allowed(idle,recording:false))
        XCTAssertFalse(CameraCommand.stop.allowed(idle,recording:false))
        XCTAssertFalse(CameraCommand.start.allowed(video,recording:true))
        XCTAssertFalse(CameraCommand.start.confirmed(video,recording:false))
        XCTAssertTrue(CameraCommand.start.confirmed(video,recording:true))
        XCTAssertFalse(CameraCommand.stop.confirmed(idle,recording:true))
        XCTAssertTrue(CameraCommand.stop.confirmed(idle,recording:false))
        XCTAssertFalse(CameraCommand.start.allowed(photo,recording:false))
        XCTAssertTrue(CameraCommand.photo.allowed(photo,recording:false))
    }

    func testModeChangesOnlyWhileIdle() throws {
        for mode in CaptureMode.allCases {
            let cmd = CameraCommand.mode(mode)
            let frame = cmd.frame(identity:[1,2,3,4],sequence:9)
            XCTAssertEqual(frame.command,4)
            XCTAssertEqual(frame.body,[1,2,3,4,mode.rawValue,0,0,0,0])
            let ready = try XCTUnwrap(CameraReadout([mode.rawValue,1,0,0,0,0,0]))
            XCTAssertTrue(cmd.confirmed(ready,recording:false))
            XCTAssertFalse(cmd.allowed(ready,recording:true))
            XCTAssertFalse(cmd.allowed(try XCTUnwrap(CameraReadout([1,3,16,6,0,2,0])),recording:false))
        }
    }

    func testOsmoFrame() {
        let bytes = Data([0xAA,0x1B,0,1,0,0,0,0,5,0,0x57,0xEE,0x1D,4,0,0,0x33,0xFF,10,1,0x47,0x39,0x36,0xF4,0xFA,0xE1,0xD0])
        var parser = OsmoDecoder()
        var corrupt = bytes
        corrupt[16] ^= 1
        XCTAssertTrue(parser.feed(corrupt + bytes.prefix(11)).isEmpty)
        let decoded = parser.feed(bytes.dropFirst(11) + bytes)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded.first?.encode(), bytes)
        XCTAssertFalse(decoded.first?.action5Allowed ?? true)
    }

    func testOnlyRunningVideoTriggersTrip() throws {
        var detector = RecordingDetector()
        for b: [UInt8] in [[5,3,0,0,0,1,0],[5,3,0,0,0,2,0],[1,5,0,0,0,3,0],[1,3,0,0,0,0,0]] {
            XCTAssertNil(detector.update(b, now: t))
        }
        let start = try XCTUnwrap(detector.update([1,3,0,0,0,1,0],now:t))
        XCTAssertEqual(start.kind, .start)
        detector.disconnected()
        XCTAssertNil(detector.update([1,3,0,0,0,0,0],now:t))
        XCTAssertTrue(detector.recording)
        let idle: [UInt8] = [1,1,0,0,0,0,0]
        XCTAssertNil(detector.update(idle,now:t))
        XCTAssertNil(detector.update(idle,now:t))
        XCTAssertEqual(detector.update(idle,now:t)?.kind, .stop)
        let j = try store()
        var trip = try j.start(t)
        try j.append(.camera(start),to:&trip)
        try j.append(.sample(fix(1,0)),to:&trip)
        try j.append(.sample(fix(2,0.0001)),to:&trip)
        let read = try j.read(trip.id)
        XCTAssertEqual(read.cameraEvents,[start])
        let xml = String(decoding: try GPX.encode(read)[0], as: UTF8.self)
        XCTAssertTrue(xml.contains("<ty:camera kind=\"start\" time=\"2023-11-14T22:13:20.000Z\" elapsed=\"1\" mode=\"1\"/></extensions><trkseg>"))
    }

    func testLiveTimerIgnoresPausedTimeAndPreviousSegment() throws {
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        let point = fix(2, 1)
        trip.apply(.sample(point))
        trip.apply(.mark(point))
        func state(_ seconds: Double) -> LiveSnapshot {
            trip.liveSnapshot(at: t.addingTimeInterval(seconds), latest: point, places: nil)
        }
        XCTAssertEqual(state(5).timerStart, t)
        XCTAssertEqual(state(5).speed, 36)
        XCTAssertTrue(state(5).canMark)
        XCTAssertNil(state(12).speed)
        trip.apply(.pause(t.addingTimeInterval(6)))
        XCTAssertTrue(state(7).paused)
        XCTAssertNil(state(7).accuracy)
        XCTAssertEqual(state(8).elapsed, 6)
        trip.apply(.resume(t.addingTimeInterval(9)))
        XCTAssertEqual(state(10).timerStart, t.addingTimeInterval(3))
        XCTAssertEqual(state(10).elapsed, 7)
        XCTAssertFalse(state(10).canMark)
        XCTAssertEqual(state(10).marks, 1)
    }

    func testLivePayloadOmitsCoordinatesAndBoundsRoute() throws {
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        let snapshot = trip.liveSnapshot(at: t, latest: fix(0, 1), places: nil)
        XCTAssertNil(snapshot.route)
        let encoded = try JSONEncoder().encode(snapshot)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["timerStart", "elapsed", "meters", "speed", "accuracy", "marks"])
        let long = String(repeating: "山", count: 4000)
        let named = trip.liveSnapshot(at: t, latest: nil, places: TripPlaces(start: long, end: "海"))
        XCTAssertTrue(named.route?.hasSuffix(" → 海") == true)
        XCTAssertLessThan(try JSONEncoder().encode(named).count, 1024)
    }

    private func store() throws -> Journal {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try Journal(root: url)
    }

    func testPauseDoesNotAddGapOrTime() throws {
        let j = try store()
        var trip = try j.start(t)
        try j.append(.sample(fix(0, 0)), to: &trip)
        try j.append(.sample(fix(1, 0.0001)), to: &trip)
        try j.append(.pause(t.addingTimeInterval(2)), to: &trip)
        XCTAssertNil(trip.accept(fix(3, 0.0002), received: t.addingTimeInterval(3)))
        try j.append(.resume(t.addingTimeInterval(62)), to: &trip)
        try j.append(.sample(fix(63, 1)), to: &trip)
        try j.append(.sample(fix(64, 1.0001)), to: &trip)
        try j.append(.end(t.addingTimeInterval(65)), to: &trip)
        XCTAssertEqual(trip.meters, 22.24, accuracy: 0.1)
        XCTAssertEqual(trip.duration, 5)
        let (pending, history) = try j.open()
        XCTAssertNil(pending)
        XCTAssertEqual(history.first?.count, 4)
        XCTAssertEqual(try GPX.encode(trip, separate: true).count, 2)
        let xml = String(decoding: try GPX.encode(trip)[0], as: UTF8.self)
        XCTAssertEqual(xml.components(separatedBy: "<trkseg>").count, 3)
        try j.remove(trip.id)
        XCTAssertTrue(try j.open().1.isEmpty)
    }

    func testInterruptedLastWriteAndRecovery() throws {
        let j = try store()
        var trip = try j.start(t)
        try j.append(.sample(fix(1, 0)), to: &trip)
        let file = try FileHandle(forWritingTo: j.url(trip.id))
        try file.seekToEnd()
        try file.write(contentsOf: Data("{unfinished".utf8))
        try file.close()
        var restored = try XCTUnwrap(j.open().0)
        XCTAssertFalse(restored.active)
        XCTAssertEqual(restored.duration, 1)
        try j.append(.resume(t.addingTimeInterval(60)), to: &restored)
        try j.append(.sample(fix(62, 1)), to: &restored)
        XCTAssertEqual(try j.open().0?.duration, 3)
        XCTAssertEqual(restored.meters, 0)
        XCTAssertThrowsError(try GPX.encode(restored))
    }

    func testRejectDriftJumpsAndStaleCoordinates() {
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        trip.apply(.sample(fix(0, 0)))
        let now = t.addingTimeInterval(2)
        XCTAssertNil(trip.accept(fix(-1, 0), received: now))
        XCTAssertNil(trip.accept(fix(0.5, 0), received: now))
        XCTAssertNil(trip.accept(fix(1, 1), received: now))
        XCTAssertNil(trip.accept(fix(1, 181), received: now))
        XCTAssertNil(trip.accept(fix(1, 0.0001), received: now.addingTimeInterval(125)))
        var stationary = fix(1, 0.000001)
        stationary.speed = 0
        XCTAssertNil(trip.accept(stationary, received: now))
        XCTAssertNotNil(trip.accept(fix(1, 0.0001), received: now))
        trip.apply(.sample(fix(35, 0.2)))
        XCTAssertEqual(trip.segments.count, 2)
        XCTAssertEqual(trip.meters, 0)
    }

    func testStationaryRefinementDoesNotChangeStoredRoute() {
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        let initial = Fix(lat: 0, lon: 0, date: t, accuracy: 32)
        trip.apply(.sample(initial))
        let now = t.addingTimeInterval(3)
        let refined = Fix(lat: 0, lon: 0.00009, date: now, accuracy: 3)
        XCTAssertNil(trip.accept(refined, received: now))
        XCTAssertEqual(trip.displayFix(refined, received: now, previous: initial), refined)
        XCTAssertEqual(trip.pointCount, 1)
        XCTAssertEqual(trip.lastRecorded, initial)
        XCTAssertEqual(trip.meters, 0)
        XCTAssertNil(trip.displayFix(refined, received: now.addingTimeInterval(10), previous: nil))
        let jump = Fix(lat: 0, lon: 0.05, date: now, accuracy: 5)
        XCTAssertNil(trip.displayFix(jump, received: now, previous: nil))
        trip.apply(.pause(now))
        XCTAssertNil(trip.displayFix(refined, received: now, previous: nil))
    }

    func testTelemetryAndNamedMarkerRecovery() throws {
        let j = try store()
        var trip = try j.start(t)
        var point = fix(1, 0)
        point.course = 90
        try j.append(.sample(point), to: &trip)
        try j.append(.sample(fix(2, 0.0001)), to: &trip)
        try j.append(.mark(fix(3, 0.0001)), to: &trip)
        try j.append(.label(0, "桥 & 河"), to: &trip)
        let restored = try j.read(trip.id)
        let xml = String(decoding: try GPX.encode(restored)[0], as: UTF8.self)
        XCTAssertTrue(xml.contains("speedMps=\"10.00000000\""))
        XCTAssertTrue(xml.contains("accuracyM=\"5.00000000\""))
        XCTAssertEqual(xml.components(separatedBy: "courseDeg=\"90.00000000\"").count, 2)
        XCTAssertTrue(xml.contains("<name>桥 &amp; 河</name><type>highlight</type>"))
    }

    func testGPXFormatAndSplitting() throws {
        var trip = Trip(id: UUID())
        trip.apply(.begin(t))
        for i in 0..<40 {
            let point = fix(Double(i), Double(i) / 10_000, i == 0 ? -3.5 : nil)
            trip.apply(.sample(point))
            if i == 3 { trip.apply(.mark(point)) }
        }
        let full = String(decoding: try GPX.encode(trip)[0], as: UTF8.self)
        XCTAssertTrue(full.contains("2023-11-14T22:13:20.000Z"))
        XCTAssertTrue(full.contains("<ele>-3.50000000</ele>"))
        XCTAssertEqual(full.components(separatedBy: "<ele>").count, 2)
        XCTAssertEqual(full.components(separatedBy: "<trkpt ").count, 41)
        XCTAssertTrue(full.contains("<wpt "))
        let parts = try GPX.encode(trip, limit: 900)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 900 })
        let joined = parts.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertEqual(joined.components(separatedBy: "<type>highlight</type>").count, 2)
        for i in 0..<40 {
            XCTAssertTrue(joined.contains(String(format: "lon=\"%.8f\"", locale: Locale(identifier: "en_US_POSIX"), Double(i)/10_000)))
        }
        XCTAssertThrowsError(try GPX.encode(trip, limit: 120))
    }
}
