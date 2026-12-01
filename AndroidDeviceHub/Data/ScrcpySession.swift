import AppKit
import AVFoundation
import Darwin
import Foundation
import Observation

/// Thread-safe tail of the server's output, for error messages.
private final class LogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > 4096 { data = data.suffix(4096) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Blocking TCP client for the forwarded scrcpy socket.
final class SocketReader: @unchecked Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func connect(port: UInt16) -> SocketReader? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Small control messages must not wait for Nagle's algorithm.
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { Darwin.close(fd); return nil }
        return SocketReader(fd: fd)
    }

    func readExactly(_ count: Int) -> [UInt8]? {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let received = buffer.withUnsafeMutableBytes {
                recv(fd, $0.baseAddress! + offset, count - offset, 0)
            }
            if received <= 0 { return nil }
            offset += received
        }
        return buffer
    }

    func write(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let sent = bytes.withUnsafeBytes {
                send(fd, $0.baseAddress! + offset, bytes.count - offset, 0)
            }
            if sent <= 0 { return }
            offset += sent
        }
    }

    /// Receive timeout in seconds; 0 disables it.
    func setReceiveTimeout(_ seconds: Int) {
        var value = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Unblocks a pending `readExactly`.
    func shutdown() { Darwin.shutdown(fd, SHUT_RDWR) }

    func close() { Darwin.close(fd) }
}

/// Lets the main actor cancel the reader thread and unblock whichever socket it waits on.
private final class StreamControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var socket: SocketReader?
    private var controlSocket: SocketReader?
    private var audioSocket: SocketReader?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Returns false when already cancelled (the socket is shut down).
    func setSocket(_ socket: SocketReader) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.socket = socket
        if cancelled { socket.shutdown() }
        return !cancelled
    }

    func setAudioSocket(_ socket: SocketReader) {
        lock.lock()
        audioSocket = socket
        if cancelled { socket.shutdown() }
        lock.unlock()
    }

    func setControlSocket(_ socket: SocketReader) {
        lock.lock()
        controlSocket = socket
        if cancelled { socket.shutdown() }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        socket?.shutdown()
        controlSocket?.shutdown()
        audioSocket?.shutdown()
        lock.unlock()
    }
}

/// `AVSampleBufferVideoRenderer.enqueue` is thread-safe, so frames skip the main thread.
private struct RendererBox: @unchecked Sendable {
    let renderer: AVSampleBufferVideoRenderer
}

/// Encoder limits; 0 leaves the server default.
struct StreamOptions: Equatable, Sendable {
    var maxSize = 0
    var bitRateMbps = 8
    var maxFPS = 0
    /// Forward the phone's audio (Android 11+) to the Mac; off by default.
    var audio = false
}

enum ScrcpyError: LocalizedError {
    case tunnel(String)
    case connectTimeout(String)
    case streamEnded(String)

    var errorDescription: String? {
        switch self {
        case .tunnel(let message): "Could not open the adb tunnel: \(message)"
        case .connectTimeout(let log): "scrcpy-server did not start." + (log.isEmpty ? "" : "\n\(log)")
        case .streamEnded(let log): "The stream ended." + (log.isEmpty ? "" : "\n\(log)")
        }
    }
}

@MainActor
@Observable
final class ScrcpySession {
    enum Status: Equatable {
        case idle
        case starting
        case running
        case failed(String)
    }

    private static let remoteJar = "/data/local/tmp/scrcpy-server.jar"
    private static let serverVersion = "4.1"

    let serial: String
    private(set) var status: Status = .idle
    private(set) var videoSize: CGSize = .zero
    /// Multiplier on the fit-to-window size; 1 = fit.
    var zoom = 1.0
    /// IME composition in progress (e.g. Telex), shown because the phone only gets the result.
    var markedText = ""
    private(set) var isRecording = false
    private(set) var isScreenOff = false
    private(set) var stayAwake = false
    private(set) var showTouches = false
    @ObservationIgnored let displayLayer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private let recorderHolder = RecorderHolder()
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var audioPlayer: AudioPlayer?
    @ObservationIgnored private var clipboardSequence: UInt64 = 0
    @ObservationIgnored private var pinch: (center: CGPoint, base: Double, last: (CGPoint, CGPoint))?
    /// Device settings as found before the app changed them, restored on stop.
    @ObservationIgnored private var originalStayAwake: String?
    @ObservationIgnored private var originalShowTouches: String?
    @ObservationIgnored private let options: StreamOptions

    @ObservationIgnored private let adb: Adb
    @ObservationIgnored private let serverPath: String
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var serverProcess: Process?
    @ObservationIgnored let sender = ControlSender()
    @ObservationIgnored private var control: StreamControl?
    @ObservationIgnored private var forwardPort: UInt16?
    @ObservationIgnored private var log = LogBuffer()

    init(serial: String, adb: Adb, serverPath: String, options: StreamOptions = StreamOptions()) {
        self.serial = serial
        self.adb = adb
        self.serverPath = serverPath
        self.options = options
    }

    func start() async {
        switch status {
        case .starting, .running: return
        case .idle, .failed: break
        }
        generation += 1
        let generation = generation
        status = .starting
        videoSize = .zero
        log = LogBuffer()
        do {
            let scid = String(format: "%08x", UInt32.random(in: 0...0x7FFF_FFFF))
            _ = try await adb.run(["-s", serial, "push", serverPath, Self.remoteJar])
            guard generation == self.generation else { return }
            // `tcp:0` lets adb pick a free port and print it, with no bind/close race.
            let forwarded = try await adb.runText(
                ["-s", serial, "forward", "tcp:0", "localabstract:scrcpy_\(scid)"])
            guard let port = UInt16(forwarded.trimmingCharacters(in: .whitespacesAndNewlines))
            else { throw ScrcpyError.tunnel(forwarded) }
            guard generation == self.generation else {
                removeForward(port: port)
                return
            }
            forwardPort = port

            var serverArgs = [
                "-s", serial, "shell",
                "CLASSPATH=\(Self.remoteJar)", "app_process", "/", "com.genymobile.scrcpy.Server",
                Self.serverVersion, "scid=\(scid)", "tunnel_forward=true", "video=true",
                "audio=\(options.audio)", "control=true", "video_codec=h264", "send_frame_meta=true",
                "cleanup=false",
            ]
            if options.audio { serverArgs.append("audio_codec=raw") }
            if options.maxSize > 0 { serverArgs.append("max_size=\(options.maxSize)") }
            if options.bitRateMbps > 0 {
                serverArgs.append("video_bit_rate=\(options.bitRateMbps * 1_000_000)")
            }
            if options.maxFPS > 0 { serverArgs.append("max_fps=\(options.maxFPS)") }
            let server = adb.process(serverArgs)
            let output = Pipe()
            server.standardOutput = output
            server.standardError = output
            let log = log
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil } else { log.append(chunk) }
            }
            try server.run()
            serverProcess = server

            let control = StreamControl()
            self.control = control
            let sender = sender
            let renderer = RendererBox(renderer: displayLayer.sampleBufferRenderer)
            let recorderHolder = recorderHolder
            let audio = options.audio ? AudioPlayer() : nil
            audioPlayer = audio
            Thread.detachNewThread { [weak self] in
                Self.stream(
                    port: port, control: control, sender: sender, log: log,
                    renderer: renderer, recorder: recorderHolder, audio: audio,
                    onClipboard: { text in
                        DispatchQueue.main.async {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                    },
                    onSize: { width, height in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                self?.setSize(width: width, height: height, generation: generation)
                            }
                        }
                    },
                    onFinish: { error in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                self?.finish(generation: generation, error: error)
                            }
                        }
                    })
            }
        } catch {
            guard generation == self.generation else { return }
            fail(error.localizedDescription)
        }
    }

    // MARK: - Input

    /// True when the phone accepts input from this app right now.
    var canControl: Bool { status == .running && sender.isConnected }

    /// `point` is normalized (0...1) inside the displayed video, origin top-left.
    func sendTouch(_ action: TouchAction, at point: CGPoint) {
        guard canControl, let (x, y, w, h) = devicePoint(point) else { return }
        sender.send(ControlMessage.touch(action, x: x, y: y, width: w, height: h))
    }

    func sendScroll(at point: CGPoint, horizontal: Double, vertical: Double) {
        guard canControl, let (x, y, w, h) = devicePoint(point) else { return }
        sender.send(ControlMessage.scroll(
            x: x, y: y, width: w, height: h, horizontal: horizontal, vertical: vertical))
    }

    func sendKey(_ keycode: UInt32) {
        guard sender.isConnected else { return }
        sender.send(ControlMessage.keycode(action: .down, keycode: keycode))
        sender.send(ControlMessage.keycode(action: .up, keycode: keycode))
    }

    /// ASCII is injected as key events; anything else (e.g. Vietnamese) goes through the
    /// device clipboard, because scrcpy cannot inject non-ASCII characters.
    func sendText(_ text: String) {
        guard canControl, !text.isEmpty else { return }
        let isPlainASCII = text.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 127 }
        if isPlainASCII, let message = ControlMessage.text(text) {
            sender.send(message)
        } else {
            sendClipboard(text, paste: true)
        }
    }

    func sendClipboard(_ text: String, paste: Bool) {
        guard canControl else { return }
        clipboardSequence += 1
        sender.send(ControlMessage.setClipboard(sequence: clipboardSequence, text: text, paste: paste))
    }

    /// Cmd+V: puts the Mac clipboard on the phone and pastes it.
    func pasteFromMac() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        sendClipboard(text, paste: true)
    }

    /// Cmd+C / Cmd+X: the phone copies (or cuts) and its clipboard lands on the Mac.
    func copyToMac(cut: Bool) {
        guard canControl else { return }
        sender.send(ControlMessage.getClipboard(copyKey: cut ? 2 : 1))
    }

    func expandNotifications() { sendRaw(ControlMessage.expandNotificationPanel) }
    func expandQuickSettings() { sendRaw(ControlMessage.expandSettingsPanel) }
    func collapsePanels() { sendRaw(ControlMessage.collapsePanels) }
    func rotateDevice() { sendRaw(ControlMessage.rotateDevice) }

    private func sendRaw(_ bytes: [UInt8]) {
        guard canControl else { return }
        sender.send(bytes)
    }

    func setScreenOff(_ off: Bool) {
        guard canControl else { return }
        sender.send(ControlMessage.setDisplayPower(on: !off))
        isScreenOff = off
    }

    // MARK: Pinch (two virtual fingers mirrored around the cursor)

    /// `total` is the accumulated trackpad magnification since the gesture began.
    func pinch(_ phase: NSEvent.Phase, at point: CGPoint, total: Double) {
        guard canControl, videoSize.width >= 1 else { return }
        switch phase {
        case .began:
            let center = CGPoint(
                x: max(0.15, min(0.85, point.x)), y: max(0.15, min(0.85, point.y)))
            let base = 0.06
            let fingers = pinchFingers(center: center, distance: base)
            pinch = (center, base, fingers)
            sendPinch(.down, fingers)
        case .changed:
            guard let current = pinch else { return }
            let limit = min(current.center.x, 1 - current.center.x) - 0.01
            let distance = max(0.01, min(limit, current.base * max(0.1, 1 + total * 2)))
            let fingers = pinchFingers(center: current.center, distance: distance)
            pinch?.last = fingers
            sendPinch(.move, fingers)
        case .ended, .cancelled:
            guard let current = pinch else { return }
            sendPinch(.up, current.last)
            pinch = nil
        default:
            break
        }
    }

    private func pinchFingers(center: CGPoint, distance: Double) -> (CGPoint, CGPoint) {
        (CGPoint(x: center.x - distance, y: center.y), CGPoint(x: center.x + distance, y: center.y))
    }

    private func sendPinch(_ action: TouchAction, _ fingers: (CGPoint, CGPoint)) {
        for (pointer, point) in [(Pointer.finger, fingers.0), (.virtualFinger, fingers.1)] {
            guard let (x, y, w, h) = devicePoint(point) else { continue }
            sender.send(ControlMessage.touch(action, pointer: pointer, x: x, y: y, width: w, height: h))
        }
    }

    // MARK: Recording

    func startRecording(to url: URL) throws {
        guard status == .running, !isRecording else { return }
        let recorder = try Recorder(url: url)
        self.recorder = recorder
        recorderHolder.recorder = recorder
        isRecording = true
        // Recording starts at a key frame; ask for one now instead of waiting up to 10 s.
        if sender.isConnected { sender.send(ControlMessage.resetVideo) }
    }

    /// Returns an error message if the file could not be finalized.
    func stopRecording() async -> String? {
        guard let recorder else { return nil }
        recorderHolder.recorder = nil
        self.recorder = nil
        isRecording = false
        return await recorder.finish()
    }

    // MARK: Device options (adb settings)

    func setStayAwake(_ on: Bool) {
        stayAwake = on
        Task { _ = try? await adb.run(["-s", serial, "shell", "settings", "put", "global", "stay_on_while_plugged_in", on ? "3" : "0"]) }
    }

    func setShowTouches(_ on: Bool) {
        showTouches = on
        Task { _ = try? await adb.run(["-s", serial, "shell", "settings", "put", "system", "show_touches", on ? "1" : "0"]) }
    }

    private func refreshDeviceOptions() async {
        let awake = try? await adb.runText(
            ["-s", serial, "shell", "settings", "get", "global", "stay_on_while_plugged_in"])
        let touches = try? await adb.runText(
            ["-s", serial, "shell", "settings", "get", "system", "show_touches"])
        let awakeValue = awake?.trimmingCharacters(in: .whitespacesAndNewlines)
        let touchesValue = touches?.trimmingCharacters(in: .whitespacesAndNewlines)
        if originalStayAwake == nil { originalStayAwake = awakeValue }
        if originalShowTouches == nil { originalShowTouches = touchesValue }
        stayAwake = (Int(awakeValue ?? "0") ?? 0) != 0
        showTouches = touchesValue == "1"
    }

    /// Puts back what the app changed; the phone should not stay awake or draw touches after.
    private func restoreDeviceOptions(synchronously: Bool) {
        let restores: [[String]] = [
            originalStayAwake.map { ["-s", serial, "shell", "settings", "put", "global", "stay_on_while_plugged_in", $0] },
            originalShowTouches.map { ["-s", serial, "shell", "settings", "put", "system", "show_touches", $0] },
        ].compactMap { $0 }
        originalStayAwake = nil
        originalShowTouches = nil
        stayAwake = false
        showTouches = false
        for args in restores where args.last != "null" {
            if synchronously {
                adb.runBlocking(args)
            } else {
                let adb = adb
                Task.detached { _ = try? await adb.run(args) }
            }
        }
    }

    private func devicePoint(_ point: CGPoint) -> (Int32, Int32, UInt16, UInt16)? {
        guard videoSize.width >= 1, videoSize.height >= 1 else { return nil }
        let width = UInt16(min(videoSize.width, 65535))
        let height = UInt16(min(videoSize.height, 65535))
        let x = Int32(max(0, min(1, point.x)) * Double(width - 1))
        let y = Int32(max(0, min(1, point.y)) * Double(height - 1))
        return (x, y, width, height)
    }

    /// `synchronously` is for app termination, where detached cleanup would never run.
    func stop(synchronously: Bool = false) {
        generation += 1
        if isScreenOff { sender.sendNow(ControlMessage.setDisplayPower(on: true)) }
        isScreenOff = false
        markedText = ""
        if status == .running { restoreDeviceOptions(synchronously: synchronously) }
        if let recorder {
            recorderHolder.recorder = nil
            self.recorder = nil
            isRecording = false
            Task.detached { _ = await recorder.finish() }
        }
        teardown(synchronously: synchronously)
        status = .idle
        videoSize = .zero
    }

    // MARK: - Streaming (dedicated thread)

    private nonisolated static func stream(
        port: UInt16, control: StreamControl, sender: ControlSender, log: LogBuffer,
        renderer: RendererBox, recorder: RecorderHolder, audio: AudioPlayer?,
        onClipboard: @escaping @Sendable (String) -> Void,
        onSize: @escaping @Sendable (UInt32, UInt32) -> Void,
        onFinish: @escaping @Sendable (ScrcpyError) -> Void
    ) {
        var connected: SocketReader?
        for _ in 0..<80 where !control.isCancelled {
            if let candidate = SocketReader.connect(port: port) {
                guard control.setSocket(candidate) else {
                    candidate.close()
                    return
                }
                candidate.setReceiveTimeout(10)
                if candidate.readExactly(1) != nil {
                    connected = candidate
                    break
                }
                candidate.close()
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let socket = connected else {
            if !control.isCancelled { onFinish(.connectTimeout(log.text)) }
            return
        }
        defer { socket.close() }

        // Audio socket comes right after video (the server accepts video, audio, then control).
        if let audio, let audioSocket = SocketReader.connect(port: port) {
            control.setAudioSocket(audioSocket)
            Thread.detachNewThread {
                Self.readAudio(from: audioSocket, into: audio)
                audioSocket.close()
            }
        }

        // Control connection: control (the server accepts video first, then control).
        if let controlSocket = SocketReader.connect(port: port) {
            control.setControlSocket(controlSocket)
            sender.attach(controlSocket)
            Thread.detachNewThread {
                Self.readDeviceMessages(from: controlSocket, onClipboard: onClipboard)
                controlSocket.close()
            }
        }
        defer { sender.attach(nil) }

        // 64-byte device name, then 4-byte codec id (scrcpy 4.1 has no size in the codec meta).
        guard socket.readExactly(64) != nil, socket.readExactly(4) != nil else {
            if !control.isCancelled { onFinish(.streamEnded(log.text)) }
            return
        }

        var packetizer = H264Packetizer()
        var sawSession = false
        while let header = socket.readExactly(12) {
            if header[0] & 0x80 != 0 {
                // Session packet: new video size (sent at start and on rotation).
                onSize(Self.be32(header, 4), Self.be32(header, 8))
                if !sawSession {
                    sawSession = true
                    socket.setReceiveTimeout(0)  // a static screen sends nothing for a long time
                }
                continue
            }
            let isConfig = header[0] & 0x40 != 0
            let isKey = header[0] & 0x20 != 0
            var pts: Int64 = 0
            for index in 0..<8 { pts = pts << 8 | Int64(header[index]) }
            pts &= 0x1FFF_FFFF_FFFF_FFFF
            guard let payload = socket.readExactly(Int(Self.be32(header, 8))) else { break }
            if isConfig {
                packetizer.setConfig(annexB: payload)
            } else if let sample = packetizer.makeSampleBuffer(
                annexB: payload, pts: pts, isKey: isKey) {
                guard !control.isCancelled else { break }
                // Never drop P-frames: a gap would corrupt the picture until the next key
                // frame, and scrcpy's default key-frame interval is 10 s.
                if renderer.renderer.status == .failed { renderer.renderer.flush() }
                renderer.renderer.enqueue(sample)
                recorder.recorder?.append(sample, isKey: isKey)
            }
        }
        if !control.isCancelled { onFinish(.streamEnded(log.text)) }
    }

    /// Audio packets: u32 codec id, then 12-byte headers (flags + pts, size) and PCM payloads.
    private nonisolated static func readAudio(from socket: SocketReader, into player: AudioPlayer) {
        // Codec id 0 = audio disabled, 1 = capture error (e.g. Android older than 11).
        guard let id = socket.readExactly(4), be32(id, 0) == AudioPlayer.rawCodecID else { return }
        while let header = socket.readExactly(12) {
            guard let payload = socket.readExactly(Int(be32(header, 8))) else { return }
            if header[0] & 0x40 == 0 { player.play(payload) }
        }
    }

    /// Reads device -> client messages; the device clipboard is forwarded, the rest is discarded.
    private nonisolated static func readDeviceMessages(
        from socket: SocketReader, onClipboard: @Sendable (String) -> Void
    ) {
        while let type = socket.readExactly(1) {
            switch type[0] {
            case 0:  // clipboard: u32 length + UTF-8
                guard let head = socket.readExactly(4) else { return }
                let length = Int(be32(head, 0))
                guard length <= 4_000_000, let body = socket.readExactly(length) else { return }
                onClipboard(String(decoding: body, as: UTF8.self))
            case 1:  // clipboard ack: u64 sequence
                guard socket.readExactly(8) != nil else { return }
            case 2:  // uhid output: u16 id, u16 size, data
                guard let head = socket.readExactly(4),
                      socket.readExactly(Int(head[2]) << 8 | Int(head[3])) != nil
                else { return }
            default:
                return
            }
        }
    }

    private nonisolated static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    // MARK: - Main-actor callbacks

    fileprivate func setSize(width: UInt32, height: UInt32, generation: Int) {
        guard generation == self.generation else { return }
        videoSize = CGSize(width: Int(width), height: Int(height))
        if status != .running {
            status = .running
            Task { await refreshDeviceOptions() }
        }
    }

    fileprivate func finish(generation: Int, error: ScrcpyError) {
        guard generation == self.generation else { return }
        fail(error.localizedDescription)
    }

    private func fail(_ message: String) {
        teardown()
        status = .failed(message)
    }

    private func teardown(synchronously: Bool = false) {
        serverProcess?.terminate()
        serverProcess = nil
        control?.cancel()
        control = nil
        audioPlayer?.stop()
        audioPlayer = nil
        if let port = forwardPort {
            if synchronously {
                adb.runBlocking(["-s", serial, "forward", "--remove", "tcp:\(port)"])
            } else {
                removeForward(port: port)
            }
        }
        forwardPort = nil
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    private func removeForward(port: UInt16) {
        let adb = adb
        let serial = serial
        Task.detached {
            _ = try? await adb.run(["-s", serial, "forward", "--remove", "tcp:\(port)"])
        }
    }
}
