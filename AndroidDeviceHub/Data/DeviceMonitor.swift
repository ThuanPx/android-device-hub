import Foundation
import Observation

@MainActor
@Observable
final class DeviceMonitor {
    private(set) var devices: [AndroidDevice] = []

    @ObservationIgnored private var adb: Adb
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var tracker: Process?

    init(adb: Adb) {
        self.adb = adb
    }

    func updateAdb(_ adb: Adb) {
        guard adb.path != self.adb.path else { return }
        self.adb = adb
        if task != nil {
            stop()
            start()
        }
    }

    func start() {
        guard task == nil else { return }
        let adb = adb
        task = Task { [weak self] in
            while !Task.isCancelled {
                _ = try? await adb.run(["start-server"])
                if Task.isCancelled { break }
                await self?.track(adb: adb)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        tracker?.terminate()
        tracker = nil
    }

    private func track(adb: Adb) async {
        let process = adb.process(["track-devices", "-l"])
        let pipe = process.standardOutput as! Pipe
        do { try process.run() } catch { return }
        if Task.isCancelled {
            process.terminate()
            return
        }
        tracker = process
        let handle = pipe.fileHandleForReading
        let stream = AsyncStream<String> { continuation in
            // Blocking reads run on a GCD thread, off the Swift concurrency pool.
            DispatchQueue.global().async {
                while let snapshot = Self.readSnapshot(from: handle) {
                    continuation.yield(snapshot)
                }
                continuation.finish()
            }
        }
        for await snapshot in stream {
            if Task.isCancelled { break }
            apply(Self.parse(snapshot))
            await fillVersions(adb: adb)
        }
        process.terminate()
        if tracker === process { tracker = nil }
    }

    /// One `track-devices` frame: 4 hex digits of length followed by the listing.
    private nonisolated static func readSnapshot(from handle: FileHandle) -> String? {
        guard let header = try? handle.read(upToCount: 4), header.count == 4,
              let length = Int(String(decoding: header, as: UTF8.self), radix: 16)
        else { return nil }
        if length == 0 { return "" }
        var body = Data()
        while body.count < length {
            guard let chunk = try? handle.read(upToCount: length - body.count), !chunk.isEmpty
            else { return nil }
            body.append(chunk)
        }
        return String(decoding: body, as: UTF8.self)
    }

    private nonisolated static func parse(_ snapshot: String) -> [AndroidDevice] {
        snapshot.split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2 else { return nil }
            let model = fields.dropFirst(2)
                .first { $0.hasPrefix("model:") }
                .map { String($0.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ") }
            return AndroidDevice(
                id: fields[0],
                model: model ?? fields[0],
                state: .init(adbValue: fields[1]),
                androidVersion: nil)
        }
    }

    private func apply(_ parsed: [AndroidDevice]) {
        let known = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        devices = parsed.map { device in
            var device = device
            device.androidVersion = known[device.id]?.androidVersion
            return device
        }
    }

    private func fillVersions(adb: Adb) async {
        for device in devices where device.state == .device && device.androidVersion == nil {
            let version = try? await adb.runText(
                ["-s", device.id, "shell", "getprop", "ro.build.version.release"])
            let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let trimmed, !trimmed.isEmpty,
                  let index = devices.firstIndex(where: { $0.id == device.id })
            else { continue }
            devices[index].androidVersion = trimmed
        }
    }
}
