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
        lock.unlock()
    }
}

private struct UncheckedSample: @unchecked Sendable {
    let buffer: CMSampleBuffer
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
    @ObservationIgnored let displayLayer = AVSampleBufferDisplayLayer()

    @ObservationIgnored private let adb: Adb
    @ObservationIgnored private let serverPath: String
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var serverProcess: Process?
    /// Whether mouse and keyboard input reaches the phone.
    var controlEnabled = true
    @ObservationIgnored let sender = ControlSender()
    @ObservationIgnored private var control: StreamControl?
    /// After a dropped frame, later P-frames would decode wrongly until the next key frame.
    @ObservationIgnored private var waitingForKey = true
    @ObservationIgnored private var forwardPort: UInt16?
    @ObservationIgnored private var log = LogBuffer()

    init(serial: String, adb: Adb, serverPath: String) {
        self.serial = serial
        self.adb = adb
        self.serverPath = serverPath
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
        waitingForKey = true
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

            let server = adb.process([
                "-s", serial, "shell",
                "CLASSPATH=\(Self.remoteJar)", "app_process", "/", "com.genymobile.scrcpy.Server",
                Self.serverVersion, "scid=\(scid)", "tunnel_forward=true", "video=true",
                "audio=false", "control=true", "video_codec=h264", "send_frame_meta=true",
                "cleanup=false",
            ])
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
            Thread.detachNewThread { [weak self] in
                Self.stream(
                    port: port, control: control, sender: sender, log: log,
                    onSize: { width, height in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                self?.setSize(width: width, height: height, generation: generation)
                            }
                        }
                    },
                    onSample: { sample, isKey in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                self?.enqueue(sample, isKey: isKey, generation: generation)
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
    var canControl: Bool { controlEnabled && status == .running && sender.isConnected }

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

    func sendText(_ text: String) {
        guard canControl, let message = ControlMessage.text(text) else { return }
        sender.send(message)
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
        teardown(synchronously: synchronously)
        status = .idle
        videoSize = .zero
    }

    // MARK: - Streaming (dedicated thread)

    private nonisolated static func stream(
        port: UInt16, control: StreamControl, sender: ControlSender, log: LogBuffer,
        onSize: @escaping @Sendable (UInt32, UInt32) -> Void,
        onSample: @escaping @Sendable (UncheckedSample, Bool) -> Void,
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

        // Second connection: control (the server accepts video first, then control).
        if let controlSocket = SocketReader.connect(port: port) {
            control.setControlSocket(controlSocket)
            sender.attach(controlSocket)
            Thread.detachNewThread {
                // Drain device messages (clipboard, acks) so the server never blocks on us.
                while controlSocket.readExactly(1) != nil {}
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
                onSample(UncheckedSample(buffer: sample), isKey)
            }
        }
        if !control.isCancelled { onFinish(.streamEnded(log.text)) }
    }

    private nonisolated static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    // MARK: - Main-actor callbacks

    fileprivate func setSize(width: UInt32, height: UInt32, generation: Int) {
        guard generation == self.generation else { return }
        videoSize = CGSize(width: Int(width), height: Int(height))
        status = .running
    }

    fileprivate func enqueue(_ sample: UncheckedSample, isKey: Bool, generation: Int) {
        guard generation == self.generation else { return }
        let renderer = displayLayer.sampleBufferRenderer
        if isKey {
            waitingForKey = false
        } else if waitingForKey {
            return
        }
        if renderer.status == .failed { renderer.flush() }
        guard renderer.isReadyForMoreMediaData || isKey else {
            waitingForKey = true
            return
        }
        renderer.enqueue(sample.buffer)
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
