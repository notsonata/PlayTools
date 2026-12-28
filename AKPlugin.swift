//
//  MacPlugin.swift
//  AKInterface
//
//  Created by Isaac Marovitz on 13/09/2022.
//

import AppKit
import CoreGraphics
import Foundation

// Add a lightweight struct so we can decode only the flag we care about
private struct AKAppSettingsData: Codable {
    var hideTitleBar: Bool?
    var floatingWindow: Bool?
    var resolution: Int?
    var resizableAspectRatioWidth: Int?
    var resizableAspectRatioHeight: Int?
}

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
class AKPlugin: NSObject, Plugin {
    required override init() {
        super.init()
        if let window = NSApplication.shared.windows.first {
            window.styleMask.insert([.resizable])
            window.collectionBehavior = [.fullScreenPrimary, .managed, .participatesInCycle]
            window.isMovable = true
            window.isMovableByWindowBackground = true

            if self.hideTitleBarSetting == true {
                window.styleMask.insert([.fullSizeContentView])
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.toolbar = nil
                window.title = ""
            }

            if self.floatingWindowSetting == true {
                window.level = .floating
            }

            if let aspectRatio = self.aspectRatioSetting {
                window.contentAspectRatio = aspectRatio
            }

            NSWindow.allowsAutomaticWindowTabbing = true
        }

        // Apply the same appearance rules to any subsequent windows that may be created
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main) { notif in
                guard let win = notif.object as? NSWindow else { return }
                win.styleMask.insert([.resizable])

                if self.hideTitleBarSetting == true {
                    win.styleMask.insert([.fullSizeContentView])
                    win.titlebarAppearsTransparent = true
                    win.titleVisibility = .hidden
                    win.toolbar = nil
                    win.title = ""
                }

                if self.floatingWindowSetting == true {
                    win.level = .floating
                }

                if let aspectRatio = self.aspectRatioSetting {
                    win.contentAspectRatio = aspectRatio
                }
        }
        observeCaptureWatchdogLifecycle()
        // A closed game window can stay alive: forget it, so the window hosting the game now is found again
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil,
                                               queue: .main) { notif in
            if let window = notif.object as? NSWindow, window === self.trackedGameWindow {
                self.trackedGameWindow = nil
            }
        }
    }

    var screenCount: Int {
        NSScreen.screens.count
    }

    var mousePoint: CGPoint {
        gameGeometry().mouse
    }

    var windowFrame: CGRect {
        gameGeometry().frame
    }

    var pointerInWindow: CGRect {
        let geometry = gameGeometry()
        return CGRect(origin: geometry.mouse, size: geometry.frame.size)
    }

    /// The game window's pointer location and frame as last seen on the main thread. The touch queue (a scroll
    /// drag) reads these too, and AppKit windows belong to the main thread, so it gets this copy.
    private let geometryLock = NSLock()
    private var geometrySnapshot = (mouse: CGPoint(), frame: CGRect())

    private func gameGeometry() -> (mouse: CGPoint, frame: CGRect) {
        if Thread.isMainThread {
            snapshotGeometry()
        }
        geometryLock.lock()
        defer { geometryLock.unlock() }
        return geometrySnapshot
    }

    /// Main thread only: before input is passed on, so what the touch queue reads for it is current
    private func snapshotGeometry() {
        let window = gameWindow
        let geometry = (mouse: window?.mouseLocationOutsideOfEventStream ?? CGPoint(), frame: window?.frame ?? CGRect())
        geometryLock.lock()
        geometrySnapshot = geometry
        geometryLock.unlock()
    }

    /// The game's own window, the one hosting its UIKit scene: remembered, so another window of the game
    /// taking key focus or coming first in the window list doesn't move the capture, the warp or press
    /// tracking to it. Forgotten when it closes. Main thread only, where the window list belongs.
    private weak var trackedGameWindow: NSWindow?
    private var gameWindow: NSWindow? {
        guard Thread.isMainThread else { return trackedGameWindow }
        if let window = trackedGameWindow {
            return window
        }
        if let host = Self.gameSceneHost() {
            trackedGameWindow = host
            return host
        }
        // No scene window yet (at launch) or none recognised: the first window, as before, not remembered
        return NSApplication.shared.windows.first
    }

    /// The window hosting the game's UIKit scene: the main window if it hosts one, or else the largest that
    /// does. Panels, sheets, child windows and closed windows never do.
    private static func gameSceneHost() -> NSWindow? {
        let hosts = NSApplication.shared.windows.filter { window in
            guard !(window is NSPanel), window.parent == nil, window.sheetParent == nil,
                  window.isVisible || window.isMiniaturized,
                  let content = window.contentView else { return false }
            let views = [content] + content.subviews
            return isSceneClass(window) || views.contains(where: isSceneClass)
        }
        if let main = NSApplication.shared.mainWindow, hosts.contains(main) {
            return main
        }
        return hosts.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// UIKit's own window and scene views on the Mac (UINSWindow, UINSSceneView and the like)
    private static func isSceneClass(_ object: NSObject) -> Bool {
        NSStringFromClass(type(of: object)).hasPrefix("UINS")
    }

    func isGameWindow(_ window: NSObject?) -> Bool {
        guard let window = window else { return false }
        return window === gameWindow
    }

    var isMainScreenEqualToFirst: Bool {
        return NSScreen.main == NSScreen.screens.first
    }

    var mainScreenFrame: CGRect {
        return NSScreen.main!.frame as CGRect
    }

    var isFullscreen: Bool {
        NSApplication.shared.windows.first!.styleMask.contains(.fullScreen)
    }

    var cmdPressed: Bool = false
    /// Only read and changed on the main thread, like the capture watchdog that depends on it
    var cursorHideLevel = 0
    func hideCursor() {
        onMainThread {
            NSCursor.hide()
            self.cursorHideLevel += 1
            // A hide queued from the touch queue can run after focus went elsewhere: then the mouse is
            // left alone, and the watchdog captures it when the game is active again
            guard self.gameHasFocus else { return }
            self.captureCursor()
            self.startCaptureWatchdog()
        }
    }

    /// Draggable buttons hide and show the cursor from the touch queue. AppKit and the capture state belong
    /// to the main thread, so those calls are queued there, in the order they were made; calls already on
    /// the main thread run at once, so nothing waits on the main thread and nothing can deadlock.
    private func onMainThread(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func hideCursorMove() {
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    func warpCursor() {
        guard let firstScreen = NSScreen.screens.first else {return}
        let frame = windowFrame
        // Convert from NS coordinates to CG coordinates
        CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: firstScreen.frame.height - frame.midY))
        // A warp freezes local mouse input for a quarter of a second. The warp takes no event source, so
        // setting a source's suppression interval doesn't reach it; re-associating the mouse with the
        // cursor right after the warp is what ends the freeze. A hidden cursor is then captured again.
        CGAssociateMouseAndMouseCursorPosition(1)
        if cursorHideLevel > 0 {
            CGAssociateMouseAndMouseCursorPosition(0)
        }
    }

    func unhideCursor() {
        onMainThread {
            NSCursor.unhide()
            self.cursorHideLevel -= 1
            if self.cursorHideLevel <= 0 {
                self.stopCaptureWatchdog()
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
    }

    // MARK: - Keeping the hidden cursor captured
    // Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0

    /// macOS, or a game changing its own pointer lock on a click, can reconnect the hidden cursor to the
    /// mouse without telling us. The cursor then wanders off the window and mouse look stops until the
    /// pointer is shown and hidden again. While the cursor is hidden, this checks every frame that it's
    /// still parked at the window centre and captures it again if not.
    private var captureWatchdog: Timer?
    private var captureWatchdogTicks = 0
    private var nextCaptureRepair: UInt64 = 0

    private func captureCursor() {
        CGAssociateMouseAndMouseCursorPosition(0)
        warpCursor()
        nextCaptureRepair = DispatchTime.now().uptimeNanoseconds + 100_000_000
    }

    private func startCaptureWatchdog() {
        guard cursorHideLevel > 0, captureWatchdog == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.holdCursorCapture()
        }
        timer.tolerance = 0.004
        // Common modes: also while a menu or the window's controls track the mouse
        RunLoop.main.add(timer, forMode: .common)
        captureWatchdog = timer
    }

    private func stopCaptureWatchdog() {
        captureWatchdog?.invalidate()
        captureWatchdog = nil
    }

    /// Whether the game is the active app and its window is key, so capturing the mouse is wanted
    private var gameHasFocus: Bool {
        NSApplication.shared.isActive && (gameWindow?.isKeyWindow ?? false)
    }

    private func holdCursorCapture() {
        guard cursorHideLevel > 0, gameHasFocus, let window = gameWindow else {
            // Paused until the game is active again (see observeCaptureWatchdogLifecycle)
            stopCaptureWatchdog()
            return
        }
        if window.inLiveResize {
            return
        }
        captureWatchdogTicks &+= 1
        let cursor = NSEvent.mouseLocation
        let frame = window.frame
        let offX = abs(cursor.x - frame.midX)
        let offY = abs(cursor.y - frame.midY)
        if offX <= 2 && offY <= 2 {
            // Still parked: re-assert the capture a few times a second anyway
            if captureWatchdogTicks % 10 == 0 {
                CGAssociateMouseAndMouseCursorPosition(0)
            }
            return
        }
        // Moved: capture and centre it again, at most ten times a second if macOS refuses
        guard DispatchTime.now().uptimeNanoseconds >= nextCaptureRepair else { return }
        captureCursor()
    }

    /// A click is when a game tends to change its own pointer lock: re-assert the capture right after
    /// the click is handled instead of waiting for the next check.
    private func reassertCaptureSoon() {
        guard cursorHideLevel > 0 else { return }
        DispatchQueue.main.async {
            // The click may have shown the cursor or moved focus away by now: then leave the mouse alone
            guard self.cursorHideLevel > 0, self.gameHasFocus else { return }
            CGAssociateMouseAndMouseCursorPosition(0)
            self.holdCursorCapture()
        }
    }

    private func observeCaptureWatchdogLifecycle() {
        let centre = NotificationCenter.default
        centre.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                           queue: .main) { _ in
            self.startCaptureWatchdog()
        }
        centre.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { notif in
            // Another window of the game becoming key doesn't get the capture
            guard self.isGameWindow(notif.object as? NSObject) else { return }
            self.startCaptureWatchdog()
        }
        // Focus went elsewhere: give the mouse back to the cursor, so the other app can use it
        centre.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                           queue: .main) { _ in
            self.releaseCapture()
        }
        centre.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { notif in
            guard self.isGameWindow(notif.object as? NSObject) else { return }
            self.releaseCapture()
        }
        centre.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                           queue: .main) { _ in
            self.stopCaptureWatchdog()
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    private func releaseCapture() {
        stopCaptureWatchdog()
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    func terminateApplication() {
        NSApplication.shared.terminate(self)
    }

    private var modifierFlag: UInt = 0
    /// Keys whose press reached the keymap and haven't been released yet
    private var keysDown = Set<UInt16>()

    /// Command shortcuts that belong to PlayTools' own menu: K, Delete, Up, Down, D, period, [, ], B, J, L
    private static let playToolsShortcutKeys: Set<UInt16> = [40, 51, 126, 125, 2, 47, 33, 30, 11, 38, 37]
    private let quitGuard = AKQuitGuard()
    private let screenCapture = AKScreenCapture()

    func captureWindow(maxWidth: Int, completion: @escaping (CGImage?) -> Void) {
        screenCapture.capture(maxWidth: maxWidth, completion: completion)
    }

    var screenCaptureAllowed: Bool {
        screenCapture.allowed
    }

    func requestScreenCaptureAccess() {
        screenCapture.requestAccess { _ in }
    }

    func requestScreenCaptureAccessWithCompletion(_ completion: @escaping (Bool) -> Void) {
        screenCapture.requestAccess(completion: completion)
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    func setupKeyboard(keyboard: @escaping (UInt16, Bool, Bool, Bool) -> Bool,
                       swapMode: @escaping () -> Bool) {
        func checkCmd(modifier: NSEvent.ModifierFlags) -> Bool {
            if modifier.contains(.command) {
                self.cmdPressed = true
                return true
            } else if self.cmdPressed {
                self.cmdPressed = false
            }
            return false
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            if checkCmd(modifier: event.modifierFlags) {
                // Command-Q and Command-W (which closes the only window, so it quits too) only quit
                // when held. The key still reaches the game if it's mapped.
                if AKQuitGuard.guards(event.keyCode) {
                    self.quitGuard.keyDown(event.keyCode, isRepeat: event.isARepeat)
                    if keyboard(event.keyCode, true, event.isARepeat, event.modifierFlags.contains(.control)) {
                        self.keysDown.insert(event.keyCode)
                    }
                    return nil
                }
                // Holding Command (for example to show the pointer) shouldn't turn game keys into
                // menu shortcuts. Mapped keys still go to the game; PlayTools' own shortcuts and
                // Command-Shift combinations still reach the menu.
                if event.modifierFlags.contains(.shift)
                    || AKPlugin.playToolsShortcutKeys.contains(event.keyCode) {
                    return event
                }
                if keyboard(event.keyCode, true, event.isARepeat, event.modifierFlags.contains(.control)) {
                    self.keysDown.insert(event.keyCode)
                    return nil
                }
                return event
            }
            self.keysDown.insert(event.keyCode)
            let consumed = keyboard(event.keyCode, true, event.isARepeat,
                                    event.modifierFlags.contains(.control))
            if consumed {
                return nil
            }
            return event
        })
        NSEvent.addLocalMonitorForEvents(matching: .keyUp, handler: { event in
            self.quitGuard.keyUp(event.keyCode)
            let wasDown = self.keysDown.remove(event.keyCode) != nil
            if checkCmd(modifier: event.modifierFlags) {
                // Release keys that were pressed before Command went down, so they don't stay stuck
                if wasDown, keyboard(event.keyCode, false, false, event.modifierFlags.contains(.control)) {
                    return nil
                }
                return event
            }
            let consumed = keyboard(event.keyCode, false, false,
                                    event.modifierFlags.contains(.control))
            if consumed {
                return nil
            }
            return event
        })
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            if !event.modifierFlags.contains(.command) {
                self.quitGuard.commandReleased()
            }
            if checkCmd(modifier: event.modifierFlags) {
                return event
            }
            let pressed = self.modifierFlag < event.modifierFlags.rawValue
            let changed = self.modifierFlag ^ event.modifierFlags.rawValue
            self.modifierFlag = event.modifierFlags.rawValue
            let changedFlags = NSEvent.ModifierFlags(rawValue: changed)
            if pressed && changedFlags.contains(.option) {
                if swapMode() {
                    return nil
                }
                return event
            }
            let consumed = keyboard(event.keyCode, pressed, false,
                                    event.modifierFlags.contains(.control))
            if consumed {
                return nil
            }
            return event
        })
    }

    func setupMouseMoved(_ mouseMoved: @escaping (CGFloat, CGFloat) -> Bool) {
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .otherMouseDragged, .rightMouseDragged]
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            self.snapshotGeometry()
            let consumed = mouseMoved(event.deltaX, event.deltaY)
            if consumed {
                return nil
            }
            return event
        })
        // transpass mouse moved event when no button pressed, for traffic light button to light up
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { event in
            self.snapshotGeometry()
            _ = mouseMoved(event.deltaX, event.deltaY)
            return event
        })
    }

    func setupMouseButton(left: Bool, right: Bool, _ consumed: @escaping (Int, Bool) -> Bool) {
        let downType: NSEvent.EventTypeMask = left ? .leftMouseDown : right ? .rightMouseDown : .otherMouseDown
        let upType: NSEvent.EventTypeMask = left ? .leftMouseUp : right ? .rightMouseUp : .otherMouseUp

        // Helper to detect whether the event is inside any of the window "traffic-light" buttons
        func isInTrafficLightArea(_ event: NSEvent) -> Bool {
            if self.hideTitleBarSetting == false {
                return false
            }
            guard let win = event.window else { return false }
            let pointInWindow = event.locationInWindow
            let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton, .fullScreenButton]
            for type in buttonTypes {
                if let button = win.standardWindowButton(type) {
                    let localPoint = button.convert(pointInWindow, from: nil) // convert from window coords
                    if button.bounds.contains(localPoint) {
                        return true
                    }
                }
            }
            return false
        }

        // Buttons whose latest press went through press tracking. A press that bypasses it (window buttons,
        // title bar, another window) makes its release bypass it too, so the release can't reach a record
        // left by an earlier press whose release was never seen. Main thread only, like these monitors.
        var trackedPresses = Set<Int>()

        NSEvent.addLocalMonitorForEvents(matching: downType, handler: { event in
            // A tracked press whose release was never seen lets go of what it still holds in the keymap now,
            // even if this press bypasses tracking and goes to AppKit as it is
            if trackedPresses.remove(event.buttonNumber) != nil { _ = consumed(event.buttonNumber, false) }
            // Always allow clicks on the window traffic-light buttons to pass through
            if isInTrafficLightArea(event) {
                return event
            }

            // Detect double-clicks on the title-bar area (respecting system preference)

            if left && event.clickCount == 2, self.hideTitleBarSetting, let win = event.window {
                let contentRect = win.contentLayoutRect
                // Title-bar area is the region above contentLayoutRect
                if event.locationInWindow.y > contentRect.maxY {
                    win.performZoom(nil)
                    return nil
                }
            }

            // For traffic light buttons when fullscreen
            if !self.isGameWindow(event.window) {
                return event
            }
            self.reassertCaptureSoon()
            trackedPresses.insert(event.buttonNumber)
            if consumed(event.buttonNumber, true) {
                return nil
            }
            return event
        })
        NSEvent.addLocalMonitorForEvents(matching: upType, handler: { event in
            // Every release of a tracked press goes through press tracking, so a mapped press lets go even
            // when released over the traffic-light buttons
            let swallow = trackedPresses.remove(event.buttonNumber) != nil && consumed(event.buttonNumber, false)
            // Always allow releases on the traffic-light buttons to pass through
            if isInTrafficLightArea(event) {
                return event
            }
            self.reassertCaptureSoon()
            return swallow ? nil : event
        })
    }

    func setupScrollWheel(_ onMoved: @escaping (CGFloat, CGFloat) -> Bool) {
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.scrollWheel, handler: { event in
            var deltaX = event.scrollingDeltaX, deltaY = event.scrollingDeltaY
            if !event.hasPreciseScrollingDeltas {
                deltaX *= 16
                deltaY *= 16
            }
            // A scroll drag reads the pointer from the touch queue
            self.snapshotGeometry()
            let consumed = onMoved(deltaX, deltaY)
            if consumed {
                return nil
            }
            return event
        })
    }

    func urlForApplicationWithBundleIdentifier(_ value: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: value)
    }

    func setMenuBarVisible(_ visible: Bool) {
        NSMenu.setMenuBarVisible(visible)
    }

    /// Convenience instance property that exposes the cached static preference.
    private var hideTitleBarSetting: Bool { Self.akAppSettingsData?.hideTitleBar ?? false }
    private var floatingWindowSetting: Bool { Self.akAppSettingsData?.floatingWindow ?? false }
    private var aspectRatioSetting: NSSize? {
        guard Self.akAppSettingsData?.resolution == 6 else {
            return nil
        }
        let width = Self.akAppSettingsData?.resizableAspectRatioWidth ?? 0
        let height = Self.akAppSettingsData?.resizableAspectRatioHeight ?? 0
        guard width > 0 && height > 0 else {
            return nil
        }
        return NSSize(width: width, height: height)
    }

    fileprivate static var akAppSettingsData: AKAppSettingsData? = {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? ""
        let settingsURL = URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Containers/io.playcover.PlayCover")
            .appendingPathComponent("App Settings")
            .appendingPathComponent("\(bundleIdentifier).plist")
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? PropertyListDecoder().decode(AKAppSettingsData.self, from: data) else {
            return nil
        }
        return decoded
    }()
}
