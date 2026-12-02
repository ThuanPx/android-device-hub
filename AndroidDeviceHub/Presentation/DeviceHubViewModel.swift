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

struct PendingClear: Identifiable {
    let device: AndroidDevice
    let package: String
    var id: String { "\(device.id)/\(package)" }
}

@MainActor
@Observable
final class DeviceHubViewModel {
    /// App whose data the user is about to wipe; set while the confirmation dialog is open.
    var pendingClear: PendingClear?
    private(set) var installStatus: [AndroidDevice.ID: InstallStatus] = [:]

    var selection: AndroidDevice.ID?
    /// Show every ready device in a grid instead of the selected one.
    var isMultiScreen = false {
        didSet { if isMultiScreen && !oldValue { seedMultiSelection() } }
    }
    /// Devices checked in the sidebar for the grid.
    var multiSelection: Set<AndroidDevice.ID> = []
    var searchText = ""
    var errorMessage: String?
    /// Result of a Wi-Fi switch or disconnect, shown in an alert.
    var notice: String?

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

    /// Devices the grid shows: checked and ready.
    var multiDevices: [AndroidDevice] {
        devices.filter { $0.state == .device && multiSelection.contains($0.id) }
    }

    func setChecked(_ checked: Bool, for device: AndroidDevice) {
        if checked { multiSelection.insert(device.id) } else { multiSelection.remove(device.id) }
    }

    func checkAll(_ checked: Bool) {
        multiSelection = checked ? Set(devices.filter { $0.state == .device }.map(\.id)) : []
    }

    /// First time in the mode: start from what the user is already looking at.
    private func seedMultiSelection() {
        guard multiSelection.isEmpty else { return }
        let streaming = devices.filter { sessions[$0.id]?.status == .running }.map(\.id)
        multiSelection = Set(streaming)
        if let selection, devices.contains(where: { $0.id == selection && $0.state == .device }) {
            multiSelection.insert(selection)
        }
    }

    func session(for device: AndroidDevice) -> ScrcpySession {
        if let existing = sessions[device.id] { return existing }
        let session = ScrcpySession(
            serial: device.id, adb: Adb(path: AppSettings.adbPath),
            serverPath: AppSettings.serverPath, options: AppSettings.streamOptions)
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

    /// Dropped `.apk` files are installed (several together = split APKs); every other file or
    /// folder is pushed to /sdcard/Download, like scrcpy.
    func handleDrop(_ urls: [URL], on device: AndroidDevice) async {
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        let others = urls.filter { $0.pathExtension.lowercased() != "apk" }
        let adb = Adb(path: AppSettings.adbPath)
        var done: [String] = []
        do {
            if !apks.isEmpty {
                let name = apks.count == 1 ? apks[0].lastPathComponent : "\(apks.count) APKs"
                installStatus[device.id] = .installing(name)
                var args = ["-s", device.id, apks.count == 1 ? "install" : "install-multiple", "-r"]
                args += apks.map(\.path)
                _ = try await adb.run(args)
                done.append("Installed \(name)")
            }
            if !others.isEmpty {
                let name = others.count == 1 ? others[0].lastPathComponent : "\(others.count) files"
                installStatus[device.id] = .installing("\(name) → Download")
                for url in others {
                    _ = try await adb.run(["-s", device.id, "push", url.path, "/sdcard/Download/"])
                }
                done.append("Pushed \(name) to Download")
            }
        } catch {
            installStatus[device.id] = .failed(error.localizedDescription)
            return
        }
        let message = done.joined(separator: ", ")
        installStatus[device.id] = .installed(message)
        try? await Task.sleep(for: .seconds(4))
        if installStatus[device.id] == .installed(message) { installStatus[device.id] = nil }
    }

    func dismissInstallStatus(for device: AndroidDevice) {
        installStatus[device.id] = nil
    }

    func toggleRecording(for device: AndroidDevice) async {
        let session = session(for: device)
        if session.isRecording {
            if let message = await session.stopRecording() { errorMessage = message }
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "\(device.model)-\(formatter.string(from: .now)).mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try session.startRecording(to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Wi-Fi

    private var adb: Adb { Adb(path: AppSettings.adbPath) }

    private func adbMessage(_ args: [String]) async -> String {
        do {
            let text = try await adb.runText(args).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "Done." : text
        } catch {
            return error.localizedDescription
        }
    }

    func wifiConnect(address: String) async -> String {
        await adbMessage(["connect", address.trimmingCharacters(in: .whitespaces)])
    }

    func wifiPair(address: String, code: String) async -> String {
        await adbMessage([
            "pair", address.trimmingCharacters(in: .whitespaces),
            code.trimmingCharacters(in: .whitespaces),
        ])
    }

    /// `adb tcpip` + `adb connect` for a phone attached over USB.
    func switchToWifi(_ device: AndroidDevice) async {
        do {
            let route = try await adb.runText([
                "-s", device.id, "shell", "ip", "-f", "inet", "addr", "show", "wlan0",
            ])
            guard let range = route.range(of: #"inet (\d+\.\d+\.\d+\.\d+)"#, options: .regularExpression)
            else {
                notice = "\(device.model) has no Wi-Fi address. Connect it to Wi-Fi first."
                return
            }
            let ip = route[range].dropFirst(5)
            _ = try await adb.run(["-s", device.id, "tcpip", "5555"])
            try? await Task.sleep(for: .seconds(1.5))
            notice = await adbMessage(["connect", "\(ip):5555"])
        } catch {
            notice = error.localizedDescription
        }
    }

    func disconnect(_ device: AndroidDevice) async {
        sessions[device.id]?.stop()
        notice = await adbMessage(["disconnect", device.id])
    }

    // MARK: Clear app data

    /// Package of the window that has focus on the phone, or nil (lock screen, no focus).
    private func foregroundPackage(of device: AndroidDevice) async -> String? {
        guard let text = try? await adb.runText(["-s", device.id, "shell", "dumpsys", "window"])
        else { return nil }
        // Multi-display phones print one mCurrentFocus line per display; take the one naming a window.
        guard let range = text.range(
            of: #"mCurrentFocus=Window\{[0-9a-f]+ u\d+ ([A-Za-z0-9_.]+)/"#, options: .regularExpression)
        else { return nil }
        let match = String(text[range])
        return match.split(separator: " ").last?.split(separator: "/").first.map(String.init)
    }

    func requestClearData(for device: AndroidDevice) async {
        guard let package = await foregroundPackage(of: device) else {
            errorMessage = "No app is in the foreground on \(device.model)."
            return
        }
        pendingClear = PendingClear(device: device, package: package)
    }

    func confirmClearData() async {
        guard let pending = pendingClear else { return }
        pendingClear = nil
        do {
            let result = try await adb.runText(
                ["-s", pending.device.id, "shell", "pm", "clear", pending.package])
            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
            notice = text == "Success"
                ? "Cleared data of \(pending.package)."
                : "Could not clear \(pending.package): \(text)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopAll() {
        monitor.stop()
        for session in sessions.values { session.stop(synchronously: true) }
    }
}
