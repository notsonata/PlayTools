//
//  KeymapBindings.swift
//  PlayTools
//
//  Keys that switch keymaps: a switch key jumps to a keymap, a hold key uses a keymap only while
//  it is held (for example a combat layout while holding the right mouse button).
//  Stored next to the keymaps in a file PlayCover doesn't touch.
//

import Foundation

struct KeymapBindingsData: Codable {
    /// Keymap name -> key name that switches to it
    var switchKeys: [String: String] = [:]
    /// Keymap name -> key name that switches to it while held
    var holdKeys: [String: String] = [:]
}

final class KeymapBindings {
    static let shared = KeymapBindings()

    enum CaptureTarget {
        case switchKey
        case holdKey
    }

    /// Keys that can't be bound, because they're needed to click or cancel
    private static let reservedKeys: Set<String> = [
        KeyCodeNames.leftMouseButton, KeyCodeNames.fakeMouse, KeyCodeNames.mouseMove,
        KeyCodeNames.scrollWheelDrag, KeyCodeNames.scrollWheelScale, "Esc"
    ]

    private var data: KeymapBindingsData
    private var capture: CaptureTarget?
    /// Key whose release must be swallowed, after it was captured or used to switch
    private var swallowRelease: Set<String> = []
    /// The hold key currently held, and the keymap to go back to on release
    private var activeHold: (key: String, previous: String)?

    private init() {
        data = KeymapBindings.load()
    }

    // MARK: - Assigning keys

    func beginCapture(_ target: CaptureTarget) {
        capture = target
        let what = target == .switchKey
            ? NSLocalizedString("bindings.capture.switch", tableName: "Playtools",
                                value: "switch to", comment: "")
            : NSLocalizedString("bindings.capture.hold", tableName: "Playtools",
                                value: "hold for", comment: "")
        DispatchQueue.main.async {
            Toast.showHint(
                title: NSLocalizedString("bindings.capture.title", tableName: "Playtools",
                                         value: "Press a key", comment: ""),
                text: [String(format: NSLocalizedString(
                    "bindings.capture.text", tableName: "Playtools",
                    value: "Press the key or controller button to %@ “%@”. Esc cancels.", comment: ""),
                              what, keymap.currentKeymapName)])
        }
    }

    func clearKeys(for keymapName: String) {
        data.switchKeys[keymapName] = nil
        data.holdKeys[keymapName] = nil
        save()
        DispatchQueue.main.async {
            Toast.showHint(title: String(format: NSLocalizedString(
                "bindings.cleared", tableName: "Playtools",
                value: "Cleared keys for “%@”", comment: ""), keymapName))
        }
    }

    func describe(_ keymapName: String) -> [String] {
        var lines: [String] = []
        if let key = data.switchKeys[keymapName] { lines.append("Switch: \(key)") }
        if let key = data.holdKeys[keymapName] { lines.append("Hold: \(key)") }
        return lines
    }

    // MARK: - Handling input

    /// Returns true if the key press or release was used to assign or switch keymaps,
    /// in which case it must not reach the keymap.
    func handle(key: String, pressed: Bool) -> Bool {
        if !pressed, swallowRelease.remove(key) != nil {
            return true
        }

        if let target = capture, pressed {
            finishCapture(target, key: key)
            return true
        }

        if pressed, let target = keymapName(for: key, in: data.switchKeys) {
            activeHold = nil
            swallowRelease.insert(key)
            switchTo(target, announce: true)
            return true
        }

        if pressed, activeHold == nil, let target = keymapName(for: key, in: data.holdKeys) {
            activeHold = (key, keymap.currentKeymapName)
            switchTo(target, announce: false)
            return true
        }

        if !pressed, let hold = activeHold, hold.key == key {
            activeHold = nil
            switchTo(hold.previous, announce: false)
            return true
        }

        return false
    }

    private func finishCapture(_ target: CaptureTarget, key: String) {
        capture = nil
        swallowRelease.insert(key)

        if key == "Esc" {
            DispatchQueue.main.async { Toast.showHint(title: "Cancelled") }
            return
        }
        if KeymapBindings.reservedKeys.contains(key) {
            DispatchQueue.main.async {
                Toast.showHint(title: "\(key) can't be used", text: ["It's needed for clicking."])
            }
            return
        }

        let name = keymap.currentKeymapName
        // A key does one thing: take it away from any other keymap first
        data.switchKeys = data.switchKeys.filter { $0.value != key }
        data.holdKeys = data.holdKeys.filter { $0.value != key }
        switch target {
        case .switchKey: data.switchKeys[name] = key
        case .holdKey: data.holdKeys[name] = key
        }
        save()

        DispatchQueue.main.async {
            Toast.showHint(title: String(format: NSLocalizedString(
                "bindings.assigned", tableName: "Playtools",
                value: "%@ now %@ “%@”", comment: ""),
                key, target == .switchKey ? "switches to" : "holds", name))
        }
    }

    private func keymapName(for key: String, in bindings: [String: String]) -> String? {
        bindings.first { $0.value == key && keymap.hasKeymap(named: $0.key) }?.key
    }

    private func switchTo(_ name: String, announce: Bool) {
        DispatchQueue.main.async {
            guard name != keymap.currentKeymapName, keymap.select(name: name) else { return }
            ActionDispatcher.rebuildKeepingHeldKeys()
            if announce {
                Toast.showHint(title: String(format: NSLocalizedString(
                    "bindings.switched", tableName: "Playtools",
                    value: "Keymap: %@", comment: ""), name))
            }
        }
    }

    // MARK: - Storage

    private static var fileURL: URL {
        keymap.baseURL.appendingPathComponent(".bindings").appendingPathExtension("plist")
    }

    private static func load() -> KeymapBindingsData {
        guard let raw = try? Data(contentsOf: fileURL) else { return KeymapBindingsData() }
        return (try? PropertyListDecoder().decode(KeymapBindingsData.self, from: raw)) ?? KeymapBindingsData()
    }

    private func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        do {
            try encoder.encode(data).write(to: KeymapBindings.fileURL, options: .atomic)
        } catch {
            print("[PlayTools] Failed to save keymap bindings: \(error)")
        }
    }
}
