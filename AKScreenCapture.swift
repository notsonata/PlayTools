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

    /// How long to wait for PlayCover to answer before the game asks for permission itself
    private static let answerWait: TimeInterval = 1.5

    private let center = DistributedNotificationCenter.default()
    private let pid = ProcessInfo.processInfo.processIdentifier
    /// PlayCover answered and has Screen Recording permission
    private(set) var playCoverCanCapture = false
    private var lastPing = Date.distantPast
    /// Waiting for PlayCover to answer a ping. Main thread only.
    private var pings = PingWaiters()
    /// The game asked macOS for its own permission once this session: never again
    private var askedForOwnAccess = false
    private var requestCounter = 0
    private var pending: [Int: (Bool) -> Void] = [:]

    /// The game window found last time, so the window list isn't fetched on every capture
    private var cachedWindow: AnyObject?
    private var cachedWindowID: CGWindowID = 0

    init() {
        center.addObserver(forName: AKScreenCapture.pongName, object: nil, queue: .main) { [weak self] note in
            guard let self = self, let text = note.object as? String,
                  let answer = self.pings.answer(text, pid: self.pid) else { return }
            // "allowed", "denied", or "unavailable" where PlayCover can't capture games at all
            if let status = answer.status {
                self.playCoverCanCapture = status == "allowed"
            }
            answer.waiter?(true)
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

    /// Asks for permission. PlayCover's setup screen asks when PlayCover answers, so every game can use
    /// its permission. Only if PlayCover doesn't answer at all does the game ask macOS for its own, and
    /// only once per session. Calls back on the main thread with true when PlayCover took the request,
    /// or nothing could be asked: the caller then shows no hint of its own.
    func requestAccess(completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            // Capturing needs ScreenCaptureKit's macOS 14 API, so permission can't help before that
            guard #available(macOS 14.0, *) else {
                completion(true)
                return
            }
            self.waitForPlayCover { answered in
                if answered {
                    self.center.postNotificationName(AKScreenCapture.requestAccessName, object: "\(self.pid)",
                                                     userInfo: nil, deliverImmediately: true)
                    completion(true)
                    return
                }
                if !self.askedForOwnAccess {
                    self.askedForOwnAccess = true
                    self.askForOwnAccess()
                }
                completion(false)
            }
        }
    }

    @available(macOS 14.0, *)
    private func askForOwnAccess() {
        CGRequestScreenCaptureAccess()
        // Newer macOS versions show the prompt when ScreenCaptureKit is first used, so use it once too
        Task {
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    }

    /// Pings PlayCover and calls back on the main thread: true once it answers, false if it doesn't
    /// within `answerWait`. Only an answer to this ping counts, not an older one. Main thread only.
    private func waitForPlayCover(_ completion: @escaping (Bool) -> Void) {
        let ping = pings.add(completion)
        sendPing(ping)
        DispatchQueue.main.asyncAfter(deadline: .now() + AKScreenCapture.answerWait) {
            self.pings.timeOut(ping)?(false)
        }
    }

    /// Asks PlayCover whether it can capture. The answer arrives as a pong.
    func askPlayCover() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.askPlayCover() }
            return
        }
        sendPing(pings.newPing())
    }

    /// "pid:ping", which PlayCover echoes in its answer. A PlayCover from before numbered pings
    /// doesn't echo the number, so the game treats it as not answering and asks for its own permission.
    private func sendPing(_ ping: Int) {
        lastPing = Date()
        center.postNotificationName(AKScreenCapture.pingName, object: "\(pid):\(ping)", userInfo: nil,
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
                        // Answers to pings sent before now can't undo this
                        self.playCoverCanCapture = false
                        self.pings.captureFailed()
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

/// Matches PlayCover's answers ("pongs") to the pings they answer. Main thread only.
/// A pong is "pid:ping:status" and answers only its own ping, so a late answer to an older ping
/// can't vouch for PlayCover now. Pongs without a ping number, from a PlayCover from before numbered
/// pings, are ignored. A status counts only if its ping is newer than the last status that counted,
/// or than the last capture failure, so a late pong can't undo a newer answer.
struct PingWaiters {
    private var lastPing = 0
    private var waiters: [Int: (Bool) -> Void] = [:]
    /// The ping whose answer set the status last. Pings up to it are too old to change it.
    private var lastApplied = 0

    mutating func newPing() -> Int {
        lastPing += 1
        return lastPing
    }

    /// A new ping that `completion` waits on
    mutating func add(_ completion: @escaping (Bool) -> Void) -> Int {
        let ping = newPing()
        waiters[ping] = completion
        return ping
    }

    /// The waiter for `ping` if it's still waiting, now given up on
    mutating func timeOut(_ ping: Int) -> ((Bool) -> Void)? {
        waiters.removeValue(forKey: ping)
    }

    /// Capturing through PlayCover just failed: answers to pings sent before now are out of date
    mutating func captureFailed() {
        lastApplied = max(lastApplied, lastPing)
    }

    /// The pong's status, nil if it's too old to count, and the waiter it answers, or nil if it
    /// isn't a numbered pong for this game
    mutating func answer(_ text: String, pid: Int32) -> (status: String?, waiter: ((Bool) -> Void)?)? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "\(pid)", let ping = Int(parts[1]), ping > 0, ping <= lastPing,
              !parts[2].isEmpty else { return nil }
        let waiter = waiters.removeValue(forKey: ping)
        guard ping > lastApplied else { return (nil, waiter) }
        lastApplied = ping
        return (parts[2], waiter)
    }
}
