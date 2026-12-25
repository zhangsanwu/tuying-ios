import Foundation

struct PreviewFrame {
    let sps, pps: [UInt8]
    let bytes: Data
    let key: Bool
}

// Hold a small out-of-order window, then discard damaged pictures until an IDR.
struct PreviewVideo {
    private var next: UInt16?
    private var held: [UInt16:[UInt8]] = [:]
    private var gap: TimeInterval?
    private var last: TimeInterval = 0
    private var annex = PreviewAnnexB()

    func cursor(at now: TimeInterval) -> UInt16? {
        guard let next, now - last < 0.3 else { return nil }
        return next &- 8
    }

    mutating func push(_ seq: UInt16, bytes: [UInt8], at now: TimeInterval) -> [PreviewFrame] {
        guard !bytes.isEmpty, bytes.count <= 2048 else { return [] }
        var want = next ?? seq
        let distance = seq &- want
        if distance > 0, (want &- seq) <= 1024 { return [] }
        if distance >= 1024 || distance % 8 != 0 {
            held.removeAll()
            gap = nil
            annex = PreviewAnnexB()
            want = seq
        }
        last = now
        held[seq] = bytes
        if seq != want, let gap, now - gap >= 0.06 {
            let nearest = held.keys.map { $0 &- want }.min() ?? 0
            want &+= nearest
            annex = PreviewAnnexB()
        }
        var frames: [PreviewFrame] = []
        while let chunk = held.removeValue(forKey:want) {
            frames += annex.feed(chunk)
            want &+= 8
            gap = nil
        }
        if !held.isEmpty && gap == nil { gap = now }
        next = want
        return frames
    }
}

// Action 5 Pro sends AVC Annex B, with AUD delimiters and an extra vendor NAL.
// Parse start codes across datagrams, never pass proprietary payloads to CoreMedia.
struct PreviewAnnexB {
    private var zeros = 0
    private var started = false
    private var nal: [UInt8] = []
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var picture = Data()
    private var key = false
    private var synced = false
    private let limit = 1_048_576

    mutating func feed(_ bytes: [UInt8]) -> [PreviewFrame] {
        var out: [PreviewFrame] = []
        for byte in bytes {
            if byte == 0 {
                zeros = min(zeros + 1, 4)
                continue
            }
            if byte == 1 && zeros >= 2 {
                if started && !nal.isEmpty { consume(&out) }
                started = true
                nal.removeAll(keepingCapacity:true)
            } else if started {
                if nal.count + zeros >= limit { self = PreviewAnnexB(); continue }
                if zeros > 0 { nal.append(contentsOf:repeatElement(0,count:zeros)) }
                nal.append(byte)
                // Finish the preceding picture immediately when the next AUD starts.
                if nal.count == 1 && byte & 31 == 9 { finish(&out) }
            }
            zeros = 0
        }
        return out
    }

    private mutating func finish(_ out: inout [PreviewFrame]) {
        guard !picture.isEmpty else { return }
        if (synced || key) && !sps.isEmpty && !pps.isEmpty {
            out.append(PreviewFrame(sps:sps,pps:pps,bytes:picture,key:key))
            synced = true
        }
        picture = Data()
        key = false
    }

    private mutating func consume(_ out: inout [PreviewFrame]) {
        guard nal[0] & 128 == 0 else { return }
        switch nal[0] & 31 {
        case 7,8:
            finish(&out)
            guard nal.count <= 4096 else { self = PreviewAnnexB(); return }
            if nal[0] & 31 == 7 {
                if sps != nal { synced = false; pps = [] }
                sps = nal
            } else {
                if pps != nal { synced = false }
                pps = nal
            }
        case 1,5:
            guard nal.count > 1 else { return }
            if nal[1] & 128 != 0 { finish(&out) } // first_mb_in_slice == 0
            guard picture.count + nal.count + 4 <= limit else { self = PreviewAnnexB(); return }
            key = key || nal[0] & 31 == 5
            var size = UInt32(nal.count).bigEndian
            withUnsafeBytes(of:&size) { picture.append(contentsOf:$0) }
            picture.append(contentsOf:nal)
        default: break
        }
    }
}

#if canImport(CoreMedia)
import CoreMedia

struct PreviewSamples {
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var format: CMVideoFormatDescription?

    mutating func make(_ frame: PreviewFrame, time: TimeInterval) -> CMSampleBuffer? {
        guard !frame.sps.isEmpty, !frame.pps.isEmpty, !frame.bytes.isEmpty else { return nil }
        if sps != frame.sps || pps != frame.pps || format == nil {
            guard frame.key else { return nil }
            var description: CMFormatDescription?
            let err = frame.sps.withUnsafeBufferPointer { a in
                frame.pps.withUnsafeBufferPointer { b in
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator:kCFAllocatorDefault,parameterSetCount:2,
                        parameterSetPointers:[a.baseAddress!,b.baseAddress!],parameterSetSizes:[a.count,b.count],
                        nalUnitHeaderLength:4,formatDescriptionOut:&description)
                }
            }
            guard err == 0, let description else { return nil }
            let size = CMVideoFormatDescriptionGetDimensions(description)
            guard (1...1920).contains(Int(size.width)), (1...1088).contains(Int(size.height)) else { return nil }
            format = description
            sps = frame.sps
            pps = frame.pps
        }
        let length = frame.bytes.count
        var block: CMBlockBuffer?
        guard let format, CMBlockBufferCreateWithMemoryBlock(allocator:kCFAllocatorDefault,
              memoryBlock:nil,blockLength:length,blockAllocator:kCFAllocatorDefault,customBlockSource:nil,
              offsetToData:0,dataLength:length,flags:0,blockBufferOut:&block) == 0, let block else { return nil }
        let copied = frame.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            CMBlockBufferReplaceDataBytes(with:raw.baseAddress!,blockBuffer:block,offsetIntoDestination:0,dataLength:length)
        }
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),
            presentationTimeStamp:CMTime(seconds:time,preferredTimescale:1_000_000),decodeTimeStamp:.invalid)
        var sample: CMSampleBuffer?
        guard copied == 0, CMSampleBufferCreateReady(allocator:kCFAllocatorDefault,dataBuffer:block,
              formatDescription:format,sampleCount:1,sampleTimingEntryCount:1,sampleTimingArray:&timing,
              sampleSizeEntryCount:1,sampleSizeArray:[length],sampleBufferOut:&sample) == 0,
              let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:true)
              else { return nil }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments,0),to:CFMutableDictionary.self)
        CFDictionarySetValue(first,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        return sample
    }
}
#endif
