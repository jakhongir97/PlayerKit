import Combine
import CoreGraphics
import XCTest
@testable import PlayerKit

#if os(macOS)
import AppKit
#endif

@MainActor
final class PlatformInteractionRegressionTests: XCTestCase {
    func testPlaybackToggleUsesDurableRequestedStateForActionAndHUD() {
        let manager = GestureManager(clock: TestClock())
        var requested = false
        manager.isPlayingProvider = { true }
        manager.isPlaybackRequestedProvider = { requested }
        manager.onTogglePlayback = { requested.toggle() }

        manager.twoFingerTap()
        flushGestureHUD()

        XCTAssertTrue(requested)
        XCTAssertEqual(manager.hudModel.hud?.primary, "Play")
        XCTAssertEqual(manager.hudModel.hud?.symbol, "play.fill")

        manager.isPlayingProvider = { false }
        manager.twoFingerTap()
        flushGestureHUD()

        XCTAssertFalse(requested)
        XCTAssertEqual(manager.hudModel.hud?.primary, "Pause")
        XCTAssertEqual(manager.hudModel.hud?.symbol, "pause.fill")
    }

    func testUnavailableZoomDoesNotChangeStateOrConfirmSuccess() {
        let manager = GestureManager(clock: TestClock())
        manager.isZoomAvailableProvider = { false }
        var scales: [CGFloat] = []
        manager.onZoom = { scales.append($0) }

        manager.applyZoomPublic(fill: true)
        manager.pinchChanged(scale: 1.5, phase: .changed)

        XCTAssertFalse(manager.isZoomFilled)
        XCTAssertTrue(scales.isEmpty)
        XCTAssertNil(manager.hudModel.hud)
        XCTAssertEqual(
            manager.currentCapabilities().zoom,
            .unavailable(.notSupportedOnPlatform)
        )
    }

    func testGestureResetReturnsZoomStateAndDrawableToFit() {
        let manager = GestureManager(clock: TestClock())
        var scales: [CGFloat] = []
        manager.onZoom = { scales.append($0) }
        manager.applyZoomPublic(fill: true)

        manager.reset()

        XCTAssertFalse(manager.isZoomFilled)
        XCTAssertEqual(scales, [1.5, 0.5])
    }

    func testAccessibilityRefreshInvalidatesObservedLeaves() {
        let manager = GestureManager(clock: TestClock())
        var invalidationCount = 0
        let token = manager.objectWillChange.sink { invalidationCount += 1 }

        manager.refreshAccessibilityState()

        XCTAssertEqual(invalidationCount, 1)
        withExtendedLifetime(token) {}
    }

    func testKnownVoiceControlSuppressesChromeAutoHideAndGestureCoach() {
        let state = AssistiveTechnologyState(isVoiceControlRunning: true)

        XCTAssertTrue(state.suppressesAutoHide)
        XCTAssertTrue(state.suppressesCoach)
    }

    func testPictureInPictureFailureHasUserFacingDescription() {
        XCTAssertEqual(
            PlayerKitError.pictureInPictureFailed("The video is not ready.").errorDescription,
            "Picture in Picture couldn’t start."
        )
    }

    func testPictureInPictureRestorationMayCompleteAsynchronously() {
        let manager = PlayerManager.shared
        let original = manager.onPictureInPictureRestoreRequested
        defer { manager.onPictureInPictureRestoreRequested = original }

        var deferredCompletion: ((Bool) -> Void)?
        manager.onPictureInPictureRestoreRequested = { completion in
            deferredCompletion = completion
        }

        var restored: Bool?
        manager.onPictureInPictureRestoreRequested? { restored = $0 }
        XCTAssertNotNil(deferredCompletion)
        deferredCompletion?(true)
        XCTAssertEqual(restored, true)
    }

    #if os(macOS)
    func testMountingPointerHostDoesNotStealFirstResponder() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let existingResponder = PlayerKitFocusProbeView(frame: .zero)
        window.contentView?.addSubview(existingResponder)
        XCTAssertTrue(window.makeFirstResponder(existingResponder))

        window.contentView?.addSubview(PlayerKitPointerHostView(frame: .zero))

        XCTAssertTrue(window.firstResponder === existingResponder)
    }

    // MARK: Mac input, not phone gestures

    private final class MacFakeVolumeBackend: PlayerVolumeControlling {
        var outputVolume: Float = 0.5
        func setOutputVolume(_ value: Float) { outputVolume = value }
    }

    private func pointerEvent(_ type: NSEvent.EventType, clickCount: Int) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: CGPoint(x: 40, y: 40),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        )!
    }

    private func keyEvent(_ keyCode: UInt16, isARepeat: Bool = false) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "f",
            charactersIgnoringModifiers: "f",
            isARepeat: isARepeat,
            keyCode: keyCode
        )!
    }

    /// The rails, the rail HUD, the volume nudge and the VoiceOver volume
    /// actions all hang off this capability; on a Mac it is never available.
    func testMacPlayerOffersNoVolumeGesture() {
        let manager = GestureManager(clock: TestClock())
        let backend = MacFakeVolumeBackend()
        manager.volumeControl.backendProvider = { backend }
        let surface = SurfaceGeometry(size: CGSize(width: 960, height: 540))
        manager.updateSurface(surface)

        let geometry = manager.resolvedGeometry(for: surface)
        XCTAssertEqual(geometry.capabilities.volume, .unavailable(.notSupportedOnPlatform))
        XCTAssertNil(geometry.kind(forSide: .leading), "no speaker rail on the left edge")
        XCTAssertNil(geometry.kind(forSide: .trailing), "no speaker rail on the right edge")

        var configuration = manager.configuration
        configuration.isVolumeGestureEnabled = false
        manager.configuration = configuration
        XCTAssertEqual(manager.currentCapabilities().volume, .unavailable(.disabledByHost))
    }

    /// Drags, trackpad scrolls and pinches go to AppKit's defaults: no scrub, no
    /// scroll volume, no fit/fill, and a scroll reaches the views behind.
    func testMacPointerHostReadsNoDragScrollOrPinch() {
        for selector in [
            #selector(NSView.mouseDragged(with:)),
            #selector(NSView.scrollWheel(with:)),
            #selector(NSView.magnify(with:)),
        ] {
            XCTAssertEqual(
                PlayerKitPointerHostView.instanceMethod(for: selector),
                NSView.instanceMethod(for: selector),
                "\(selector) must not be overridden by the Mac player"
            )
        }
    }

    func testMacArrowKeysLeaveTheVolumeAlone() {
        let manager = GestureManager(clock: TestClock())
        let backend = MacFakeVolumeBackend()
        manager.volumeControl.backendProvider = { backend }
        let host = PlayerKitPointerHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        host.manager = manager

        host.keyDown(with: keyEvent(126))
        host.keyDown(with: keyEvent(125))
        flushGestureHUD()

        XCTAssertEqual(backend.outputVolume, 0.5)
        XCTAssertNil(manager.hudModel.hud, "no volume HUD")
    }

    /// Hidden controls come up one double-click interval after a click, so
    /// the second click of a double-click never lands on a control; a
    /// double-click is full screen, never a ±10 s seek session.
    func testMacClickRevealIsHeldForTheDoubleClickInterval() {
        let clock = TestClock()
        let manager = GestureManager(clock: clock)
        var controlsVisible = false
        var toggles = 0
        var seeks = 0
        manager.areControlsVisibleProvider = { controlsVisible }
        manager.onToggleControls = { toggles += 1 }
        manager.onSeek = { _ in seeks += 1 }
        let host = PlayerKitPointerHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        host.manager = manager

        // A single click on a bare picture shows the controls, after the interval.
        host.mouseDown(with: pointerEvent(.leftMouseDown, clickCount: 1))
        host.mouseUp(with: pointerEvent(.leftMouseUp, clickCount: 1))
        XCTAssertEqual(toggles, 0, "not under a second click that may still come")
        clock.advance(by: NSEvent.doubleClickInterval)
        XCTAssertEqual(toggles, 1)

        // A double-click on a bare picture never brings the controls up.
        toggles = 0
        host.mouseDown(with: pointerEvent(.leftMouseDown, clickCount: 1))
        host.mouseUp(with: pointerEvent(.leftMouseUp, clickCount: 1))
        host.mouseDown(with: pointerEvent(.leftMouseDown, clickCount: 2))
        host.mouseUp(with: pointerEvent(.leftMouseUp, clickCount: 2))
        clock.advance(by: NSEvent.doubleClickInterval * 2)
        XCTAssertEqual(toggles, 0)
        XCTAssertEqual(seeks, 0)
        XCTAssertNil(manager.seekOverlay)

        // Visible controls hide at once: hiding cannot put anything under a click.
        controlsVisible = true
        host.mouseDown(with: pointerEvent(.leftMouseDown, clickCount: 1))
        host.mouseUp(with: pointerEvent(.leftMouseUp, clickCount: 1))
        XCTAssertEqual(toggles, 1)
    }

    /// Full screen obeys the lock like every other action, and a held F does
    /// not bounce in and out of it.
    func testMacFullScreenShortcutsRespectTheLockAndKeyRepeat() {
        let manager = GestureManager(clock: TestClock())
        manager.isLockedProvider = { true }
        let host = PlayerKitPointerHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        host.manager = manager

        host.keyDown(with: keyEvent(3, isARepeat: true))
        flushGestureHUD()
        XCTAssertNil(manager.hudModel.hud, "a repeat of F does nothing at all")

        host.keyDown(with: keyEvent(3))
        flushGestureHUD()
        XCTAssertEqual(manager.hudModel.hud?.symbol, "lock.fill", "a locked player says so")

        let doubleClickManager = GestureManager(clock: TestClock())
        doubleClickManager.isLockedProvider = { true }
        host.manager = doubleClickManager
        host.mouseDown(with: pointerEvent(.leftMouseDown, clickCount: 2))
        host.mouseUp(with: pointerEvent(.leftMouseUp, clickCount: 2))
        flushGestureHUD()
        XCTAssertEqual(doubleClickManager.hudModel.hud?.symbol, "lock.fill")
    }

    func testPlayerKeyboardShortcutsYieldToSystemModifierCommands() {
        XCTAssertTrue(PlayerKitPointerHostView.hasReservedShortcutModifier(.command))
        XCTAssertTrue(PlayerKitPointerHostView.hasReservedShortcutModifier(.control))
        XCTAssertTrue(PlayerKitPointerHostView.hasReservedShortcutModifier(.option))
        XCTAssertFalse(PlayerKitPointerHostView.hasReservedShortcutModifier(.shift))
        XCTAssertFalse(PlayerKitPointerHostView.hasReservedShortcutModifier([]))
    }
    #endif

    #if os(iOS)
    func testVLCPictureInPictureSeekabilityRequiresFiniteSeekableMedia() {
        XCTAssertTrue(
            VLCPlayerDrawableProxy.isFiniteSeekableMedia(
                isSeekable: true,
                durationMilliseconds: 60_000
            )
        )
        XCTAssertFalse(
            VLCPlayerDrawableProxy.isFiniteSeekableMedia(
                isSeekable: false,
                durationMilliseconds: 60_000
            )
        )
        XCTAssertFalse(
            VLCPlayerDrawableProxy.isFiniteSeekableMedia(
                isSeekable: true,
                durationMilliseconds: 0
            )
        )
    }
    #endif

    private func flushGestureHUD() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
}

#if os(macOS)
private final class PlayerKitFocusProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
#endif
