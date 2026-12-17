//
//  AKScreenCapture.swift
//  AKInterface
//
//  Captures the game's own window, for keymap auto-switching and editor snapshots.
//
//  PlayCover does the capturing when it's running: macOS grants Screen Recording per app, so this
//  way only PlayCover needs it, and every game can use it. The game asks over distributed
//  notifications and PlayCover writes the picture into its own folder, which games can read.
//  Without PlayCover the game captures itself, which needs its own permission.
//

import AppKit
import ImageIO
import ScreenCaptureKit

final class AKScreenCapture {
    // Must match PlayCover's GameScreenCapture
    private static let pingName = Notification.Name("io.playcover.PlayTools.capture.ping")
    private static let pongName = Notification.Name("io.playcover.PlayTools.capture.pong")
    private static let requestName = Notification.Name("io.playcover.PlayTools.capture.request")
    private static let doneName = Notification.Name("io.playcover.PlayTools.capture.done")
    private static let requestAccessName = Notification.Name("io.playcover.PlayTools.capture.requestAccess")
    private static let folder = URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Containers/io.playcover.PlayCover")
        .appendingPathComponent("Capture", isDirectory: true)
    private static let timeout: TimeInterval = 2

    private let center = DistributedNotificationCenter.default()
    private let pid = ProcessInfo.processInfo.processIdentifier
    /// PlayCover answered and has Screen Recording permission
    private(set) var playCoverCanCapture = false
    /// PlayCover is running and answered, with or without permission
    private(set) var playCoverAnswered = false
    private var lastPing = Date.distantPast
    private var requestCounter = 0
    private var pending: [Int: (Bool) -> Void] = [:]

    /// The game window found last time, so the window list isn't fetched on every capture
    private var cachedWindow: AnyObject?
    private var cachedWindowID: CGWindowID = 0

    init() {
        center.addObserver(forName: AKScreenCapture.pongName, object: nil, queue: .main) { [weak self] note in
            guard let self = self, let parts = AKScreenCapture.parts(note, count: 2),
                  parts[0] == "\(self.pid)" else { return }
            self.playCoverAnswered = true
            self.playCoverCanCapture = parts[1] == "allowed"
        }
        center.addObserver(forName: AKScreenCapture.doneName, object: nil, queue: .main) { [weak self] note in
            guard let self = self, let parts = AKScreenCapture.parts(note, count: 3),
                  parts[0] == "\(self.pid)", let request = Int(parts[1]) else { return }
            self.pending.removeValue(forKey: request)?(parts[2] == "ok")
        }
        askPlayCover()
    }

    /// Whether a capture can work: through PlayCover, or with this game's own permission
    var allowed: Bool {
        if playCoverCanCapture || CGPreflightScreenCaptureAccess() {
            return true
        }
        // Permission may have been given since: check again now and then
        if Date().timeIntervalSince(lastPing) > 5 {
            askPlayCover()
        }
        return false
    }

    /// Asks for permission: PlayCover's if it's running, so every game can use it, otherwise this game's
    func requestAccess() {
        if playCoverAnswered {
            center.postNotificationName(AKScreenCapture.requestAccessName, object: "\(pid)", userInfo: nil,
                                        deliverImmediately: true)
            return
        }
        CGRequestScreenCaptureAccess()
        // Newer macOS versions show the prompt when ScreenCaptureKit is first used, so use it once too
        if #available(macOS 14.0, *) {
            Task {
                _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
        }
    }

    /// Asks PlayCover whether it can capture. The answer arrives as a pong.
    func askPlayCover() {
        lastPing = Date()
        center.postNotificationName(AKScreenCapture.pingName, object: "\(pid)", userInfo: nil,
                                    deliverImmediately: true)
    }

    /// Captures the game window's content area (no title bar), scaled to at most `maxWidth` pixels
    /// wide. 0 means full resolution. Calls back on any thread, with nil if capturing isn't possible.
    func capture(maxWidth: Int, completion: @escaping (CGImage?) -> Void) {
        DispatchQueue.main.async {
            guard let window = AKScreenCapture.gameWindow(), window.frame.width > 0, window.frame.height > 0 else {
                completion(nil)
                return
            }
            let frame = window.frame
            let content = window.contentLayoutRect
            let fullWidth = Int(frame.width * window.backingScaleFactor)
            let width = max(maxWidth > 0 ? min(maxWidth, fullWidth) : fullWidth, 1)
            let height = max(Int(CGFloat(width) * frame.height / frame.width), 1)
            let windowID = CGWindowID(window.windowNumber)
            let finish: (CGImage?) -> Void = { image in
                completion(image.flatMap { AKScreenCapture.crop($0, frame: frame, content: content) })
            }

            if self.playCoverCanCapture {
                self.captureThroughPlayCover(windowID: windowID, width: width, height: height) { image in
                    if let image = image {
                        finish(image)
                    } else {
                        // PlayCover quit or lost permission: ask again for next time, and try directly now
                        self.playCoverCanCapture = false
                        self.askPlayCover()
                        self.captureDirectly(windowID: windowID, width: width, height: height, completion: finish)
                    }
                }
            } else {
                self.captureDirectly(windowID: windowID, width: width, height: height, completion: finish)
            }
        }
    }

    // MARK: - Through PlayCover

    private func captureThroughPlayCover(windowID: CGWindowID, width: Int, height: Int,
                                         completion: @escaping (CGImage?) -> Void) {
        requestCounter += 1
        let request = requestCounter
        let file = AKScreenCapture.folder.appendingPathComponent("\(pid)-\(request).png")
        pending[request] = { succeeded in
            // Read and decode the whole picture before the file goes: images load lazily, and one
            // decoded after its file is deleted comes out empty
            var image: CGImage?
            if succeeded, let data = try? Data(contentsOf: file),
               let source = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            try? FileManager.default.removeItem(at: file)
            completion(image)
        }
        center.postNotificationName(AKScreenCapture.requestName,
                                    object: "\(pid):\(windowID):\(width):\(height):\(request)",
                                    userInfo: nil, deliverImmediately: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + AKScreenCapture.timeout) {
            self.pending.removeValue(forKey: request)?(false)
        }
    }

    private static func parts(_ note: Notification, count: Int) -> [String]? {
        guard let text = note.object as? String else { return nil }
        let parts = text.split(separator: ":").map(String.init)
        return parts.count == count ? parts : nil
    }

    // MARK: - Directly

    private func captureDirectly(windowID: CGWindowID, width: Int, height: Int,
                                 completion: @escaping (CGImage?) -> Void) {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else {
            completion(nil)
            return
        }
        Task {
            completion(await self.screenshot(windowID: windowID, width: width, height: height))
        }
    }

    @available(macOS 14.0, *)
    private func screenshot(windowID: CGWindowID, width: Int, height: Int) async -> CGImage? {
        guard let scWindow = await findWindow(windowID) else { return nil }
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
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

    // MARK: - Window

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
