import AVFoundation
import SwiftUI

/// Hosts the video layer and turns mouse, scroll and keyboard events into callbacks.
struct VideoDisplayView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    /// Point is normalized (0...1) inside the view, origin top-left.
    var onTouch: (TouchAction, CGPoint) -> Void = { _, _ in }
    var onScroll: (CGPoint, Double, Double) -> Void = { _, _, _ in }
    var onKey: (UInt32) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }

    func makeNSView(context: Context) -> InputHostView {
        let view = InputHostView()
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: InputHostView, context: Context) {
        if view.layer !== layer { view.layer = layer }
        view.onTouch = onTouch
        view.onScroll = onScroll
        view.onKey = onKey
        view.onText = onText
    }
}

final class InputHostView: NSView {
    var onTouch: (TouchAction, CGPoint) -> Void = { _, _ in }
    var onScroll: (CGPoint, Double, Double) -> Void = { _, _, _ in }
    var onKey: (UInt32) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }

    /// Mac virtual key code -> Android keycode.
    private static let specialKeys: [UInt16: UInt32] = [
        36: 66,   // return -> ENTER
        76: 66,   // keypad enter
        48: 61,   // tab
        51: 67,   // delete -> DEL
        117: 112, // forward delete
        53: 4,    // escape -> BACK
        123: 21,  // left -> DPAD_LEFT
        124: 22,  // right
        125: 20,  // down
        126: 19,  // up
    ]

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func normalized(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGPoint(
            x: max(0, min(1, point.x / bounds.width)),
            y: max(0, min(1, 1 - point.y / bounds.height)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onTouch(.down, normalized(event))
    }

    override func mouseDragged(with event: NSEvent) { onTouch(.move, normalized(event)) }
    override func mouseUp(with event: NSEvent) { onTouch(.up, normalized(event)) }

    override func scrollWheel(with event: NSEvent) {
        // Roughly one wheel notch (or ~16 trackpad points) is a full-range scroll step.
        let divisor = event.hasPreciseScrollingDeltas ? 16.0 : 1.0
        onScroll(
            normalized(event),
            Double(event.scrollingDeltaX) / divisor,
            Double(event.scrollingDeltaY) / divisor)
    }

    override func keyDown(with event: NSEvent) {
        if let code = Self.specialKeys[event.keyCode] {
            onKey(code)
            return
        }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            super.keyDown(with: event)
            return
        }
        if let characters = event.characters, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({
               $0.value >= 32 && !(0xF700...0xF8FF).contains($0.value)
           }) {
            onText(characters)
        }
    }
}
