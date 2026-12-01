import Foundation
import Observation

@MainActor
@Observable
final class DeviceMonitor {
    private(set) var devices: [AndroidDevice] = []
    /// Why adb cannot list devices (bad path, adb failed to start); nil when it works.
    private(set) var errorMessage: String?

    @ObservationIgnored private var adb: Adb
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var tracker: Process?
    @ObservationIgnored private var versionTasks: [String: Task<Void, Never>] = [:]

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
        for task in versionTasks.values { task.cancel() }
        versionTasks = [:]
    }

    private func track(adb: Adb) async {
        let process = adb.process(["track-devices", "-l"])
        let pipe = process.standardOutput as! Pipe
        do { try process.run() } catch {
            errorMessage = "Cannot run adb at \(adb.path): \(error.localizedDescription)"
            return
        }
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
            errorMessage = nil
            apply(Self.parse(snapshot))
            fillVersions(adb: adb)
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

    /// Reads each device's Android version in its own task so a stuck phone never blocks the list.
    private func fillVersions(adb: Adb) {
        for device in devices where device.state == .device && device.androidVersion == nil {
            guard versionTasks[device.id] == nil else { continue }
            let id = device.id
            versionTasks[id] = Task { [weak self] in
                let version = await Self.fetchVersion(adb: adb, serial: id)
                self?.setVersion(version, for: id)
            }
        }
    }

    private func setVersion(_ version: String?, for id: String) {
        versionTasks[id] = nil
        guard let version, let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].androidVersion = version
    }

    private nonisolated static func fetchVersion(adb: Adb, serial: String) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let text = try? await adb.runText(
                    ["-s", serial, "shell", "getprop", "ro.build.version.release"])
                let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed?.isEmpty == false ? trimmed : nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
