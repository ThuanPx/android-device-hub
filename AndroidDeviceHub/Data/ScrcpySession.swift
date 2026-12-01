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
private final class SocketReader: @unchecked Sendable {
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

    /// Unblocks a pending `readExactly`.
    func shutdown() { Darwin.shutdown(fd, SHUT_RDWR) }

    func close() { Darwin.close(fd) }
}

private struct UncheckedSample: @unchecked Sendable {
    let buffer: CMSampleBuffer
}

enum ScrcpyError: LocalizedError {
    case noFreePort
    case connectTimeout(String)
    case streamEnded(String)

    var errorDescription: String? {
        switch self {
        case .noFreePort: "No free local port for the adb tunnel."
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
    @ObservationIgnored let displayLayer = AVSampleBufferDisplayLayer()

    @ObservationIgnored private let adb: Adb
    @ObservationIgnored private let serverPath: String
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var serverProcess: Process?
    @ObservationIgnored private var connection: SocketReader?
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
        log = LogBuffer()
        do {
            let port = try Self.freePort()
            let scid = String(format: "%08x", UInt32.random(in: 0...0x7FFF_FFFF))
            _ = try await adb.run(["-s", serial, "push", serverPath, Self.remoteJar])
            guard generation == self.generation else { return }
            _ = try await adb.run(
                ["-s", serial, "forward", "tcp:\(port)", "localabstract:scrcpy_\(scid)"])
            guard generation == self.generation else {
                removeForward(port: port)
                return
            }
            forwardPort = port

            let server = adb.process([
                "-s", serial, "shell",
                "CLASSPATH=\(Self.remoteJar)", "app_process", "/", "com.genymobile.scrcpy.Server",
                Self.serverVersion, "scid=\(scid)", "tunnel_forward=true", "video=true",
                "audio=false", "control=false", "video_codec=h264", "send_frame_meta=true",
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

            Task.detached { [weak self] in
                await self?.stream(port: port, generation: generation, log: log)
            }
        } catch {
            guard generation == self.generation else { return }
            fail(error.localizedDescription)
        }
    }

    func stop() {
        generation += 1
        teardown()
        status = .idle
        videoSize = .zero
    }

    // MARK: - Streaming (off the main actor)

    private nonisolated func stream(port: UInt16, generation: Int, log: LogBuffer) async {
        var socket: SocketReader?
        for _ in 0..<80 {
            if let candidate = SocketReader.connect(port: port) {
                if candidate.readExactly(1) != nil {
                    socket = candidate
                    break
                }
                candidate.close()
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let socket else {
            await finish(generation: generation, error: .connectTimeout(log.text))
            return
        }
        guard await attach(socket: socket, generation: generation) else {
            socket.close()
            return
        }
        defer { socket.close() }

        // 64-byte device name, then 4-byte codec id (scrcpy 4.1 has no size in the codec meta).
        guard socket.readExactly(64) != nil, socket.readExactly(4) != nil else {
            await finish(generation: generation, error: .streamEnded(log.text))
            return
        }

        var packetizer = H264Packetizer()
        while let header = socket.readExactly(12) {
            if header[0] & 0x80 != 0 {
                // Session packet: new video size (sent at start and on rotation).
                let width = Self.be32(header, 4)
                let height = Self.be32(header, 8)
                await setSize(width: width, height: height, generation: generation)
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
                await enqueue(UncheckedSample(buffer: sample), isKey: isKey, generation: generation)
            }
        }
        await finish(generation: generation, error: .streamEnded(log.text))
    }

    private nonisolated static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    // MARK: - Main-actor callbacks

    private func attach(socket: SocketReader, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        self.connection = socket
        return true
    }

    private func setSize(width: UInt32, height: UInt32, generation: Int) {
        guard generation == self.generation else { return }
        videoSize = CGSize(width: Int(width), height: Int(height))
        status = .running
    }

    private func enqueue(_ sample: UncheckedSample, isKey: Bool, generation: Int) {
        guard generation == self.generation else { return }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        guard renderer.isReadyForMoreMediaData || isKey else { return }
        renderer.enqueue(sample.buffer)
    }

    private func finish(generation: Int, error: ScrcpyError) {
        guard generation == self.generation else { return }
        fail(error.localizedDescription)
    }

    private func fail(_ message: String) {
        teardown()
        status = .failed(message)
    }

    private func teardown() {
        serverProcess?.terminate()
        serverProcess = nil
        connection?.shutdown()
        connection = nil
        if let port = forwardPort { removeForward(port: port) }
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

    private static func freePort() throws -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ScrcpyError.noFreePort }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw ScrcpyError.noFreePort }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else { throw ScrcpyError.noFreePort }
        return UInt16(bigEndian: address.sin_port)
    }
}
