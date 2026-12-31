import SwiftUI
import UIKit.UIGestureRecognizerSubclass

extension View {
    /// In a sheet, a scroll that starts on a button doesn't always end the
    /// press. The button then acts as the finger lifts. iOS 26 and 27 do this in
    /// a `ScrollView` once the finger has rested for a tenth of a second. iOS 18
    /// does it there at once, and in a list after a third of a second.
    ///
    /// The app's root view has this once. It watches the whole window, so it
    /// covers every sheet, also a new one.
    func scrollingEndsPresses() -> some View { background(WindowWatcher()) }
}

private struct WindowWatcher: UIViewRepresentable {
    final class Finder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, window.gestureRecognizers?.contains(where: { $0 is ScrollingEndsPresses }) != true else { return }
            let watcher = ScrollingEndsPresses(target: nil, action: nil)
            watcher.cancelsTouchesInView = false
            watcher.delaysTouchesEnded = false
            window.addGestureRecognizer(watcher)
        }
    }

    func makeUIView(context: Context) -> Finder { Finder() }
    func updateUIView(_ view: Finder, context: Context) {}
}

/// Drops the press as soon as the finger moves something: a page, a list, a
/// row of buttons or the sheet itself. A tap that slips a few points moves
/// nothing, so it still counts. VoiceOver and the like don't drag.
///
/// SwiftUI's recognizers aren't public, so this knows them by their class name.
/// If Apple renames them, it finds none, and buttons work as iOS makes them.
/// This also ends an app's own SwiftUI `DragGesture` once the page scrolls. Use
/// a pan recognizer such as `SidewaysDrag` for one that has to go on.
private final class ScrollingEndsPresses: UIGestureRecognizer {
    private var pans = [UIPanGestureRecognizer](), presses = [UIGestureRecognizer]()

    // It never recognizes anything itself, and nothing may end it early.
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for recognizer in touches.flatMap({ $0.gestureRecognizers ?? [] }) {
            if let pan = recognizer as? UIPanGestureRecognizer {
                // Those on the window only stretch a glass button under the finger.
                if pan.view is UIWindow { continue }
                pan.addTarget(self, action: #selector(moved(_:)))
                pans.append(pan)
            } else if NSStringFromClass(type(of: recognizer)).contains("SwiftUI") {
                presses.append(recognizer)
            }
        }
    }

    @objc private func moved(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began else { return }
        for press in presses {
            press.isEnabled = false
            press.isEnabled = true
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(event) }

    private func finish(_ event: UIEvent) {
        // Another finger can still be down.
        if event.touches(for: self)?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) != false { state = .failed }
    }

    override func reset() {
        super.reset()
        for pan in pans { pan.removeTarget(self, action: #selector(moved(_:))) }
        pans = []
        presses = []
    }
}
