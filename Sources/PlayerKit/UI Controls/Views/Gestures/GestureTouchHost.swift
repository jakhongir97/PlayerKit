import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum PinchPhase: Equatable {
    case began
    case changed
    case ended
    case cancelled
}

#if canImport(UIKit)

/// The only platform bridge in the gesture layer.
///
/// A `UIView` rather than a SwiftUI `DragGesture`, for one decisive reason:
/// `touchesCancelled` is the signal UIKit *guarantees* when a system recogniser
/// claims the sequence — a screen-edge swipe, Notification Centre, the Slide
/// Over divider, an incoming call banner. SwiftUI's drag gesture simply stops
/// calling you, which is indistinguishable from a finger that stopped moving,
/// and is why a stolen touch used to leave a half-applied volume change behind.
///
/// It also hands us `event.allTouches?.count` for free, so a second finger is
/// known at the moment it lands rather than inferred, and a real `touchesBegan`,
/// which removes the "is this a fresh touch?" guesswork entirely.
final class PlayerKitTouchHostView: UIView {

    weak var manager: GestureManager?
    var onWindowChange: ((UIWindow?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isUserInteractionEnabled = true
        backgroundColor = .clear

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first else { return }
        manager?.touchesBegan(
            at: touch.location(in: self),
            touchCount: event?.allTouches?.count ?? touches.count,
            source: source(for: touch)
        )
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let touch = touches.first else { return }
        manager?.touchesMoved(
            to: touch.location(in: self),
            touchCount: event?.allTouches?.count ?? touches.count
        )
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let touch = touches.first else { return }
        manager?.touchesEnded(
            at: touch.location(in: self),
            touchCount: event?.allTouches?.count ?? touches.count
        )
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        manager?.touchesCancelled()
    }

    private func source(for touch: UITouch) -> PointerSource {
        if #available(iOS 13.4, *), touch.type == .indirectPointer { return .pointer }
        return .touch
    }

    // MARK: - Recognisers

    @objc private func handlePinch(_ recogniser: UIPinchGestureRecognizer) {
        switch recogniser.state {
        case .began: manager?.pinchChanged(scale: recogniser.scale, phase: .began)
        case .changed: manager?.pinchChanged(scale: recogniser.scale, phase: .changed)
        case .ended: manager?.pinchChanged(scale: recogniser.scale, phase: .ended)
        case .cancelled, .failed: manager?.pinchChanged(scale: recogniser.scale, phase: .cancelled)
        default: break
        }
    }

    @objc private func handleTwoFingerTap(_ recogniser: UITapGestureRecognizer) {
        guard recogniser.state == .ended else { return }
        manager?.twoFingerTap()
    }

    /// Sends a synthetic cancel *before* any recogniser on this view begins, so
    /// a pinch or a two-finger tap can never also be delivered as a tap or ride
    /// a rail.
    ///
    /// `UIView` declares this itself — it is not only a `UIGestureRecognizerDelegate`
    /// method — so it has to be an override, and therefore has to live in the
    /// class body rather than in the delegate extension.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        manager?.abandonTouch()
        return true
    }
}

extension PlayerKitTouchHostView: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

struct GestureTouchHost: UIViewRepresentable {
    let manager: GestureManager
    let surface: SurfaceGeometry
    let onWindow: (PKWindow?) -> Void

    func makeUIView(context: Context) -> PlayerKitTouchHostView {
        let view = PlayerKitTouchHostView(frame: .zero)
        view.manager = manager
        view.onWindowChange = onWindow
        return view
    }

    /// Pushes geometry down and nothing else. It never rebuilds a recogniser and
    /// never allocates, so a resize does not disturb a touch in flight.
    func updateUIView(_ uiView: PlayerKitTouchHostView, context: Context) {
        uiView.manager = manager
        manager.updateSurface(surface)
    }
}

#elseif canImport(AppKit)

/// The desktop bridge.
///
/// A Mac plays video the Mac way, not with a phone's gestures: a click shows or
/// hides the controls, a double-click toggles full screen (as in QuickTime and
/// the TV app), Space plays or pauses and ← → skip. Mouse drags, trackpad
/// scrolls and pinches are not read here at all, so they never scrub, change
/// the volume or switch fit/fill, and a scroll reaches the views behind the
/// player as it would anywhere else on a Mac.
final class PlayerKitPointerHostView: NSView {

    weak var manager: GestureManager?
    var onWindowChange: ((NSWindow?) -> Void)?

    /// The controls a single click is about to show, held for one double-click
    /// interval (see `mouseUp`).
    private var pendingReveal: GestureCancellable?
    private weak var observedFullScreenWindow: NSWindow?
    /// When the observed window began a full screen transition that has not
    /// finished yet; nil while none is in flight.
    private var fullScreenTransitionStartedAt: TimeInterval?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelPendingReveal()
        observeFullScreenTransitions()
        onWindowChange?(window)
    }

    override func mouseDown(with event: NSEvent) {
        // Mounting a player must not steal focus from a text field or another
        // control. An intentional click on the video is the point at which its
        // keyboard shortcuts become active.
        window?.makeFirstResponder(self)
        // The second press of a double-click: the controls its first click was
        // about to show must not appear under it.
        if event.clickCount >= 2 {
            cancelPendingReveal()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let manager else { return }
        switch event.clickCount {
        case 1:
            if manager.areControlsVisibleProvider?() ?? false {
                // Hiding takes the controls' hit testing with them at once, so
                // the second click of a double-click still lands here.
                cancelPendingReveal()
                manager.toggleControls()
            } else {
                // Showing waits one double-click interval. Controls that came up
                // under the second click would take it — a seek on the scrubber,
                // Close in the corner — instead of the full screen it asked for.
                cancelPendingReveal()
                pendingReveal = manager.clock.schedule(after: NSEvent.doubleClickInterval) { [weak self] in
                    self?.pendingReveal = nil
                    // A show, never a toggle: a key pressed meanwhile may already
                    // have brought the controls up, and toggling would hide them.
                    guard let manager = self?.manager,
                          manager.areControlsVisibleProvider?() != true else { return }
                    manager.toggleControls()
                }
            }
        case 2:
            toggleWindowFullScreen()
        default:
            break
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !Self.hasReservedShortcutModifier(event.modifierFlags) else {
            return super.keyDown(with: event)
        }
        guard let manager else { return super.keyDown(with: event) }
        if [49, 123, 124, 3, 125, 126].contains(event.keyCode) {
            // A handled key supersedes a click's pending reveal.
            cancelPendingReveal()
        }
        switch event.keyCode {
        case 49: manager.twoFingerTap()                        // space
        case 123: manager.skipBackward()                       // ←
        case 124: manager.skipForward()                        // →
        case 3:                                                // F
            // A held key repeats; full screen must not bounce in and out.
            if !event.isARepeat { toggleWindowFullScreen() }
        // ↑ ↓ set no volume on a Mac player; taken here so they do not beep.
        case 125, 126: break
        default: super.keyDown(with: event)
        }
    }

    /// The same window the player's own full screen button toggles. Like every
    /// other action it is refused while the player is locked, and it never
    /// starts a second transition while AppKit is still animating the first.
    func toggleWindowFullScreen() {
        guard let manager, manager.allowsFullScreenToggle() else { return }
        guard let target = PlayerKitMacWindowOwnership.fullscreenTarget(for: window) else { return }
        if let startedAt = fullScreenTransitionStartedAt,
           manager.clock.now - startedAt < Self.fullScreenTransitionTimeout {
            return
        }
        PlayerKitMacFullscreenSupport.prepareForFullscreen(target)
        target.toggleFullScreen(nil)
    }

    /// AppKit announces when a transition ends but not when one fails; past
    /// this a transition that never reported back no longer blocks the next.
    static let fullScreenTransitionTimeout: TimeInterval = 5

    private func cancelPendingReveal() {
        pendingReveal?.cancel()
        pendingReveal = nil
    }

    private func observeFullScreenTransitions() {
        let target = PlayerKitMacWindowOwnership.fullscreenTarget(for: window)
        guard observedFullScreenWindow !== target else { return }
        let center = NotificationCenter.default
        if let previous = observedFullScreenWindow {
            for name in Self.fullScreenTransitionNames {
                center.removeObserver(self, name: name, object: previous)
            }
        }
        observedFullScreenWindow = target
        fullScreenTransitionStartedAt = nil
        guard let target else { return }
        center.addObserver(self, selector: #selector(fullScreenTransitionWillBegin(_:)), name: NSWindow.willEnterFullScreenNotification, object: target)
        center.addObserver(self, selector: #selector(fullScreenTransitionWillBegin(_:)), name: NSWindow.willExitFullScreenNotification, object: target)
        center.addObserver(self, selector: #selector(fullScreenTransitionDidFinish(_:)), name: NSWindow.didEnterFullScreenNotification, object: target)
        center.addObserver(self, selector: #selector(fullScreenTransitionDidFinish(_:)), name: NSWindow.didExitFullScreenNotification, object: target)
    }

    private static let fullScreenTransitionNames: [Notification.Name] = [
        NSWindow.willEnterFullScreenNotification,
        NSWindow.willExitFullScreenNotification,
        NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
    ]

    @objc private func fullScreenTransitionWillBegin(_ notification: Notification) {
        fullScreenTransitionStartedAt = manager?.clock.now ?? 0
    }

    @objc private func fullScreenTransitionDidFinish(_ notification: Notification) {
        fullScreenTransitionStartedAt = nil
    }

    static func hasReservedShortcutModifier(_ flags: NSEvent.ModifierFlags) -> Bool {
        !flags.intersection([.command, .control, .option]).isEmpty
    }
}

struct GestureTouchHost: NSViewRepresentable {
    let manager: GestureManager
    let surface: SurfaceGeometry
    let onWindow: (PKWindow?) -> Void

    func makeNSView(context: Context) -> PlayerKitPointerHostView {
        let view = PlayerKitPointerHostView(frame: .zero)
        view.manager = manager
        view.onWindowChange = onWindow
        return view
    }

    func updateNSView(_ nsView: PlayerKitPointerHostView, context: Context) {
        nsView.manager = manager
        manager.updateSurface(surface)
    }
}

#endif
