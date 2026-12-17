//
//  Keymapping.swift
//  PlayTools
//
//  Created by 이승윤 on 2022/08/29.
//

import Foundation

let keymap = Keymapping.shared

class Keymapping {
    static let shared = Keymapping()

    let bundleIdentifier = Bundle.main.infoDictionary?["CFBundleIdentifier"] as? String ?? ""

    private var keymapIdx: Int
    public var currentKeymap: KeymappingData {
        get {
            getKeymap(path: currentKeymapURL)
        }
        set {
            setKeymap(path: currentKeymapURL, map: newValue)
        }
    }

    private let baseKeymapURL: URL
    private let configURL: URL
    private var keymapOrder: [URL: KeymappingData] = [:]

    public var keymapConfig: KeymapConfig {
        get {
            do {
                let data = try Data(contentsOf: configURL)
                return try PropertyListDecoder().decode(KeymapConfig.self, from: data)
            } catch {
                print("[PlayTools] Failed to decode config url.\n%@")
                return resetConfig()
            }
        }
        set {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml

            do {
                let data = try encoder.encode(newValue)
                try data.write(to: configURL)
            } catch {
                print("[PlayTools] Keymapping encode failed.\n%@")
            }
        }
    }

    public var currentKeymapURL: URL {
        keymapConfig.keymapOrder[keymapIdx]
    }

    public var currentKeymapName: String {
        currentKeymapURL.deletingPathExtension().lastPathComponent
    }

    init() {
        baseKeymapURL = URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Containers/io.playcover.PlayCover")
            .appendingPathComponent("Keymapping")
            .appendingPathComponent(bundleIdentifier)

        configURL = baseKeymapURL.appendingPathComponent(".config").appendingPathExtension("plist")

        keymapIdx = 0

        loadKeymapData()
    }

    private func constructKeymapPath(name: String) -> URL {
        baseKeymapURL.appendingPathComponent(name).appendingPathExtension("plist")
    }

    private func loadKeymapData() {
        if !FileManager.default.fileExists(atPath: baseKeymapURL.path) {
            do {
                try FileManager.default.createDirectory(
                    atPath: baseKeymapURL.path,
                    withIntermediateDirectories: true,
                    attributes: [:])
            } catch {
                print("[PlayTools] Failed to create Keymapping directory.\n%@")
            }
        }

        keymapOrder.removeAll()

        // Older versions could list a keymap twice
        var config = keymapConfig
        var seen = Set<URL>()
        let unique = config.keymapOrder.filter { seen.insert($0).inserted }
        if unique.count != config.keymapOrder.count {
            config.keymapOrder = unique
            keymapConfig = config
        }

        for keymap in keymapConfig.keymapOrder {
            keymapOrder[keymap] = getKeymap(path: keymap)
        }

        if let defaultKmIdx = keymapOrder.keys.firstIndex(of: keymapConfig.defaultKm) {
            keymapIdx = keymapOrder.distance(from: keymapOrder.startIndex, to: defaultKmIdx)
        } else {
            setKeymap(path: keymapConfig.defaultKm, map: KeymappingData(bundleIdentifier: bundleIdentifier))
            loadKeymapData()
        }
    }

    private func getKeymap(path: URL) -> KeymappingData {
        do {
            let data = try Data(contentsOf: path)
            let map = try PropertyListDecoder().decode(KeymappingData.self, from: data)
            return map
        } catch {
            print("[PlayTools] Keymapping decode failed.\n%@")
        }

        return resetKeymap(path: path)
    }

    private func setKeymap(path: URL, map: KeymappingData) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml

        do {
            let data = try encoder.encode(map)
            try data.write(to: path)

            // Check the config, not just the cache: on first run the cache is still empty,
            // and checking only it listed the default keymap twice
            if !keymapConfig.keymapOrder.contains(path) {
                keymapConfig.keymapOrder.append(path)
            }
            if !keymapOrder.keys.contains(path) {
                keymapOrder[path] = getKeymap(path: path)
            }
        } catch {
            print("[PlayTools] Keymapping encode failed.\n%@")
        }
    }

    /// Folder holding this app's keymaps
    public var baseURL: URL { baseKeymapURL }

    public func hasKeymap(named name: String) -> Bool {
        keymapConfig.keymapOrder.contains { $0.deletingPathExtension().lastPathComponent == name }
    }

    /// Makes the keymap with this name current. Returns false if there's no such keymap.
    @discardableResult
    public func select(name: String) -> Bool {
        guard let index = keymapConfig.keymapOrder.firstIndex(where: {
            $0.deletingPathExtension().lastPathComponent == name
        }) else { return false }
        keymapIdx = index
        return true
    }

    // MARK: - Managing keymaps

    public var keymapNames: [String] {
        keymapConfig.keymapOrder.map { $0.deletingPathExtension().lastPathComponent }
    }

    /// The keymap loaded when the game starts
    public var launchKeymapName: String {
        keymapConfig.defaultKm.deletingPathExtension().lastPathComponent
    }

    public func makeLaunchKeymap(name: String) {
        guard let url = url(named: name) else { return }
        var config = keymapConfig
        config.defaultKm = url
        keymapConfig = config
    }

    /// Creates a keymap, empty or with `contents`. Returns false if the name is taken.
    @discardableResult
    public func createKeymap(name: String, contents: KeymappingData? = nil) -> Bool {
        let path = constructKeymapPath(name: name)
        guard !hasKeymap(named: name), !FileManager.default.fileExists(atPath: path.path) else { return false }
        var map = contents ?? KeymappingData(bundleIdentifier: bundleIdentifier)
        map.bundleIdentifier = bundleIdentifier
        setKeymap(path: path, map: map)
        return hasKeymap(named: name)
    }

    @discardableResult
    public func renameKeymap(from oldName: String, to newName: String) -> Bool {
        let newPath = constructKeymapPath(name: newName)
        guard let oldPath = url(named: oldName), !hasKeymap(named: newName),
              !FileManager.default.fileExists(atPath: newPath.path) else { return false }
        do {
            try FileManager.default.moveItem(at: oldPath, to: newPath)
        } catch {
            print("[PlayTools] Failed to rename keymap: \(error)")
            return false
        }
        var config = keymapConfig
        if let index = config.keymapOrder.firstIndex(of: oldPath) {
            config.keymapOrder[index] = newPath
        }
        if config.defaultKm == oldPath {
            config.defaultKm = newPath
        }
        keymapConfig = config
        if let map = keymapOrder.removeValue(forKey: oldPath) {
            keymapOrder[newPath] = map
        }
        return true
    }

    /// Deletes a keymap. The last keymap can't be deleted.
    @discardableResult
    public func deleteKeymap(name: String) -> Bool {
        var config = keymapConfig
        guard Set(config.keymapOrder).count > 1, let url = url(named: name),
              let index = config.keymapOrder.firstIndex(of: url) else { return false }
        config.keymapOrder.removeAll { $0 == url }
        if config.defaultKm == url {
            config.defaultKm = config.keymapOrder[0]
        }
        keymapConfig = config
        keymapOrder.removeValue(forKey: url)
        try? FileManager.default.removeItem(at: url)
        if index < keymapIdx || keymapIdx >= config.keymapOrder.count {
            keymapIdx = max(0, keymapIdx - 1)
        }
        return true
    }

    private func url(named name: String) -> URL? {
        keymapConfig.keymapOrder.first { $0.deletingPathExtension().lastPathComponent == name }
    }

    public func nextKeymap() {
        keymapIdx = (keymapIdx + 1) % keymapOrder.count
    }

    public func previousKeymap() {
        keymapIdx = (keymapIdx - 1 + keymapOrder.count) % keymapOrder.count
    }

    @discardableResult
    public func resetKeymap(path: URL) -> KeymappingData {
        setKeymap(path: path, map: KeymappingData(bundleIdentifier: bundleIdentifier))
        return getKeymap(path: path)
    }

    @discardableResult
    private func resetConfig() -> KeymapConfig {
        let defaultURL = constructKeymapPath(name: "default")

        keymapConfig = KeymapConfig(defaultKm: defaultURL, keymapOrder: [defaultURL])

        return keymapConfig
    }

}

struct KeymappingData: Codable {
    var buttonModels: [Button] = []
    var draggableButtonModels: [Button] = []
    var joystickModel: [Joystick] = []
    var mouseAreaModel: [MouseArea] = []
    /// Text labels. Optional so keymaps without any still load.
    var labelModels: [TextLabel]?
    var bundleIdentifier: String
    var version = "2.0.0"
}

struct KeymapConfig: Codable {
    var defaultKm: URL
    var keymapOrder: [URL]
}
