import Foundation

struct AndroidDevice: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        case device
        case offline
        case unauthorized
        case other(String)

        init(adbValue: String) {
            switch adbValue {
            case "device": self = .device
            case "offline": self = .offline
            case "unauthorized": self = .unauthorized
            default: self = .other(adbValue)
            }
        }

        var label: String {
            switch self {
            case .device: "Ready"
            case .offline: "Offline"
            case .unauthorized: "Unauthorized"
            case .other(let value): value.capitalized
            }
        }
    }

    /// adb serial.
    let id: String
    var model: String
    var state: State
    var androidVersion: String?
}
