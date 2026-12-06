import AVFoundation
import CoreMedia
import VideoToolbox

/// Decodes H.264 with VideoToolbox and hands the pictures to the display renderer.
///
/// Letting `AVSampleBufferDisplayLayer` decode compressed samples itself is not enough: when a
/// window is hidden or the process is throttled, CoreMedia lowers the decoder's QoS tier and,
/// at tier 3, drops every frame but one per few seconds, and never climbs back. The picture
/// then freezes while input still works. A decoder owned by the app has no QoS tiers.
///
/// Not thread-safe: `decode` is called from the single stream thread.
final class VideoDecoder: @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private var session: VTDecompressionSession?
    private var outputFormat: CMVideoFormatDescription?

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    deinit { invalidate() }

    /// Returns false when the frame could not be decoded; the caller should wait for a key frame.
    func decode(_ sample: CMSampleBuffer) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return false }
        if let session, !VTDecompressionSessionCanAcceptFormatDescription(
            session, formatDescription: format)
        {
            invalidate()
        }
        if session == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: nil, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                decompressionSessionOut: &created)
            guard status == noErr, let created else { return false }
            session = created
        }
        guard let session else { return false }

        // No asynchronous flag: the handler runs before this call returns, so frames reach
        // the renderer in stream order.
        var failed = false
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { [self] status, _, image, pts, duration in
            guard status == noErr, let image else {
                failed = true
                return
            }
            display(image, pts: pts, duration: duration)
        }
        if status != noErr || failed {
            // An invalid session (e.g. after the GPU or display was reset) must be rebuilt.
            invalidate()
            return false
        }
        return true
    }

    func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        outputFormat = nil
    }

    private func display(_ image: CVImageBuffer, pts: CMTime, duration: CMTime) {
        if let format = outputFormat,
           CMVideoFormatDescriptionMatchesImageBuffer(format, imageBuffer: image)
        {
            // reuse
        } else {
            var created: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: image, formatDescriptionOut: &created) == noErr
            else { return }
            outputFormat = created
        }
        guard let outputFormat else { return }
        var timing = CMSampleTimingInfo(
            duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: image, formatDescription: outputFormat,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample
        else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sample, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first
        {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sample)
    }
}
