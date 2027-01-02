import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import TrailCore

final class PhoneTests:XCTestCase {
    func testCompleteFinderKeepsToolbarInsideImageAndSafeArea() {
        for (width, height, top, bottom) in [(393,852,59,34), (390,844,47,34),
                                             (430,932,59,34), (375,667,20,0), (320,568,20,0)] {
            let safe = CGSize(width:CGFloat(width),height:CGFloat(height - top - bottom))
            let layout = PhoneFinderLayout(safeSize:safe,top:CGFloat(top),bottom:CGFloat(bottom),fill:false)
            XCTAssertEqual(layout.preview.midY + CGFloat(top), CGFloat(height)/2, accuracy:0.001)
            XCTAssertEqual(layout.preview.width / layout.preview.height, 9.0/16, accuracy:0.001)
            XCTAssertGreaterThanOrEqual(layout.toolbarInset,12)
            XCTAssertGreaterThanOrEqual(layout.toolbarInset - layout.preview.minY,11.99)
            XCTAssertLessThan(layout.toolbarInset + 44, layout.preview.maxY)
        }
    }

    func testSwitchingFinderToFillKeepsWholeScreenAndOriginalToolbar() {
        let safe = CGSize(width:393,height:759)
        let fit = PhoneFinderLayout(safeSize:safe,top:59,bottom:34,fill:false)
        XCTAssertEqual(fit.preview.width,393)
        XCTAssertEqual(fit.toolbarInset + 59,88.6667,accuracy:0.001)
        let filled = PhoneFinderLayout(safeSize:safe,top:59,bottom:34,fill:true)
        XCTAssertEqual(filled.preview,CGRect(x:0,y:-59,width:393,height:852))
        XCTAssertEqual(filled.toolbarInset,0)
    }

    func testLandscapeFinderFitFillAndLeftRightInsets() {
        for (width,height,left,right,bottom) in [(852,393,59,59,21),(667,375,0,0,0),
                                                 (932,430,62,62,21),(812,375,44,0,21),(812,375,0,44,21)] {
            let safe = CGSize(width:CGFloat(width-left-right),height:CGFloat(height-bottom))
            for fill in [true,false] {
                let layout = PhoneFinderLayout(safeSize:safe,top:0,bottom:CGFloat(bottom),fill:fill,
                                               leading:CGFloat(left),trailing:CGFloat(right))
                XCTAssertTrue(layout.landscape)
                let rect = layout.preview.offsetBy(dx:CGFloat(left),dy:0)
                XCTAssertEqual(rect.midX,CGFloat(width)/2,accuracy:0.001)
                XCTAssertEqual(rect.midY,CGFloat(height)/2,accuracy:0.001)
                if fill {
                    XCTAssertEqual(rect,CGRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height)))
                } else {
                    XCTAssertEqual(rect.width/rect.height,16.0/9,accuracy:0.001)
                    XCTAssertLessThanOrEqual(rect.width,CGFloat(width)+0.001)
                    XCTAssertLessThanOrEqual(rect.height,CGFloat(height)+0.001)
                    XCTAssertTrue(abs(rect.width-CGFloat(width)) < 0.001 || abs(rect.height-CGFloat(height)) < 0.001)
                }
            }
        }
    }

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
        XCTAssertEqual(PhoneProfile.preset(.night).bias,-0.3)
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
    func testHDRRequiresHEVCAndPersists() throws {
        var p = PhoneProfile.preset(.night)
        XCTAssertFalse(p.hdr)
        p.hevc = false
        p.hdr = true
        XCTAssertTrue(p.hevc)
        XCTAssertTrue(p.description.contains("HDR"))
        XCTAssertEqual(p.rate(nil),30)
        XCTAssertEqual(p.height,2160)
        XCTAssertEqual(try JSONDecoder().decode(PhoneProfile.self,from:JSONEncoder().encode(p)),p)
    }
    func testLegacyNightExposureMigration() throws {
        var p = PhoneProfile.preset(.night)
        p.bias = -0.7
        let old = try JSONDecoder().decode(PhoneProfile.self,from:JSONEncoder().encode(p))
        XCTAssertFalse(old.hdr)
        XCTAssertEqual(old.updatedPreset.bias,-0.3)
        p.scene = .custom
        XCTAssertEqual(p.updatedPreset.bias,-0.7)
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
