import AppKit
import Observation

enum AndroidKey: Int {
    case home = 3
    case back = 4
    case recents = 187
}

enum InstallStatus: Equatable {
    case installing(String)
    case installed(String)
    case failed(String)
}

@MainActor
@Observable
final class DeviceHubViewModel {
    private(set) var installStatus: [AndroidDevice.ID: InstallStatus] = [:]

    var selection: AndroidDevice.ID?
    var searchText = ""
    var errorMessage: String?

    let monitor: DeviceMonitor
    @ObservationIgnored private var sessions: [AndroidDevice.ID: ScrcpySession] = [:]
    @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?

    init() {
        monitor = DeviceMonitor(adb: Adb(path: AppSettings.adbPath))
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
    }

    var devices: [AndroidDevice] { monitor.devices }

    var filteredDevices: [AndroidDevice] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return devices }
        return devices.filter {
            $0.model.localizedCaseInsensitiveContains(query)
                || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedDevice: AndroidDevice? {
        devices.first { $0.id == selection }
    }

    func start() { monitor.start() }

    func session(for device: AndroidDevice) -> ScrcpySession {
        if let existing = sessions[device.id] { return existing }
        let session = ScrcpySession(
            serial: device.id, adb: Adb(path: AppSettings.adbPath),
            serverPath: AppSettings.serverPath)
        sessions[device.id] = session
        return session
    }

    /// Stops sessions whose device is gone.
    func reconcileSessions() {
        let ready = devices.filter { $0.state == .device }
        let present = Set(ready.map(\.id))
        for (id, session) in sessions where !present.contains(id) {
            session.stop()
            sessions[id] = nil
        }
        // Created here, not in a view body, so sidebar rows can observe every session.
        for device in ready { _ = session(for: device) }
    }

    func existingSession(for device: AndroidDevice) -> ScrcpySession? {
        sessions[device.id]
    }

    /// Picks up new adb / server paths from Settings.
    func settingsChanged() {
        monitor.updateAdb(Adb(path: AppSettings.adbPath))
        for (id, session) in sessions {
            switch session.status {
            case .idle, .failed: sessions[id] = nil
            case .starting, .running: break
            }
        }
    }

    func sendKey(_ key: AndroidKey, to device: AndroidDevice) async {
        if let session = sessions[device.id], session.status == .running,
           session.sender.isConnected {
            session.sendKey(UInt32(key.rawValue))
            return
        }
        do {
            _ = try await Adb(path: AppSettings.adbPath).run(
                ["-s", device.id, "shell", "input", "keyevent", String(key.rawValue)])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func screenshotData(for device: AndroidDevice) async throws -> Data {
        try await Adb(path: AppSettings.adbPath).run(
            ["-s", device.id, "exec-out", "screencap", "-p"])
    }

    func saveScreenshot(of device: AndroidDevice) async {
        do {
            let data = try await screenshotData(for: device)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue =
                "\(device.model)-\(formatter.string(from: .now)).png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Installs dropped .apk files; several files are treated as one app's split APKs.
    func installAPKs(_ urls: [URL], on device: AndroidDevice) async {
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        guard !apks.isEmpty else {
            installStatus[device.id] = .failed("Only .apk files can be installed.")
            return
        }
        let name = apks.count == 1 ? apks[0].lastPathComponent : "\(apks.count) APKs"
        installStatus[device.id] = .installing(name)
        var args = ["-s", device.id, apks.count == 1 ? "install" : "install-multiple", "-r"]
        args += apks.map(\.path)
        do {
            _ = try await Adb(path: AppSettings.adbPath).run(args)
            installStatus[device.id] = .installed(name)
            try? await Task.sleep(for: .seconds(4))
            if installStatus[device.id] == .installed(name) { installStatus[device.id] = nil }
        } catch {
            installStatus[device.id] = .failed(error.localizedDescription)
        }
    }

    func dismissInstallStatus(for device: AndroidDevice) {
        installStatus[device.id] = nil
    }

    func stopAll() {
        monitor.stop()
        for session in sessions.values { session.stop(synchronously: true) }
    }
}
