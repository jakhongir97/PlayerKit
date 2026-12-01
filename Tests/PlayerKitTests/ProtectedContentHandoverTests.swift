#if canImport(AppKit) && !canImport(UIKit)
import AppKit
import XCTest
@testable import PlayerKit

/// `PlayerView` keys the rendering subtree on `playerGeneration`, so every player
/// swap makes SwiftUI build a fresh `PlayerKitProtectedContentView` and dismantle
/// the previous one. SwiftUI creates the replacement *before* tearing down what it
/// replaces, so the outgoing host is asked to drop its content while that same
/// player view is already living in the incoming host.
///
/// The old code removed the player view from whatever superview it happened to
/// have, which pulled the video straight back out of the live host and left a
/// `PlayerKitProtectedContentView` showing nothing but its own black backing
/// layer — a black player window with audio playing normally.
@MainActor
final class ProtectedContentHandoverTests: XCTestCase {

    /// The exact SwiftUI ordering: make the new host, then dismantle the old one.
    func testDismantlingTheOutgoingHostLeavesContentInTheIncomingHost() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))

        let outgoing = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        outgoing.setProtectedContentView(content)
        XCTAssertTrue(content.isDescendant(of: outgoing), "precondition: the first host owns the content")

        let incoming = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        incoming.setProtectedContentView(content)
        XCTAssertTrue(content.isDescendant(of: incoming), "the new host adopts the content")

        // SwiftUI now dismantles the host it replaced.
        outgoing.setProtectedContentView(nil)

        XCTAssertTrue(
            content.isDescendant(of: incoming),
            "the outgoing host tore the player view out of the live host — this is the black player"
        )
        XCTAssertEqual(incoming.installedPlayerViews, [content], "the live host must still be rendering the player view")
        XCTAssertTrue(outgoing.installedPlayerViews.isEmpty, "the retired host must not keep the player view")
    }

    /// A layout pass must not let a retired host steal the content back.
    func testLayoutOnARetiredHostDoesNotStealContentBack() {
        let content = NSView(frame: .zero)

        let outgoing = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        outgoing.setProtectedContentView(content)

        let incoming = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        incoming.setProtectedContentView(content)

        outgoing.layoutSubtreeIfNeeded()

        XCTAssertTrue(content.isDescendant(of: incoming), "a stale host must not reclaim the player view")
    }

    /// The ordinary single-host path still installs and still tears down.
    func testSingleHostInstallsAndReleasesContent() {
        let content = NSView(frame: .zero)
        let host = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))

        host.setProtectedContentView(content)
        XCTAssertEqual(host.installedPlayerViews, [content])
        XCTAssertEqual(content.superview, host)

        host.setProtectedContentView(nil)
        XCTAssertTrue(host.installedPlayerViews.isEmpty, "tearing down the only host must release the player view")
        XCTAssertNil(content.superview)
    }

    /// An orphaned player view is recovered on the next layout pass, matching the
    /// self-healing the UIKit branch has always had.
    func testOrphanedContentIsReadoptedOnLayout() {
        let content = NSView(frame: .zero)
        let host = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        host.setProtectedContentView(content)

        content.removeFromSuperview()
        XCTAssertNil(content.superview, "precondition: the player view is orphaned")

        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(content.superview, host, "the host should re-adopt a player view nothing else owns")
    }

    // MARK: - Hosts that are not on screen

    private var openWindows: [NSWindow] = []

    override func tearDown() {
        openWindows.forEach { $0.orderOut(nil) }
        openWindows.removeAll()
        super.tearDown()
    }

    private func makeVisibleWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.sharingType = .readOnly
        window.orderFront(nil)
        openWindows.append(window)
        return window
    }

    private func mount(_ host: PlayerKitProtectedContentView, in window: NSWindow) {
        host.frame = window.contentLayoutRect
        window.contentView?.addSubview(host)
    }

    /// The black player with audio on 2026-12-01: the video layer left every
    /// window a second into playback. A `PlayerView` that SwiftUI kept alive
    /// out of any window still observes the shared manager, is updated with the
    /// new player, and took its view out of the window being watched.
    func testAHostInNoWindowCannotTakeThePictureFromOneOnScreen() {
        let content = NSView(frame: .zero)
        let window = makeVisibleWindow()
        let visible = PlayerKitProtectedContentView(frame: .zero)
        visible.setProtectedContentView(content)
        mount(visible, in: window)
        XCTAssertTrue(window.isVisible, "precondition: the window is on screen")
        XCTAssertEqual(content.superview, visible)

        let stale = PlayerKitProtectedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        stale.setProtectedContentView(content)
        stale.layoutSubtreeIfNeeded()

        XCTAssertEqual(content.superview, visible, "a host in no window took the picture out of the window being watched")
        XCTAssertTrue(content.window === window)
    }

    /// SwiftUI hides a view it is not showing instead of dismantling it.
    func testAHiddenHostCannotTakeThePictureFromOneOnScreen() {
        let content = NSView(frame: .zero)
        let window = makeVisibleWindow()
        let visible = PlayerKitProtectedContentView(frame: .zero)
        visible.setProtectedContentView(content)
        mount(visible, in: window)

        let hidden = PlayerKitProtectedContentView(frame: .zero)
        hidden.isHidden = true
        mount(hidden, in: window)
        hidden.setProtectedContentView(content)

        XCTAssertEqual(content.superview, visible, "a hidden host took the picture from the visible one")
    }

    /// A new player window still takes the picture from the one it replaces.
    func testAHostAttachedToAWindowTakesThePicture() {
        let content = NSView(frame: .zero)
        let oldWindow = makeVisibleWindow()
        let old = PlayerKitProtectedContentView(frame: .zero)
        old.setProtectedContentView(content)
        mount(old, in: oldWindow)

        // SwiftUI makes the new host before it is in a window.
        let incoming = PlayerKitProtectedContentView(frame: .zero)
        incoming.setProtectedContentView(content)
        XCTAssertEqual(content.superview, old, "a host in no window waits")

        mount(incoming, in: makeVisibleWindow())
        XCTAssertEqual(content.superview, incoming, "the host SwiftUI just attached shows the picture")
    }

    /// When the host showing the picture leaves its window, a host still on
    /// screen takes it back instead of the picture staying nowhere.
    func testThePictureReturnsToTheHostOnScreenWhenItsHolderLeavesItsWindow() {
        let content = NSView(frame: .zero)
        let window = makeVisibleWindow()
        let onScreen = PlayerKitProtectedContentView(frame: .zero)
        onScreen.setProtectedContentView(content)
        mount(onScreen, in: window)

        let other = PlayerKitProtectedContentView(frame: .zero)
        other.setProtectedContentView(content)
        mount(other, in: makeVisibleWindow())
        XCTAssertEqual(content.superview, other, "precondition: the last attached host holds the picture")

        other.removeFromSuperview()

        XCTAssertEqual(content.superview, onScreen, "the picture was left in a host no viewer can see")
        XCTAssertTrue(content.window === window)
    }

    /// Hiding the holder hands the picture to a visible host that wants it.
    func testHidingTheHolderHandsThePictureToAVisibleHost() {
        let content = NSView(frame: .zero)
        let window = makeVisibleWindow()
        let visible = PlayerKitProtectedContentView(frame: .zero)
        mount(visible, in: window)
        visible.setProtectedContentView(content)

        let holder = PlayerKitProtectedContentView(frame: .zero)
        mount(holder, in: window)
        holder.setProtectedContentView(content)
        XCTAssertEqual(content.superview, holder, "precondition: the visible host that asked last holds it")

        holder.isHidden = true

        XCTAssertEqual(content.superview, visible)
    }
}
#endif
