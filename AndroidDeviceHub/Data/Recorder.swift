import AVFoundation
import Foundation

/// Writes the H.264 samples to an MP4 without re-encoding. Thread-safe; fed from the reader thread.
final class Recorder: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private let writer: AVAssetWriter
    private var input: AVAssetWriterInput?
    private var started = false
    private var finished = false

    init(url: URL) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(url: url, fileType: .mp4)
    }

    /// Starts at the first key frame; later samples are appended as they come.
    func append(_ sample: CMSampleBuffer, isKey: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if !started {
            guard isKey else { return }
            let input = AVAssetWriterInput(
                mediaType: .video, outputSettings: nil,
                sourceFormatHint: CMSampleBufferGetFormatDescription(sample))
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { finished = true; return }
            writer.add(input)
            guard writer.startWriting() else { finished = true; return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
            self.input = input
            started = true
        }
        if let input, input.isReadyForMoreMediaData, writer.status == .writing {
            input.append(sample)
        }
    }

    private func closeInput() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        input?.markAsFinished()
        return started
    }

    /// Finalizes the file. Returns an error message when nothing could be written.
    func finish() async -> String? {
        guard closeInput() else {
            writer.cancelWriting()
            return "Nothing was recorded."
        }
        await writer.finishWriting()
        return writer.status == .completed ? nil : writer.error?.localizedDescription
    }
}

/// Lets the main actor swap the recorder the reader thread writes to.
final class RecorderHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Recorder?

    var recorder: Recorder? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}
