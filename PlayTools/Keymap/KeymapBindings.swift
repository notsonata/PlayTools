//
//  KeymapBindings.swift
//  PlayTools
//
//  Keys that switch keymaps: a switch key jumps to a keymap, a hold key uses a keymap only while
//  it is held (for example a combat layout while holding the right mouse button).
//  Stored next to the keymaps in a file PlayCover doesn't touch.
//

// swiftlint:disable file_length

import Foundation

struct KeymapBindingsData: Codable {
    /// Keymap name -> key name that switches to it
    var switchKeys: [String: String] = [:]
    /// Keymap name -> key name that switches to it while held
    var holdKeys: [String: String] = [:]
    /// Screen-trigger format before detectors: read once and turned into detectors
    var triggers: [LegacyScreenTrigger]?
    /// Whether screen detection is used. Missing means on.
    var autoSwitch: Bool?
    /// Parts of the screen to watch. Optional so older files still load.
    var detectors: [ScreenDetector]?
    var pointer: PointerSettings?
    /// Show which detectors are on screen while playing, to try them out
    var showDetectionStatus: Bool?
}

struct PointerSettings: Codable, Equatable {
    /// Option shows and hides the pointer. Missing means yes.
    var optionToggles: Bool?
    /// Key held to show the pointer: command, control, shift or off. Missing uses the PlayCover setting.
    var holdKey: String?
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
    /// The keymap the active hold switched to, so going back can be tied to it
    private var holdLayer: String?
    /// A keymap was picked by hand in the editor during the hold: its release is used up but doesn't go back
    private var holdReturnVoid = false
    /// A switch asked for while the editor was open, made when it closes: the keymap it switches away from
    /// (for a hold's return, the hold layer), and the one to switch to. Main thread only.
    private var deferredSwitch: (from: String, to: String)?

    private init() {
        data = KeymapBindings.load()
        migrateTriggers()
    }

    /// Screen triggers from before detectors become detectors that switch to their keymap
    private func migrateTriggers() {
        guard let triggers = data.triggers, !triggers.isEmpty else { return }
        var detectors = data.detectors ?? []
        for (index, trigger) in triggers.enumerated() where !detectors.contains(where: { $0.id == trigger.id }) {
            detectors.append(ScreenDetector(
                id: trigger.id, name: "\(trigger.keymap) \(index + 1)",
                originX: trigger.originX, originY: trigger.originY, width: trigger.width, height: trigger.height,
                columns: trigger.columns, rows: trigger.rows, samples: [trigger.sample], match: .normal,
                keymap: trigger.keymap, showsPointer: nil))
        }
        data.detectors = detectors
        data.triggers = nil
        save()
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

    func switchKey(for keymapName: String) -> String? {
        data.switchKeys[keymapName]
    }

    func holdKey(for keymapName: String) -> String? {
        data.holdKeys[keymapName]
    }

    // MARK: - Screen detectors

    var detectors: [ScreenDetector] { data.detectors ?? [] }

    func detector(id: String) -> ScreenDetector? {
        detectors.first { $0.id == id }
    }

    var detectionEnabled: Bool {
        get { data.autoSwitch ?? true }
        set {
            data.autoSwitch = newValue
            save()
        }
    }

    /// Lists the detectors on screen while playing, and checks every detector, even unused ones
    var showDetectionStatus: Bool {
        get { data.showDetectionStatus ?? false }
        set {
            data.showDetectionStatus = newValue ? true : nil
            save()
        }
    }

    /// True while a hold key is held, so automatic switching leaves the keymap alone
    var isHolding: Bool { activeHold != nil }

    func addDetector(_ detector: ScreenDetector) {
        data.detectors = detectors + [detector]
        save()
    }

    func removeDetector(id: String) {
        data.detectors = detectors.filter { $0.id != id }
        save()
    }

    func updateDetector(id: String, _ change: (inout ScreenDetector) -> Void) {
        data.detectors = detectors.map { detector in
            var detector = detector
            if detector.id == id {
                change(&detector)
            }
            return detector
        }
        save()
    }

    // MARK: - Pointer

    var pointer: PointerSettings {
        get { data.pointer ?? PointerSettings() }
        set {
            data.pointer = newValue
            save()
        }
    }

    var optionTogglesPointer: Bool { pointer.optionToggles ?? true }

    func clear(_ target: CaptureTarget, for keymapName: String) {
        switch target {
        case .switchKey: data.switchKeys[keymapName] = nil
        case .holdKey: data.holdKeys[keymapName] = nil
        }
        save()
    }

    /// Keeps a keymap's keys when it's renamed
    func renameKeymap(from oldName: String, to newName: String) {
        renamePending(from: oldName, to: newName)
        data.switchKeys[newName] = data.switchKeys.removeValue(forKey: oldName)
        data.holdKeys[newName] = data.holdKeys.removeValue(forKey: oldName)
        data.detectors = data.detectors?.map { detector in
            var detector = detector
            if detector.keymap == oldName {
                detector.keymap = newName
            }
            return detector
        }
        save()
    }

    func removeKeymap(_ name: String) {
        if let pending = deferredSwitch, pending.from == name || pending.to == name {
            deferredSwitch = nil
        }
        data.switchKeys[name] = nil
        data.holdKeys[name] = nil
        // Detectors stay: they may still show the pointer or enable elements
        data.detectors = data.detectors?.map { detector in
            var detector = detector
            if detector.keymap == name {
                detector.keymap = nil
            }
            return detector
        }
        save()
    }

    /// Assigns a key directly, as the editor does. Returns an error to show, or nil.
    func assign(_ target: CaptureTarget, key: String, to keymapName: String) -> String? {
        if KeymapBindings.reservedKeys.contains(key) {
            return "\(key) can't be used: it's needed for clicking."
        }
        // A key does one thing: take it away from any other keymap first
        data.switchKeys = data.switchKeys.filter { $0.value != key }
        data.holdKeys = data.holdKeys.filter { $0.value != key }
        switch target {
        case .switchKey: data.switchKeys[keymapName] = key
        case .holdKey: data.holdKeys[keymapName] = key
        }
        save()
        return nil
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
            switchKeymap(to: target, announce: true)
            return true
        }

        if pressed, activeHold == nil, let target = keymapName(for: key, in: data.holdKeys) {
            activeHold = (key, keymap.currentKeymapName)
            holdLayer = target
            holdReturnVoid = false
            switchKeymap(to: target, announce: false)
            return true
        }

        if !pressed, let hold = activeHold, hold.key == key {
            endHold(hold)
            return true
        }

        return false
    }

    /// A key whose release won't come here (its controller disconnected, or it was let go in the editor,
    /// which passes nothing on): end the hold it started and stop waiting for its release
    func forgetHeldKey(_ key: String) {
        swallowRelease.remove(key)
        if let hold = activeHold, hold.key == key {
            endHold(hold)
        }
    }

    private func finishCapture(_ target: CaptureTarget, key: String) {
        capture = nil
        swallowRelease.insert(key)

        if key == "Esc" {
            DispatchQueue.main.async { Toast.showHint(title: "Cancelled") }
            return
        }
        let name = keymap.currentKeymapName
        if let error = assign(target, key: key, to: name) {
            DispatchQueue.main.async { Toast.showHint(title: error) }
            return
        }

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

    /// `leaving` is the keymap the switch goes away from (a hold's layer); by default the one shown when
    /// the switch runs
    func switchKeymap(to name: String, announce: Bool, leaving: String? = nil) {
        DispatchQueue.main.async {
            // The editor shows and saves the current keymap: switching under it would save the layout it
            // shows into another keymap. Wait for it to close.
            if EditorController.shared.editorMode {
                self.deferredSwitch = (leaving ?? keymap.currentKeymapName, name)
                return
            }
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
            try encoder.encode(data).writeReplacing(KeymapBindings.fileURL)
        } catch {
            NSLog("[PlayTools] Failed to save keymap bindings: \(error)")
            DispatchQueue.main.async {
                Toast.showOver(msg: "Couldn't save detectors and key bindings: \(error.localizedDescription)")
            }
        }
    }
}

extension Data {
    /// Replaces the file at `url` with this data, through a hidden temporary file next to it and a rename,
    /// so a reader never sees half a file. Not `.atomic`: that stages the file in a system temporary folder,
    /// which a game's sandbox may not be allowed to write to (its own folders can be on another drive), and
    /// then the save fails.
    func writeReplacing(_ url: URL) throws {
        let staging = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try write(to: staging, options: .withoutOverwriting)
        guard rename(staging.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: staging)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
}

// MARK: - Hold layers and deferred switches

extension KeymapBindings {
    /// Goes back from the hold layer. Held back while the editor is open, the return stays tied to the
    /// layer: it's dropped if another keymap is shown when the editor closes.
    private func endHold(_ hold: (key: String, previous: String)) {
        let layer = holdLayer, voided = holdReturnVoid
        activeHold = nil
        holdLayer = nil
        holdReturnVoid = false
        guard !voided else { return }
        switchKeymap(to: hold.previous, announce: false, leaving: layer)
    }

    /// A keymap was renamed in the editor: a pending hold or deferred switch follows it
    private func renamePending(from oldName: String, to newName: String) {
        if holdLayer == oldName {
            holdLayer = newName
        }
        if activeHold?.previous == oldName {
            activeHold?.previous = newName
        }
        if deferredSwitch?.from == oldName {
            deferredSwitch?.from = newName
        }
        if deferredSwitch?.to == oldName {
            deferredSwitch?.to = newName
        }
    }

    /// A keymap was picked by hand in the editor: that choice wins over a switch held back, and over the
    /// return of a hold still held, whose release then only ends the hold. Main thread only.
    func cancelDeferredSwitch() {
        deferredSwitch = nil
        holdReturnVoid = holdReturnVoid || activeHold != nil
    }

    /// The editor closed: make the switch it held back (such as going back from a hold layer whose
    /// controller disconnected), unless another keymap than the one it leaves is shown now. Main thread only.
    func applyDeferredSwitch() {
        guard let pending = deferredSwitch else { return }
        deferredSwitch = nil
        if pending.from == keymap.currentKeymapName {
            switchKeymap(to: pending.to, announce: false)
        }
    }
}
