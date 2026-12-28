//
//  Plugin.swift
//  PlayTools
//
//  Created by Isaac Marovitz on 13/09/2022.
//

import CoreGraphics
import Foundation

@objc(Plugin)
public protocol Plugin: NSObjectProtocol {
    init()

    var screenCount: Int { get }
    var mousePoint: CGPoint { get }
    var windowFrame: CGRect { get }
    /// The pointer in the game window (origin) and the window's size, read together so they agree.
    /// Optional: an older plugin doesn't have it, so call it through `AKInterface.pointerInWindow`.
    @objc optional var pointerInWindow: CGRect { get }
    var mainScreenFrame: CGRect { get }
    var isMainScreenEqualToFirst: Bool { get }
    var isFullscreen: Bool { get }
    var cmdPressed: Bool { get }

    func hideCursor()
    func hideCursorMove()
    func warpCursor()
    /// Whether this is the game's own window, which owns the cursor capture and the mapped presses,
    /// whichever window is key now. Optional: an older plugin doesn't have it, so call it through
    /// `AKInterface.isGameWindow`, which falls back to the app's first window.
    @objc optional func isGameWindow(_ window: NSObject?) -> Bool
    func unhideCursor()
    func terminateApplication()
    func setupKeyboard(keyboard: @escaping (UInt16, Bool, Bool, Bool) -> Bool,
                       swapMode: @escaping () -> Bool)
    func setupMouseMoved(_ mouseMoved: @escaping (CGFloat, CGFloat) -> Bool)
    func setupMouseButton(left: Bool, right: Bool, _ consumed: @escaping (Int, Bool) -> Bool)
    func setupScrollWheel(_ onMoved: @escaping (CGFloat, CGFloat) -> Bool)
    func urlForApplicationWithBundleIdentifier(_ value: String) -> URL?
    func setMenuBarVisible(_ value: Bool)
    /// Captures the game window's content, at most `maxWidth` pixels wide (0 for full size).
    /// Calls back on any thread, with nil if Screen Recording isn't allowed.
    func captureWindow(maxWidth: Int, completion: @escaping (CGImage?) -> Void)
    /// Whether this game may capture the screen (Screen Recording permission)
    var screenCaptureAllowed: Bool { get }
    /// Asks for Screen Recording permission, without saying how it went. Kept for plugins and
    /// frameworks from other builds: call `AKInterface.requestScreenCaptureAccess` instead.
    func requestScreenCaptureAccess()
    /// Asks for Screen Recording permission: through PlayCover's setup screen when PlayCover answers,
    /// otherwise once per session from macOS for the game itself. Calls back on the main thread with
    /// true when PlayCover took the request or nothing could be asked, so no hint should show.
    /// Optional: an older plugin doesn't have it, so call it through `AKInterface`.
    @objc optional func requestScreenCaptureAccessWithCompletion(_ completion: @escaping (Bool) -> Void)
}
