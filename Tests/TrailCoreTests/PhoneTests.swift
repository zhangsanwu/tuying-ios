import XCTest
@testable import TrailCore

final class PhoneTests:XCTestCase {
    func testPresets() throws {
        let p = PhoneProfile()
        XCTAssertTrue(p.front && p.mic && p.hevc)
        XCTAssertEqual(p.height,2160)
        XCTAssertEqual(p.rate(60),30)
        XCTAssertEqual(PhoneProfile.preset(.film).fps,24)
        XCTAssertEqual(PhoneProfile.preset(.trip).height,1080)
        for scene in PhoneProfile.Scene.allCases {
            var profile = PhoneProfile.preset(scene)
            profile.front = false
            profile.follow = true
            XCTAssertEqual(profile.rate(25),25)
            XCTAssertEqual(profile.rate(120),profile.fps)
            XCTAssertEqual(try JSONDecoder().decode(PhoneProfile.self,from:JSONEncoder().encode(profile)),profile)
        }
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
