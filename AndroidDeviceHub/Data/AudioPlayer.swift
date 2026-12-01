import AVFoundation

/// Plays scrcpy's raw audio (48 kHz, 16-bit little-endian, stereo) through the default output.
final class AudioPlayer: @unchecked Sendable {
    static let rawCodecID: UInt32 = 0x0072_6177  // "raw"

    private static let sampleRate = 48_000.0
    /// Beyond this backlog new audio is dropped, so sound never lags far behind the screen.
    private static let maxQueuedFrames = 14_400  // 300 ms

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(
        standardFormatWithSampleRate: AudioPlayer.sampleRate, channels: 2)!
    private let lock = NSLock()
    private var queuedFrames = 0
    private var stopped = false

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        if (try? engine.start()) != nil { node.play() }
    }

    /// `pcm` is interleaved Int16 stereo.
    func play(_ pcm: [UInt8]) {
        let frames = pcm.count / 4
        guard frames > 0 else { return }
        lock.lock()
        let accept = !stopped && queuedFrames + frames <= Self.maxQueuedFrames
        if accept { queuedFrames += frames }
        lock.unlock()
        guard accept,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData
        else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            let offset = frame * 4
            let left = Int16(bitPattern: UInt16(pcm[offset]) | UInt16(pcm[offset + 1]) << 8)
            let right = Int16(bitPattern: UInt16(pcm[offset + 2]) | UInt16(pcm[offset + 3]) << 8)
            channels[0][frame] = Float(left) / 32768
            channels[1][frame] = Float(right) / 32768
        }
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            lock.lock()
            queuedFrames -= frames
            lock.unlock()
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        node.stop()
        engine.stop()
    }
}
