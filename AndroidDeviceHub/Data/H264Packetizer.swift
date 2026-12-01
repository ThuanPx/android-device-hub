import CoreMedia
import Foundation

/// Turns scrcpy's Annex B H.264 packets into `CMSampleBuffer`s.
struct H264Packetizer {
    private var format: CMVideoFormatDescription?

    /// Stores SPS/PPS from a config packet.
    mutating func setConfig(annexB: [UInt8]) {
        let nals = Self.split(annexB)
        guard let sps = nals.first(where: { $0.first.map { $0 & 0x1F == 7 } ?? false }),
              let pps = nals.first(where: { $0.first.map { $0 & 0x1F == 8 } ?? false })
        else { return }
        var description: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let pointers = [s.baseAddress!, p.baseAddress!]
                let sizes = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &description)
            }
        }
        if status == noErr { format = description }
    }

    /// `pts` is in microseconds.
    func makeSampleBuffer(annexB: [UInt8], pts: Int64, isKey: Bool) -> CMSampleBuffer? {
        guard let format else { return nil }
        var avcc = [UInt8]()
        avcc.reserveCapacity(annexB.count + 16)
        for nal in Self.split(annexB) where !nal.isEmpty {
            let length = UInt32(nal.count)
            avcc.append(contentsOf: [UInt8(length >> 24), UInt8(length >> 16 & 0xFF),
                                     UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
            avcc.append(contentsOf: nal)
        }
        guard !avcc.isEmpty else { return nil }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr,
            let block,
            avcc.withUnsafeBytes({
                CMBlockBufferReplaceDataBytes(
                    with: $0.baseAddress!, blockBuffer: block,
                    offsetIntoDestination: 0, dataLength: avcc.count)
            }) == noErr
        else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: pts, timescale: 1_000_000),
            decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample
        else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sample, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
            first[kCMSampleAttachmentKey_NotSync] = !isKey
        }
        return sample
    }

    /// Splits an Annex B stream into NAL units without start codes.
    static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var starts: [Int] = []
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                starts.append(i + 3)
                i += 3
            } else {
                i += 1
            }
        }
        var nals: [[UInt8]] = []
        for (index, start) in starts.enumerated() {
            var end = index + 1 < starts.count ? starts[index + 1] - 3 : bytes.count
            if index + 1 < starts.count, end > start, bytes[end - 1] == 0 { end -= 1 }
            if end > start { nals.append(Array(bytes[start..<end])) }
        }
        return nals
    }
}
