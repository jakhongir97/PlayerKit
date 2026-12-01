import Foundation

#if canImport(UIKit)
import UIKit

final class PlayerKitProtectedContentView: UIView {
    private let secureTextField = UITextField(frame: .zero)
    private let captureShieldView = UIView(frame: .zero)
    private let captureShieldLabel = UILabel(frame: .zero)
    private weak var protectedContentView: UIView?
    private var contentConstraints: [NSLayoutConstraint] = []
    private var policy: PlayerCaptureProtectionPolicy = .automatic
    private var screenIsCaptured = false

    var isContentHiddenForCapture: Bool {
        !captureShieldView.isHidden
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        NotificationCenter.default.removeObserver(
            self,
            name: UIScreen.capturedDidChangeNotification,
            object: nil
        )
    }

    func setProtectedContentView(_ contentView: UIView?) {
        guard protectedContentView !== contentView else {
            installProtectedContentIfPossible()
            return
        }

        NSLayoutConstraint.deactivate(contentConstraints)
        contentConstraints.removeAll()

        // Only detach a player view that is inside *our* subtree. SwiftUI builds
        // the replacement host before dismantling the one it replaces, so the
        // outgoing host would otherwise pull the video straight back out of the
        // incoming one. `layoutSubviews` re-installs and hides that here, but
        // the AppKit branch had no such recovery and went black.
        if let existing = protectedContentView, existing.isDescendant(of: self) {
            existing.removeFromSuperview()
        }

        protectedContentView = contentView
        installProtectedContentIfPossible()
    }

    func setCaptureMessage(_ message: String) {
        captureShieldLabel.text = message
        captureShieldView.accessibilityLabel = message
    }

    /// Switching to ``PlayerCaptureProtectionPolicy/allowCapture`` re-parents the
    /// player view out of the secure canvas, so the content has to move before
    /// the shield state is recomputed.
    func setCaptureProtectionPolicy(_ newPolicy: PlayerCaptureProtectionPolicy) {
        guard policy != newPolicy else { return }
        policy = newPolicy
        installProtectedContentIfPossible()
        applyCaptureState(screenIsCaptured)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        installProtectedContentIfPossible()
        bringSubviewToFront(captureShieldView)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateCaptureState()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let protectedContentView else {
            return super.hitTest(point, with: event)
        }

        let convertedPoint = convert(point, to: protectedContentView)
        return protectedContentView.hitTest(convertedPoint, with: event) ?? super.hitTest(point, with: event)
    }

    private func configure() {
        let captureMessage = PlayerStrings().videoHiddenDuringScreenSharing
        backgroundColor = .black
        clipsToBounds = true

        secureTextField.translatesAutoresizingMaskIntoConstraints = false
        secureTextField.backgroundColor = .black
        secureTextField.borderStyle = .none
        secureTextField.textColor = .clear
        secureTextField.tintColor = .clear
        secureTextField.autocorrectionType = .no
        secureTextField.spellCheckingType = .no
        secureTextField.isUserInteractionEnabled = false
        secureTextField.isSecureTextEntry = true

        addSubview(secureTextField)
        NSLayoutConstraint.activate([
            secureTextField.topAnchor.constraint(equalTo: topAnchor),
            secureTextField.bottomAnchor.constraint(equalTo: bottomAnchor),
            secureTextField.leadingAnchor.constraint(equalTo: leadingAnchor),
            secureTextField.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        captureShieldView.translatesAutoresizingMaskIntoConstraints = false
        captureShieldView.backgroundColor = .black
        captureShieldView.isUserInteractionEnabled = false
        captureShieldView.isAccessibilityElement = true
        captureShieldView.accessibilityLabel = captureMessage
        addSubview(captureShieldView)
        NSLayoutConstraint.activate([
            captureShieldView.topAnchor.constraint(equalTo: topAnchor),
            captureShieldView.bottomAnchor.constraint(equalTo: bottomAnchor),
            captureShieldView.leadingAnchor.constraint(equalTo: leadingAnchor),
            captureShieldView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        captureShieldLabel.translatesAutoresizingMaskIntoConstraints = false
        captureShieldLabel.text = captureMessage
        captureShieldLabel.textColor = .white
        captureShieldLabel.font = .preferredFont(forTextStyle: .headline)
        captureShieldLabel.adjustsFontForContentSizeCategory = true
        captureShieldLabel.numberOfLines = 0
        captureShieldLabel.textAlignment = .center
        captureShieldLabel.isAccessibilityElement = false
        captureShieldView.addSubview(captureShieldLabel)
        NSLayoutConstraint.activate([
            captureShieldLabel.centerXAnchor.constraint(equalTo: captureShieldView.centerXAnchor),
            captureShieldLabel.centerYAnchor.constraint(equalTo: captureShieldView.centerYAnchor),
            captureShieldLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: captureShieldView.leadingAnchor,
                constant: 24
            ),
            captureShieldLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: captureShieldView.trailingAnchor,
                constant: -24
            ),
        ])
        applyCaptureState(false)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captureStateDidChange),
            name: UIScreen.capturedDidChangeNotification,
            object: nil
        )
    }

    @objc private func captureStateDidChange(_ notification: Notification) {
        guard let changedScreen = notification.object as? UIScreen else {
            updateCaptureState()
            return
        }

        let viewScreen = window?.windowScene?.screen
        guard viewScreen == nil || viewScreen === changedScreen else { return }
        updateCaptureState()
    }

    private func updateCaptureState() {
        guard let screen = window?.windowScene?.screen else {
            applyCaptureState(false)
            return
        }
        applyCaptureState(screen.isCaptured)
    }

    /// Active capture is a supported signal for recording, mirroring and remote
    /// control. It cannot retroactively hide a one-frame screenshot, so the
    /// secure-text canvas remains a best-effort additional layer.
    func applyCaptureState(_ isCaptured: Bool) {
        screenIsCaptured = isCaptured
        let isShielded = shouldShieldContent(screenIsCaptured: isCaptured)
        captureShieldView.isHidden = !isShielded
        captureShieldView.accessibilityElementsHidden = !isShielded
        protectedContentView?.accessibilityElementsHidden = isShielded
    }

    private func shouldShieldContent(screenIsCaptured: Bool) -> Bool {
        switch policy {
        case .automatic:
            return screenIsCaptured
        case .blackOutVideo:
            return true
        case .allowCapture:
            return false
        }
    }

    private func installProtectedContentIfPossible() {
        guard let protectedContentView else { return }

        let secureContainer = contentContainer

        if protectedContentView.superview !== secureContainer {
            protectedContentView.removeFromSuperview()
            secureContainer.addSubview(protectedContentView)
        }

        protectedContentView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.deactivate(contentConstraints)
        contentConstraints = [
            protectedContentView.topAnchor.constraint(equalTo: secureContainer.topAnchor),
            protectedContentView.bottomAnchor.constraint(equalTo: secureContainer.bottomAnchor),
            protectedContentView.leadingAnchor.constraint(equalTo: secureContainer.leadingAnchor),
            protectedContentView.trailingAnchor.constraint(equalTo: secureContainer.trailingAnchor),
        ]
        NSLayoutConstraint.activate(contentConstraints)
        protectedContentView.accessibilityElementsHidden = isContentHiddenForCapture
        // `.allowCapture` parents the player view to `self`, which would
        // otherwise leave it in front of the shield.
        bringSubviewToFront(captureShieldView)
    }

    /// The secure canvas is what actually keeps the video out of a screenshot,
    /// so every protecting policy hosts the player view inside it.
    /// ``PlayerCaptureProtectionPolicy/allowCapture`` deliberately opts out and
    /// hosts the player view directly, which is what makes the video appear in
    /// captures.
    private var contentContainer: UIView {
        guard policy != .allowCapture else { return self }
        secureTextField.layoutIfNeeded()
        return secureCanvasView ?? secureTextField
    }

    private var secureCanvasView: UIView? {
        findSecureCanvas(in: secureTextField)
    }

    private func findSecureCanvas(in view: UIView) -> UIView? {
        for subview in view.subviews {
            if isSecureTextCanvas(subview) {
                return subview
            }

            if let match = findSecureCanvas(in: subview) {
                return match
            }
        }

        return nil
    }

    private func isSecureTextCanvas(_ view: UIView) -> Bool {
        let className = NSStringFromClass(type(of: view))
        return className.contains("TextLayoutCanvas")
            || className.contains("TextFieldCanvas")
            || className.contains("TextFieldContent")
    }
}

#elseif canImport(AppKit)
import AppKit

final class PlayerKitProtectedContentView: NSView {
    private weak var protectedContentView: NSView?
    private weak var protectedWindow: NSWindow?
    private var contentConstraints: [NSLayoutConstraint] = []
    private let captureShieldView = NSView(frame: .zero)
    private let captureShieldLabel = NSTextField(labelWithString: "")
    private var policy: PlayerCaptureProtectionPolicy = .automatic

    var isContentHiddenForCapture: Bool {
        !captureShieldView.isHidden
    }

    /// The capture shield is a permanent subview, so anything reasoning about
    /// *who owns the player view* has to discount it rather than counting raw
    /// `subviews`.
    var installedPlayerViews: [NSView] {
        subviews.filter { $0 !== captureShieldView }
    }

    /// Every live host. The player view is one `NSView` per backend, and every
    /// `PlayerView` a host app keeps alive observes the same `PlayerManager`, so
    /// several hosts can be handed that one view. They settle who shows it here.
    private static let liveHosts = NSHashTable<PlayerKitProtectedContentView>.weakObjects()
    private weak var observedWindow: NSWindow?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    /// Hands this host the player view to show.
    ///
    /// The view moves here at once unless it is on screen in another host and
    /// this one is not: a host that is in no window, in a closed or minimised
    /// one, or hidden never takes the picture away from the window the viewer
    /// is watching. SwiftUI keeps such hosts alive and keeps updating them with
    /// the shared manager's next player, and taking the view there left the
    /// visible player black while its audio played on. A host deferred here
    /// takes the view when it is attached to a window (``viewDidMoveToWindow()``)
    /// or once the host showing it stops doing so (``rehome(_:)``).
    func setProtectedContentView(_ contentView: NSView?) {
        guard protectedContentView !== contentView else {
            if let contentView { Self.rehome(contentView) }
            return
        }

        NSLayoutConstraint.deactivate(contentConstraints)
        contentConstraints.removeAll()

        // Only ever detach the player view from *our own* hierarchy. SwiftUI
        // builds the replacement host before dismantling the one it replaces,
        // so by the time the outgoing host is torn down this same player view
        // is already a subview of the incoming one. Removing it from whatever
        // superview it currently has took the video straight back out of the
        // live host, leaving a `PlayerKitProtectedContentView` whose only
        // content is its own black backing layer.
        let releasedView = protectedContentView?.superview === self ? protectedContentView : nil
        if let releasedView {
            releasedView.isHidden = false
            releasedView.removeFromSuperview()
        }

        protectedContentView = contentView

        if let contentView, contentView.superview !== self,
           isPresenting || !Self.isPresented(contentView) {
            install(contentView)
        }
        // Another host may still be waiting to show the view this one let go.
        if let releasedView { Self.rehome(releasedView) }
    }

    func setCaptureMessage(_ message: String) {
        captureShieldLabel.stringValue = message
        captureShieldView.setAccessibilityLabel(message)
    }

    func setCaptureProtectionPolicy(_ newPolicy: PlayerCaptureProtectionPolicy) {
        guard policy != newPolicy else { return }
        policy = newPolicy
        applyPolicy()
    }

    override func layout() {
        super.layout()
        if let protectedContentView { Self.rehome(protectedContentView) }
        raiseCaptureShield()
    }

    /// Whether this host is where a viewer can see the picture: in a window
    /// that is on screen (on any Space, however covered) and not hidden.
    private var isPresenting: Bool {
        guard let window, window.isVisible else { return false }
        return !isHiddenOrHasHiddenAncestor
    }

    /// Whether `contentView` sits in a host a viewer can see. Judged by its host
    /// rather than the view itself, which `.blackOutVideo` hides on purpose.
    private static func isPresented(_ contentView: NSView) -> Bool {
        guard let host = contentView.superview as? PlayerKitProtectedContentView else {
            return false
        }
        return host.isPresenting
    }

    /// Passive recovery: moves the player view only when no viewer can see it
    /// where it is — orphaned, or left in a host that is no longer on screen —
    /// and then to a host that is on screen if one wants it. Taking it
    /// unconditionally would let a host that SwiftUI has not dismantled yet
    /// steal the video back out of the one that just took it.
    private static func rehome(_ contentView: NSView) {
        guard !isPresented(contentView) else { return }
        let candidates = liveHosts.allObjects.filter { $0.protectedContentView === contentView }
        if let presenter = candidates.first(where: \.isPresenting) {
            if contentView.superview !== presenter { presenter.install(contentView) }
        } else if contentView.superview == nil, let host = candidates.first {
            host.install(contentView)
        }
    }

    private func install(_ contentView: NSView) {
        guard contentView.superview !== self else { return }

        contentView.removeFromSuperview()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView, positioned: .below, relativeTo: captureShieldView)

        NSLayoutConstraint.deactivate(contentConstraints)
        contentConstraints = [
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        NSLayoutConstraint.activate(contentConstraints)
        applyContentVisibility()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateWindowProtection()
        observeWindowVisibility()
        guard let contentView = protectedContentView else { return }
        if window != nil {
            // The host SwiftUI attached last is the one it is about to show, as
            // when a new player window replaces an old one.
            if contentView.superview !== self { install(contentView) }
        } else {
            // Left its window holding the picture: let a host on screen take it.
            Self.rehome(contentView)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        if let protectedContentView { Self.rehome(protectedContentView) }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if let protectedContentView { Self.rehome(protectedContentView) }
    }

    /// A window that closes, minimises, or comes back changes whether its hosts
    /// are on screen without moving or relaying them out.
    private func observeWindowVisibility() {
        guard observedWindow !== window else { return }
        let center = NotificationCenter.default
        if let previous = observedWindow {
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: previous)
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: previous)
        }
        observedWindow = window
        guard let window else { return }
        center.addObserver(
            self,
            selector: #selector(windowVisibilityDidChange(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowVisibilityDidChange(_:)),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func windowVisibilityDidChange(_ notification: Notification) {
        // `willClose` arrives while the window is still visible.
        Task { @MainActor [weak self] in
            guard let contentView = self?.protectedContentView else { return }
            Self.rehome(contentView)
        }
    }

    private func configure() {
        Self.liveHosts.add(self)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        // AppKit has no secure-text canvas and no capture notification, so the
        // shield is not a reaction to a capture the way it is on iOS — it is the
        // whole mechanism behind `.blackOutVideo`, and it is opaque so the video
        // beneath it reaches neither the screen nor a capture.
        captureShieldView.translatesAutoresizingMaskIntoConstraints = false
        captureShieldView.wantsLayer = true
        captureShieldView.layer?.backgroundColor = NSColor.black.cgColor
        captureShieldView.isHidden = true
        captureShieldView.setAccessibilityElement(true)
        captureShieldView.setAccessibilityRole(.staticText)
        addSubview(captureShieldView)
        NSLayoutConstraint.activate([
            captureShieldView.topAnchor.constraint(equalTo: topAnchor),
            captureShieldView.bottomAnchor.constraint(equalTo: bottomAnchor),
            captureShieldView.leadingAnchor.constraint(equalTo: leadingAnchor),
            captureShieldView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        captureShieldLabel.translatesAutoresizingMaskIntoConstraints = false
        captureShieldLabel.textColor = .white
        captureShieldLabel.font = .preferredFont(forTextStyle: .headline)
        captureShieldLabel.alignment = .center
        captureShieldLabel.maximumNumberOfLines = 0
        captureShieldLabel.lineBreakMode = .byWordWrapping
        captureShieldLabel.setAccessibilityElement(false)
        captureShieldView.addSubview(captureShieldLabel)
        // Deliberately *not* centred. Unlike iOS — where the shield only appears
        // for the duration of an active capture — this one is a mode the viewer
        // sits in, and dead centre is exactly where the transport cluster lives,
        // which sliced the sentence into fragments between the buttons. A
        // proportional offset clears both the title chrome above and the
        // transport row at every window size.
        let verticalPlacement = NSLayoutConstraint(
            item: captureShieldLabel,
            attribute: .centerY,
            relatedBy: .equal,
            toItem: captureShieldView,
            attribute: .bottom,
            multiplier: 0.3,
            constant: 0
        )
        NSLayoutConstraint.activate([
            captureShieldLabel.centerXAnchor.constraint(equalTo: captureShieldView.centerXAnchor),
            verticalPlacement,
            captureShieldLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: captureShieldView.leadingAnchor,
                constant: 24
            ),
            captureShieldLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: captureShieldView.trailingAnchor,
                constant: -24
            ),
        ])

        setCaptureMessage(PlayerStrings().videoHiddenDuringScreenSharing)
    }

    private func applyPolicy() {
        updateWindowProtection()
        captureShieldView.isHidden = (policy != .blackOutVideo)
        applyContentVisibility()
        raiseCaptureShield()
    }

    /// The shield is opaque and covers the whole surface, so hiding the player
    /// view underneath is belt-and-braces rather than load-bearing. It also
    /// stops the compositor doing any work for pixels nobody can see, and it
    /// keeps `AVPlayer` running so audio and the transport timeline continue.
    private func applyContentVisibility() {
        protectedContentView?.isHidden = (policy == .blackOutVideo)
        protectedContentView?.setAccessibilityElement(policy != .blackOutVideo)
    }

    private func raiseCaptureShield() {
        guard captureShieldView.superview === self,
              subviews.last !== captureShieldView else { return }
        captureShieldView.removeFromSuperview()
        addSubview(captureShieldView, positioned: .above, relativeTo: nil)
    }

    /// Only ``PlayerCaptureProtectionPolicy/automatic`` takes the hosting window
    /// out of screen sharing. The other policies deliberately leave it
    /// capturable, and must therefore hand back any protection this view took
    /// out earlier — the policy can change while the player is on screen.
    private func updateWindowProtection() {
        let desiredWindow = (policy == .automatic) ? window : nil
        if protectedWindow === desiredWindow { return }

        releaseWindowProtection()

        guard let desiredWindow else { return }
        PlayerKitWindowCaptureProtectionRegistry.shared.retain(desiredWindow)
        protectedWindow = desiredWindow
    }

    private func releaseWindowProtection() {
        guard let protectedWindow else { return }
        PlayerKitWindowCaptureProtectionRegistry.shared.release(protectedWindow)
        self.protectedWindow = nil
    }
}

@MainActor
private final class PlayerKitWindowCaptureProtectionRegistry {
    static let shared = PlayerKitWindowCaptureProtectionRegistry()

    private struct State {
        weak var window: NSWindow?
        let originalSharingType: NSWindow.SharingType
        var retainCount: Int
    }

    private var states: [ObjectIdentifier: State] = [:]

    func retain(_ window: NSWindow) {
        pruneDeallocatedWindows()

        let identifier = ObjectIdentifier(window)
        // Only reuse an entry that still refers to *this* window. ObjectIdentifier
        // is derived from the address, so a deallocated window's identifier can
        // be handed to a new one — which would otherwise inherit a stale
        // originalSharingType and a non-zero retain count, permanently pinning
        // the new window to .none.
        if var state = states[identifier], state.window === window {
            state.retainCount += 1
            states[identifier] = state
        } else {
            states[identifier] = State(
                window: window,
                originalSharingType: window.sharingType,
                retainCount: 1
            )
        }

        window.sharingType = .none
    }

    /// Drops entries whose window has gone away, so their identifiers cannot be
    /// matched against a later window that happens to reuse the address.
    private func pruneDeallocatedWindows() {
        states = states.filter { $0.value.window != nil }
    }

    func release(_ window: NSWindow) {
        let identifier = ObjectIdentifier(window)
        guard var state = states[identifier] else { return }

        state.retainCount -= 1
        if state.retainCount <= 0 {
            if state.window === window {
                window.sharingType = state.originalSharingType
            }
            states.removeValue(forKey: identifier)
        } else {
            states[identifier] = state
        }
    }
}
#endif
