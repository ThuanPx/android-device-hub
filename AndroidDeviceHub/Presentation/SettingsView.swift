import SwiftUI

enum AppSettings {
    static let adbPathKey = "adbPath"
    static let serverPathKey = "serverPath"
    static let maxSizeKey = "maxSize"
    static let bitRateKey = "bitRateMbps"
    static let maxFPSKey = "maxFPS"
    static let audioKey = "forwardAudio"
    static let defaultAdbPath = "/opt/homebrew/bin/adb"
    static let defaultServerPath = "/opt/homebrew/share/scrcpy/scrcpy-server"

    static var adbPath: String {
        UserDefaults.standard.string(forKey: adbPathKey) ?? defaultAdbPath
    }

    static var streamOptions: StreamOptions {
        let defaults = UserDefaults.standard
        return StreamOptions(
            maxSize: defaults.integer(forKey: maxSizeKey),
            bitRateMbps: defaults.object(forKey: bitRateKey) as? Int ?? 8,
            maxFPS: defaults.integer(forKey: maxFPSKey),
            audio: defaults.bool(forKey: audioKey))
    }

    static var serverPath: String {
        UserDefaults.standard.string(forKey: serverPathKey) ?? defaultServerPath
    }
}

struct SettingsView: View {
    @AppStorage(AppSettings.adbPathKey) private var adbPath = AppSettings.defaultAdbPath
    @AppStorage(AppSettings.serverPathKey) private var serverPath = AppSettings.defaultServerPath
    @AppStorage(AppSettings.maxSizeKey) private var maxSize = 0
    @AppStorage(AppSettings.bitRateKey) private var bitRate = 8
    @AppStorage(AppSettings.maxFPSKey) private var maxFPS = 0
    @AppStorage(AppSettings.audioKey) private var audio = false

    var body: some View {
        Form {
            TextField("adb path", text: $adbPath)
            TextField("scrcpy-server path", text: $serverPath)
            Section("Audio") {
                Toggle("Forward phone audio to this Mac", isOn: $audio)
                Text("Off by default. Needs Android 11 or later. Applies on next Start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Video (applies on next Start; 0 = device default)") {
                Picker("Max size", selection: $maxSize) {
                    Text("Original").tag(0)
                    Text("1920").tag(1920)
                    Text("1280").tag(1280)
                    Text("1024").tag(1024)
                    Text("800").tag(800)
                }
                Stepper("Bit rate: \(bitRate) Mbps", value: $bitRate, in: 1...50)
                Picker("Max FPS", selection: $maxFPS) {
                    Text("Unlimited").tag(0)
                    Text("60").tag(60)
                    Text("30").tag(30)
                    Text("15").tag(15)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
