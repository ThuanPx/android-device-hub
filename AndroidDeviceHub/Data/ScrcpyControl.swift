import Foundation

enum TouchAction: UInt8 {
    case down = 0
    case up = 1
    case move = 2
}

enum Pointer {
    case finger
    case virtualFinger

    /// scrcpy's generic finger (-2) and virtual finger (-3) pointer ids.
    var id: UInt64 {
        switch self {
        case .finger: UInt64.max - 1
        case .virtualFinger: UInt64.max - 2
        }
    }
}

/// scrcpy 4.1 control messages (big-endian, see scrcpy's `control_msg.h`).
enum ControlMessage {
    private static let injectKeycode: UInt8 = 0
    private static let injectText: UInt8 = 1
    private static let injectTouch: UInt8 = 2
    private static let injectScroll: UInt8 = 3
    private static let backOrScreenOn: UInt8 = 4
    private static let setClipboardType: UInt8 = 9
    private static let getClipboardType: UInt8 = 8
    private static let setDisplayPowerType: UInt8 = 10
    private static let maxTextBytes = 300

    static func keycode(action: TouchAction, keycode: UInt32) -> [UInt8] {
        // Key actions share DOWN = 0, UP = 1 with touch actions.
        var bytes: [UInt8] = [injectKeycode, action.rawValue]
        bytes += be(keycode) + be(UInt32(0)) + be(UInt32(0))
        return bytes
    }

    /// nil when the text is empty; longer text is cut to the 300-byte limit on a character boundary.
    static func text(_ text: String) -> [UInt8]? {
        var used = 0
        var clipped = ""
        for character in text {
            let size = String(character).utf8.count
            if used + size > maxTextBytes { break }
            used += size
            clipped.append(character)
        }
        guard !clipped.isEmpty else { return nil }
        let utf8 = Array(clipped.utf8)
        return [injectText] + be(UInt32(utf8.count)) + utf8
    }

    /// `x`/`y` are device pixels inside `width` x `height`.
    static func touch(
        _ action: TouchAction, pointer: Pointer = .finger, x: Int32, y: Int32, width: UInt16,
        height: UInt16
    ) -> [UInt8] {
        var bytes: [UInt8] = [injectTouch, action.rawValue]
        bytes += be(pointer.id)
        bytes += be(UInt32(bitPattern: x)) + be(UInt32(bitPattern: y))
        bytes += be(width) + be(height)
        bytes += be(action == .up ? UInt16(0) : UInt16(0xFFFF))  // pressure, 16-bit fixed point
        bytes += be(UInt32(0))  // action button
        bytes += be(action == .up ? UInt32(0) : UInt32(1))  // buttons: primary while pressed
        return bytes
    }

    /// `horizontal`/`vertical` are clamped to -1...1.
    static func scroll(
        x: Int32, y: Int32, width: UInt16, height: UInt16, horizontal: Double, vertical: Double
    ) -> [UInt8] {
        var bytes: [UInt8] = [injectScroll]
        bytes += be(UInt32(bitPattern: x)) + be(UInt32(bitPattern: y))
        bytes += be(width) + be(height)
        bytes += be(fixedPoint(horizontal)) + be(fixedPoint(vertical))
        bytes += be(UInt32(0))
        return bytes
    }

    static let expandNotificationPanel: [UInt8] = [5]
    static let expandSettingsPanel: [UInt8] = [6]
    static let collapsePanels: [UInt8] = [7]
    static let rotateDevice: [UInt8] = [11]
    /// Makes the encoder restart, which produces a key frame right away.
    static let resetVideo: [UInt8] = [17]

    /// Asks the device to copy (1) or cut (2) the selection and report its clipboard.
    static func getClipboard(copyKey: UInt8) -> [UInt8] { [getClipboardType, copyKey] }

    static func setClipboard(sequence: UInt64, text: String, paste: Bool) -> [UInt8] {
        let utf8 = Array(text.utf8)
        return [setClipboardType] + be(sequence) + [paste ? 1 : 0] + be(UInt32(utf8.count)) + utf8
    }

    static func setDisplayPower(on: Bool) -> [UInt8] { [setDisplayPowerType, on ? 1 : 0] }

    private static func fixedPoint(_ value: Double) -> UInt16 {
        let clamped = max(-1, min(1, value))
        return UInt16(bitPattern: Int16(max(-32768, min(32767, clamped * 32768))))
    }

    private static func be<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}

/// Writes control messages to the second scrcpy socket from a serial queue.
final class ControlSender: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: SocketReader?
    private let queue = DispatchQueue(label: "scrcpy.control")

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return socket != nil
    }

    func attach(_ socket: SocketReader?) {
        lock.lock()
        self.socket = socket
        lock.unlock()
    }

    /// Writes on the caller's thread; for shutdown, where the queue would be too late.
    func sendNow(_ bytes: [UInt8]) {
        lock.lock()
        let socket = socket
        lock.unlock()
        socket?.write(bytes)
    }

    func send(_ bytes: [UInt8]) {
        queue.async { [self] in
            lock.lock()
            let socket = socket
            lock.unlock()
            socket?.write(bytes)
        }
    }
}
