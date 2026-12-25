import Foundation
import XCTest
import CoreMedia
@testable import TrailCore

final class PreviewTests: XCTestCase {
    private func packet(_ type: UInt8, _ seq: UInt16, _ body: [UInt8]) -> Data {
        PreviewLink.datagram(type,session:0x4c21,seq:seq,body:body)
    }

    func testRegistrationAndWindow() throws {
        var link = PreviewLink(session:0x4c21,base:0x5a38)
        let hello = try XCTUnwrap(link.tick(0).first)
        XCTAssertEqual(hello.count,48)
        XCTAssertEqual(Array(hello.prefix(10)),[0x30,0x80,0x21,0x4c,0,0,0,0xdd,0x38,0x5a])
        var corrupt = hello
        corrupt[7] ^= 1
        _ = link.receive(corrupt,at:0.01)
        _ = link.receive(Data(hello.dropLast()),at:0.02)
        XCTAssertEqual(link.phase,.handshake)
        XCTAssertTrue(link.tick(0.3).isEmpty)
        XCTAssertEqual(link.tick(0.4),[hello])
        _ = link.receive(hello,at:0.5)
        for i in 1...5 {
            let batch = link.tick(0.5 + Double(i) * 0.41)
            let ack = try XCTUnwrap(batch.first)
            XCTAssertEqual(ack.count,34)
            XCTAssertEqual(ack[6],4)
            XCTAssertEqual(Array(ack[24...27]),[0x38,0x5a,0x38,0x5a])
            if i == 5 {
                let info = try XCTUnwrap(batch.last)
                XCTAssertEqual(Array(info[4...6]),[0x40,0x5a,5])
                XCTAssertEqual(Array(info[28...30]),[0x80,0,0x81])
            }
        }
        XCTAssertEqual(link.tick(3).last?[30],0x88)
        let messages = link.tick(3.4)
        XCTAssertEqual(messages.filter { $0[6] == 5 }.map { $0[30] },[0x81,0x82,0x4f])
        XCTAssertEqual(link.phase,.streaming)
        _ = link.receive(packet(2,64,[UInt8](repeating:0,count:13)),at:3.5)
        let ack = try XCTUnwrap(link.tick(3.55).first)
        XCTAssertEqual(Array(ack[8...11]),[64,0,64,0])
        let status: [UInt8] = [0,0,40,0] + [UInt8](repeating:0,count:22)
        _ = link.receive(packet(1,0,status),at:4)
        XCTAssertEqual(link.tick(4.1).first?[8],40)
        for tick in 1...200 {
            for message in link.tick(5 + Double(tick)*0.05) where message[6] == 5 {
                XCTAssertEqual(message[29],0)
                XCTAssertTrue([0x81,0x82,0x4f,0x88].contains(message[30]))
            }
        }
    }

    // Two black 160x90 frames encoded locally with ffmpeg, no camera data.
    private let clip: [UInt8] = [0,0,0,1,9,16,0,0,0,1,103,66,192,11,218,10,55,228,192,68,0,0,3,0,4,0,0,3,0,240,60,80,170,128,0,0,0,1,104,206,15,200,0,0,1,101,136,132,58,38,40,0,9,2,201,201,201,201,201,201,201,201,201,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,93,117,215,94,0,0,0,1,9,48,0,0,1,65,154,32,46,129,236]

    func testAnnexBToCoreMediaWithSplitStartCodesAndVendorNAL() throws {
        var decoder = PreviewAnnexB()
        var bytes = clip
        bytes.insert(contentsOf:[0,0,1,255,42,42],at:6)
        bytes += [0,0,1,9,16,0,0,1,9]
        let frames = bytes.flatMap { decoder.feed([$0]) }
        XCTAssertEqual(frames.map(\.key),[true,false])
        var samples = PreviewSamples()
        for (index,frame) in frames.enumerated() {
            let sample = try XCTUnwrap(samples.make(frame,time:Double(index)/30))
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            XCTAssertEqual(dimensions.width,160)
            XCTAssertEqual(dimensions.height,90)
            XCTAssertEqual(CMSampleBufferGetTotalSampleSize(sample),frame.bytes.count)
            XCTAssertEqual(frame.bytes[4] & 31,frame.key ? 5 : 1)
        }
    }

    func testReorderDuplicatesAndWrap() {
        var video = PreviewVideo()
        XCTAssertTrue(video.push(65528,bytes:Array(clip.prefix(12)),at:0).isEmpty)
        XCTAssertTrue(video.push(8,bytes:Array(clip.dropFirst(22)),at:0.01).isEmpty)
        XCTAssertEqual(video.cursor(at:0.01),65528)
        let frames = video.push(0,bytes:Array(clip[12..<22]),at:0.02)
        XCTAssertEqual(frames.map(\.key),[true])
        XCTAssertTrue(video.push(8,bytes:clip,at:0.03).isEmpty)
        XCTAssertEqual(video.cursor(at:0.03),8)
        XCTAssertNil(video.cursor(at:0.4))
    }

    func testGapDropsDamagedPictureAndWaitsForKeyframe() {
        var video = PreviewVideo()
        _ = video.push(8,bytes:Array(clip.prefix(45)),at:0)
        _ = video.push(24,bytes:Array(clip.dropFirst(50)),at:0.01)
        XCTAssertTrue(video.push(32,bytes:[0,0,1,9],at:0.1).isEmpty)
        XCTAssertEqual(video.push(40,bytes:clip,at:0.2).map(\.key),[true])
        XCTAssertEqual(video.push(3000,bytes:clip,at:1).map(\.key),[true])
    }
}
