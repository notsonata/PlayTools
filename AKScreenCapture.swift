//
//  AKScreenCapture.swift
//  AKInterface
//
//  Captures the game's own window, for keymap auto-switching and editor snapshots.
//  Uses ScreenCaptureKit, so macOS asks for Screen Recording permission the first time.
//

import AppKit
import ScreenCaptureKit

final class AKScreenCapture {
    /// The game window found last time, so the window list isn't fetched on every capture
    private var cachedWindow: AnyObject?
    private var cachedWindowID: CGWindowID = 0

    /// Captures the game window's content area (no title bar), scaled to at most `maxWidth` pixels
    /// wide. 0 means full resolution. Calls back on any thread, with nil if capturing isn't possible.
    func capture(maxWidth: Int, completion: @escaping (CGImage?) -> Void) {
        guard #available(macOS 14.0, *) else {
            completion(nil)
            return
        }
        DispatchQueue.main.async {
            guard let window = AKScreenCapture.gameWindow() else {
                completion(nil)
                return
            }
            let windowID = CGWindowID(window.windowNumber)
            let frame = window.frame
            let content = window.contentLayoutRect
            let scale = window.backingScaleFactor
            Task {
                let image = await self.captureImage(windowID: windowID, frame: frame, scale: scale,
                                                    maxWidth: maxWidth)
                completion(image.flatMap { AKScreenCapture.crop($0, frame: frame, content: content) })
            }
        }
    }

    @available(macOS 14.0, *)
    private func captureImage(windowID: CGWindowID, frame: CGRect, scale: CGFloat,
                              maxWidth: Int) async -> CGImage? {
        guard frame.width > 0, frame.height > 0,
              let scWindow = await findWindow(windowID) else { return nil }
        let fullWidth = Int(frame.width * scale)
        let width = maxWidth > 0 ? min(maxWidth, fullWidth) : fullWidth
        let config = SCStreamConfiguration()
        config.width = max(width, 1)
        config.height = max(Int(CGFloat(width) * frame.height / frame.width), 1)
        config.showsCursor = false
        config.scalesToFit = true
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    @available(macOS 14.0, *)
    private func findWindow(_ windowID: CGWindowID) async -> SCWindow? {
        if windowID == cachedWindowID, let window = cachedWindow as? SCWindow {
            return window
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true) else { return nil }
        let window = content.windows.first { $0.windowID == windowID }
        cachedWindow = window
        cachedWindowID = window == nil ? 0 : windowID
        return window
    }

    /// The window the game draws in: the key window, or the biggest visible one
    private static func gameWindow() -> NSWindow? {
        let app = NSApplication.shared
        if let key = app.keyWindow, !(key is NSPanel) {
            return key
        }
        if let main = app.mainWindow {
            return main
        }
        return app.windows
            .filter { $0.isVisible && !($0 is NSPanel) }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Cuts the title bar off, so the image matches what the game's own views cover
    private static func crop(_ image: CGImage, frame: CGRect, content: CGRect) -> CGImage? {
        guard content.width > 0, content.height > 0,
              content.width < frame.width - 0.5 || content.height < frame.height - 0.5 else {
            return image
        }
        let scaleX = CGFloat(image.width) / frame.width
        let scaleY = CGFloat(image.height) / frame.height
        // Window coordinates start at the bottom left, image coordinates at the top left
        let rect = CGRect(x: content.minX * scaleX,
                          y: (frame.height - content.maxY) * scaleY,
                          width: content.width * scaleX,
                          height: content.height * scaleY).integral
        return image.cropping(to: rect) ?? image
    }
}
