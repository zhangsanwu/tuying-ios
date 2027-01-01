import XCTest
@testable import TrailCore

final class PhoneTests:XCTestCase {
    func testClosingCameraMustReleaseBeforeNextOpen() {
        var slot = PhoneSessionSlot<NSObject>()
        for _ in 0..<20 {
            let camera = NSObject()
            XCTAssertTrue(slot.open(camera))
            XCTAssertTrue(slot.beginClose() === camera)
            XCTAssertFalse(slot.open(NSObject()))
            XCTAssertNil(slot.beginClose())
            XCTAssertFalse(slot.finishClose(NSObject()))
            XCTAssertTrue(slot.closing)
            XCTAssertTrue(slot.finishClose(camera))
            XCTAssertNil(slot.current)
        }
    }
    func testLateCloseCannotReleaseAReopenedCamera() {
        var slot = PhoneSessionSlot<NSObject>()
        let first = NSObject(), second = NSObject()
        XCTAssertTrue(slot.open(first))
        XCTAssertFalse(slot.finishClose(first))
        XCTAssertTrue(slot.beginClose() === first)
        XCTAssertTrue(slot.finishClose(first))
        XCTAssertTrue(slot.open(second))
        XCTAssertFalse(slot.finishClose(first))
        XCTAssertTrue(slot.current === second)
        XCTAssertFalse(slot.closing)
    }
    func testPresets() throws {
        let p = PhoneProfile()
        XCTAssertFalse(p.mic)
        XCTAssertTrue(p.hevc)
        XCTAssertEqual(p.lens,"后置主摄")
        XCTAssertEqual(p.zoom,1)
        XCTAssertLessThan(PhoneProfile.preset(.night).bias,0)
        XCTAssertEqual(p.height,2160)
        XCTAssertEqual(p.rate(60),30)
        XCTAssertEqual(PhoneProfile.preset(.night).bias,-0.7)
        XCTAssertEqual(PhoneProfile.preset(.film).stabilization,.cinema)
        XCTAssertEqual(PhoneProfile.preset(.trip).stabilization,.off)
        for scene in PhoneProfile.Scene.allCases {
            var profile = PhoneProfile.preset(scene)
            XCTAssertEqual(profile.height,2160)
            XCTAssertEqual(profile.fps,30)
            XCTAssertFalse(profile.follow)
            XCTAssertEqual(profile.rate(60),30)
            profile.ultra = true
            XCTAssertEqual(profile.lens,"后置超广角")
            profile.follow = true
            XCTAssertEqual(profile.rate(25),25)
            XCTAssertEqual(profile.rate(120),profile.fps)
            XCTAssertEqual(try JSONDecoder().decode(PhoneProfile.self,from:JSONEncoder().encode(profile)),profile)
        }
    }
    func testStandaloneDoesNotFollowCameraEvents() {
        var link = PhoneLink()
        link.solo()
        XCTAssertFalse(link.confirmed())
        XCTAssertFalse(link.linked)
        link.prepare(enabled:true,together:true,hasStarter:true)
        XCTAssertTrue(link.confirmed())
        XCTAssertTrue(link.linked)
        XCTAssertFalse(link.confirmed())
        XCTAssertTrue(link.linked)
        link.cancel()
        XCTAssertFalse(link.linked)
    }
    func testLinkOnlyForRequestedGroupAndOnlyOnce() {
        for enabled in [true,false] {
            for together in [true,false] {
                for ready in [true,false] {
                    var link = PhoneLink()
                    link.prepare(enabled:enabled,together:together,hasStarter:ready)
                    XCTAssertEqual(link.confirmed(), enabled && together && ready)
                    XCTAssertFalse(link.confirmed())
                    link.prepare(enabled:true,together:true,hasStarter:true)
                    link.cancel()
                    XCTAssertFalse(link.confirmed())
                }
            }
        }
    }
}
