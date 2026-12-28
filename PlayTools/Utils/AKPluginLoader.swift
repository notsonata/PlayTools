//
//  AKPluginLoader.swift
//  PlayTools
//
//  Created by Isaac Marovitz on 13/09/2022.
//

import Foundation

class AKInterface {
    public static var shared: Plugin?

    public static func initialize() {
        shared = loadPlugin()
    }

    private static func loadPlugin() -> Plugin? {
        // 1. Form the plugin's bundle URL
        guard let bundleURL = Bundle.main.builtInPlugInsURL?
                                    .appendingPathComponent("AKInterface")
                                    .appendingPathExtension("bundle") else { return nil }

        // 2. Create a bundle instance with the plugin URL
        guard let bundle = Bundle(url: bundleURL) else { return nil }

        // 3. Load the bundle and our plugin class
        guard let pluginClass = bundle.principalClass as? Plugin.Type else { return nil }

        // 4. Create an instance of the plugin class
        return pluginClass.init()
    }
}

extension AKInterface {
    /// Whether `window` is the game's own window. An older AppKit plugin can't tell: then it's the app's
    /// first window, as before the plugin could. Main thread only, like the window list.
    static func isGameWindow(_ window: NSObject?) -> Bool {
        guard let window = window else { return false }
        if let answer = shared?.isGameWindow?(window) {
            return answer
        }
        return window === firstAppKitWindow()
    }

    /// The pointer in the game window and the window's size, from one look. An older plugin only has them
    /// apart.
    static func pointerInWindow() -> (pointer: CGPoint, size: CGSize) {
        if let rect = shared?.pointerInWindow {
            return (rect.origin, rect.size)
        }
        return (shared!.mousePoint, shared!.windowFrame.size)
    }

    /// Asks for Screen Recording permission. `completion` gets true on the main thread when no hint
    /// should show: PlayCover took the request, or nothing could be asked. An older plugin can't tell,
    /// so it's asked the old way and the hint shows, as before.
    static func requestScreenCaptureAccess(_ completion: @escaping (Bool) -> Void) {
        guard let plugin = shared else { return }
        if plugin.requestScreenCaptureAccessWithCompletion?(completion) == nil {
            plugin.requestScreenCaptureAccess()
            DispatchQueue.main.async { completion(false) }
        }
    }

    private static func firstAppKitWindow() -> NSObject? {
        guard let appClass = NSClassFromString("NSApplication") as AnyObject?,
              let app = appClass.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue(),
              let windows = app.value(forKey: "windows") as? [NSObject] else { return nil }
        return windows.first
    }
}
