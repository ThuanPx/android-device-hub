import AVFoundation
import SwiftUI

/// Hosts the video layer and turns mouse, scroll, pinch and keyboard events into callbacks.
struct VideoDisplayView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    /// Points are normalized (0...1) inside the view, origin top-left.
    var onTouch: (TouchAction, CGPoint) -> Void = { _, _ in }
    var onScroll: (CGPoint, Double, Double) -> Void = { _, _, _ in }
    var onPinch: (NSEvent.Phase, CGPoint, Double) -> Void = { _, _, _ in }
    var onKey: (UInt32) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }
    var onMarkedText: (String) -> Void = { _ in }
    var onCopy: (Bool) -> Void = { _ in }
    var onPaste: () -> Void = {}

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
        view.onPinch = onPinch
        view.onKey = onKey
        view.onText = onText
        view.onMarkedText = onMarkedText
        view.onCopy = onCopy
        view.onPaste = onPaste
    }
}

final class InputHostView: NSView, @preconcurrency NSTextInputClient {
    var onTouch: (TouchAction, CGPoint) -> Void = { _, _ in }
    var onScroll: (CGPoint, Double, Double) -> Void = { _, _, _ in }
    var onPinch: (NSEvent.Phase, CGPoint, Double) -> Void = { _, _, _ in }
    var onKey: (UInt32) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }
    var onMarkedText: (String) -> Void = { _ in }
    var onCopy: (Bool) -> Void = { _ in }
    var onPaste: () -> Void = {}

    private var marked = ""
    private var pinchTotal = 0.0

    /// AppKit text command -> Android keycode.
    private static let commands: [String: UInt32] = [
        "insertNewline:": 66,       // ENTER
        "insertTab:": 61,           // TAB
        "deleteBackward:": 67,      // DEL
        "deleteForward:": 112,      // FORWARD_DEL
        "cancelOperation:": 4,      // BACK
        "moveLeft:": 21,
        "moveRight:": 22,
        "moveDown:": 20,
        "moveUp:": 19,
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

    // MARK: Mouse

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

    override func magnify(with event: NSEvent) {
        switch event.phase {
        case .began:
            pinchTotal = 0
            onPinch(.began, normalized(event), 0)
        case .changed:
            pinchTotal += Double(event.magnification)
            onPinch(.changed, normalized(event), pinchTotal)
        case .ended, .cancelled:
            onPinch(.ended, normalized(event), pinchTotal)
        default:
            break
        }
    }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "v": onPaste()
        case "c": onCopy(false)
        case "x": onCopy(true)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            super.keyDown(with: event)
            return
        }
        // Goes through the input method so Telex and other composing IMEs work.
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        if let code = Self.commands[NSStringFromSelector(selector)] { onKey(code) }
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = ""
        onMarkedText("")
        if !text.isEmpty { onText(text) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        onMarkedText(marked)
    }

    func unmarkText() {
        marked = ""
        onMarkedText("")
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: 0, length: marked.utf16.count)
    }

    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }

    func attributedSubstring(
        forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(NSRect(x: 0, y: 0, width: 0, height: 0), to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
