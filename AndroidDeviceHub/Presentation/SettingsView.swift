import SwiftUI

enum AppSettings {
    static let adbPathKey = "adbPath"
    static let serverPathKey = "serverPath"
    static let defaultAdbPath = "/opt/homebrew/bin/adb"
    static let defaultServerPath = "/opt/homebrew/share/scrcpy/scrcpy-server"

    static var adbPath: String {
        UserDefaults.standard.string(forKey: adbPathKey) ?? defaultAdbPath
    }

    static var serverPath: String {
        UserDefaults.standard.string(forKey: serverPathKey) ?? defaultServerPath
    }
}

struct SettingsView: View {
    @AppStorage(AppSettings.adbPathKey) private var adbPath = AppSettings.defaultAdbPath
    @AppStorage(AppSettings.serverPathKey) private var serverPath = AppSettings.defaultServerPath

    var body: some View {
        Form {
            TextField("adb path", text: $adbPath)
            TextField("scrcpy-server path", text: $serverPath)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
