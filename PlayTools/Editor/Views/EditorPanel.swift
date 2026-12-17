//
//  EditorPanel.swift
//  PlayTools
//
//  Toolbar and side panel of the keymap editor: add elements, manage keymaps, and edit the
//  selected element without hidden shortcuts.
//

// swiftlint:disable file_length
import SwiftUI

// PlayTools has its own `Button` (a keymap element), so SwiftUI's is always written in full here

/// What the panel shows about the selected element
struct EditorSelection: Equatable {
    enum Kind {
        case button, joystick, camera, dragButton, text
    }

    var kind: Kind
    /// Button key, or what drives a joystick or camera (Keyboard, Mouse, a thumbstick)
    var keyName: String
    /// Drag button: the key that starts the drag
    var dragKey: String?
    var behavior: ButtonBehavior?
    /// Relative size, as stored in the keymap
    var size: CGFloat
    var joystickMode: JoystickMode?
    /// Joystick keys for up, down, left, right
    var joystickKeys: [String]?
    /// Joystick direction selected for rebinding, as an index into joystickKeys
    var focusedDirection: Int?
    /// Camera: its own mouse sensitivity, or nil for the game setting
    var cameraSensitivity: CGFloat?
    /// The game's mouse sensitivity setting, 1 to 100
    var gameSensitivity: CGFloat = 50
    /// Shown as a label instead of a circle in the editor
    var label = false
    /// Its label is shown while playing
    var labelInGame = false
    /// Text label: its text
    var text: String?
    /// Screen detector it depends on, or nil for always
    var activeWhen: String?
}

enum EditorAddKind {
    case button, swipe, joystick, camera, dragButton, text
}

final class EditorState: ObservableObject {
    @Published var selection: EditorSelection?
    @Published var keymapNames: [String] = []
    @Published var currentKeymap = ""
    @Published var launchKeymap = ""
    @Published var switchKey: String?
    @Published var holdKey: String?
    @Published var canUndo = false
    @Published var recording: KeymapBindings.CaptureTarget?
    @Published var collapsed = false

    /// Labels of elements marked "show while playing" are on screen during play
    @Published var inGameLabels = InGameLabels.enabled
    @Published var hasSnapshot = false
    @Published var freezeOnOpen = true
    @Published var showingSnapshot = false
    @Published var detectionEnabled = true
    @Published var showDetectionStatus = false
    /// All of this game's screen detectors
    @Published var detectors: [ScreenDetector] = []
    /// Detector id -> how it scored in the last check
    @Published var detectorScores: [String: DetectorMatcher.Score] = [:]
    /// Detector getting another reference capture, while its region is shown
    @Published var selectingRegion = false
    @Published var pointer = PointerSettings()
    /// Key held to show the pointer when the editor doesn't set one: PlayCover's setting
    @Published var defaultPointerHoldKey = "command"
    @Published var capturing = false
}

// MARK: - Floating panel

/// The editor's only window: drag it by its header, collapse it to get it out of the way
struct EditorFloatingPanel: View {
    static let headerHeight: CGFloat = 40

    @ObservedObject var state: EditorState

    var body: some View {
        VStack(spacing: 0) {
            header
            if !state.collapsed {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        addSection
                        keymapMenu
                        EditorViewSection(state: state)
                        Divider()
                        EditorInspectorContent(state: state)
                    }
                    .padding(12)
                }
                Divider()
                footer
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundColor(.secondary)
            Text(text("editor.title", "Keymap Editor"))
                .font(.headline)
            Spacer()
            SwiftUI.Button {
                state.collapsed.toggle()
            } label: {
                Image(systemName: state.collapsed ? "chevron.down" : "chevron.up")
            }
            .buttonStyle(.borderless)
            .help(text("editor.collapse", "Collapse or expand the panel"))
        }
        .padding(.horizontal, 12)
        .frame(height: EditorFloatingPanel.headerHeight)
        .contentShape(Rectangle())
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text("editor.add", "Add"))
                .font(.subheadline)
                .foregroundColor(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                addButton(text("editor.add.button", "Button"), "circle.circle", .button)
                addButton(text("editor.add.swipe", "Swipe"), "hand.draw", .swipe)
                addButton(text("editor.add.joystick", "Joystick"), "dpad", .joystick)
                addButton(text("editor.add.camera", "Camera"), "computermouse", .camera)
                addButton(text("editor.add.drag", "Drag"), "arrow.up.and.down.and.arrow.left.and.right", .dragButton)
                addButton(text("editor.add.text", "Text"), "textformat", .text)
            }
        }
    }

    private func addButton(_ title: String, _ icon: String, _ kind: EditorAddKind) -> some View {
        SwiftUI.Button {
            editor.add(kind)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.bordered)
    }

    private var keymapMenu: some View {
        Menu {
            ForEach(state.keymapNames, id: \.self) { name in
                SwiftUI.Button {
                    editor.selectKeymap(name)
                } label: {
                    if name == state.currentKeymap {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Divider()
            SwiftUI.Button(text("editor.keymap.new", "New Empty Keymap…")) {
                editor.promptNewKeymap(copyingCurrent: false)
            }
            SwiftUI.Button(String(format: text("editor.keymap.duplicate", "Duplicate “%@”…"), state.currentKeymap)) {
                editor.promptNewKeymap(copyingCurrent: true)
            }
            SwiftUI.Button(String(format: text("editor.keymap.rename", "Rename “%@”…"), state.currentKeymap)) {
                editor.promptRenameKeymap()
            }
            SwiftUI.Button(text("editor.keymap.launch", "Use This Keymap When the Game Starts")) {
                editor.makeCurrentKeymapLaunchDefault()
            }
            .disabled(state.currentKeymap == state.launchKeymap)
            SwiftUI.Button(role: .destructive) {
                editor.deleteCurrentKeymap()
            } label: {
                Text(String(format: text("editor.keymap.delete", "Delete “%@”"), state.currentKeymap))
            }
            .disabled(state.keymapNames.count <= 1)
        } label: {
            HStack {
                Label(state.currentKeymap, systemImage: "rectangle.stack")
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .menuStyle(.borderlessButton)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            SwiftUI.Button {
                editor.undo()
            } label: {
                Label(text("editor.undo", "Undo"), systemImage: "arrow.uturn.backward")
            }
            .disabled(!state.canUndo)
            Spacer()
            SwiftUI.Button(role: .destructive) {
                editor.discardAndClose()
            } label: {
                Text(text("editor.discard", "Discard"))
            }
            SwiftUI.Button {
                editor.saveAndClose()
            } label: {
                Text(text("editor.done", "Done"))
            }
            .buttonStyle(.borderedProminent)
        }
        .buttonStyle(.bordered)
        .padding(10)
    }
}

// MARK: - Panel contents

struct EditorInspectorContent: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let selection = state.selection {
                SelectionSection(selection: selection, detectors: state.detectors)
            } else {
                emptySection
            }
            Divider()
            keymapSection
            Divider()
            EditorDetectionSection(state: state)
            Divider()
            EditorPointerSection(state: state)
            Divider()
            shortcutsSection
        }
    }

    private var keymapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(format: text("editor.panel.keymap", "Keymap: %@"), state.currentKeymap))
                .font(.headline)
            bindingRow(text("editor.panel.switchKey", "Switch key"),
                       text("editor.panel.switchKey.help", "Jumps to this keymap"),
                       key: state.switchKey, target: .switchKey)
            bindingRow(text("editor.panel.holdKey", "Hold key"),
                       text("editor.panel.holdKey.help", "Uses this keymap only while held"),
                       key: state.holdKey, target: .holdKey)
        }
    }

    private func bindingRow(_ title: String, _ help: String, key: String?,
                            target: KeymapBindings.CaptureTarget) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                if state.recording == target {
                    Text(text("editor.panel.pressKey", "Press a key…"))
                        .foregroundColor(.accentColor)
                    SwiftUI.Button(text("editor.cancel", "Cancel")) { editor.stopRecording() }
                } else {
                    KeyBadge(name: key ?? text("editor.panel.none", "None"), dimmed: key == nil)
                    SwiftUI.Button(text("editor.panel.record", "Record")) { editor.startRecording(target) }
                    if key != nil {
                        SwiftUI.Button {
                            editor.clearBinding(target)
                        } label: {
                            Image(systemName: "xmark")
                        }
                    }
                }
            }
            Text(help)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .buttonStyle(.bordered)
    }

    private var emptySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("editor.panel.nothing", "Nothing selected"))
                .font(.headline)
            Text(text("editor.panel.nothing.help",
                      "Click an element to edit it, or add one above. "
                      + "Click an empty spot first to choose where it goes. "
                      + "Drag this panel by its title to move it."))
                .font(.callout)
                .foregroundColor(.secondary)
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text("editor.panel.shortcuts", "Shortcuts"))
                .font(.headline)
            Group {
                Text("⌘K  " + text("editor.shortcut.close", "Save and close the editor"))
                Text("⌘⌫  " + text("editor.shortcut.delete", "Delete the selected element"))
                Text("⌘↑ ⌘↓  " + text("editor.shortcut.size", "Make it bigger or smaller"))
                Text("⌘B  " + text("editor.shortcut.behavior", "Change what a button press does"))
                Text("⌘J  " + text("editor.shortcut.swipe", "Turn a swipe"))
                Text("⌘[ ⌘]  " + text("editor.shortcut.keymaps", "Previous or next keymap while playing"))
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }
}

// MARK: - Selected element

private struct SelectionSection: View {
    let selection: EditorSelection
    let detectors: [ScreenDetector]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            switch selection.kind {
            case .button: buttonControls
            case .joystick: joystickControls
            case .camera: cameraControls
            case .dragButton: dragControls
            case .text: textControls
            }

            sizeSlider

            appearance

            condition

            SwiftUI.Button(role: .destructive) {
                editor.deleteSelected()
            } label: {
                Label(text("editor.delete", "Delete"), systemImage: "trash")
            }
            .buttonStyle(.bordered)
        }
    }

    private var title: String {
        switch selection.kind {
        case .button:
            return selection.behavior?.kind == .swipe
                ? text("editor.kind.swipe", "Swipe")
                : text("editor.kind.button", "Button")
        case .joystick: return text("editor.kind.joystick", "Joystick")
        case .camera: return text("editor.kind.camera", "Camera (mouse look)")
        case .dragButton: return text("editor.kind.drag", "Drag button")
        case .text: return text("editor.kind.text", "Text label")
        }
    }

    private var textControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selection.text ?? "")
                    .lineLimit(2)
                Spacer()
                SwiftUI.Button(text("editor.text.edit", "Edit…")) { editor.promptEditText() }
                    .buttonStyle(.bordered)
            }
            hint(text("editor.text.help", "Only shows text. Size sets how big it is."))
        }
    }

    /// Only active while a detector is on screen
    private var condition: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(text("editor.condition", "Active"), selection: Binding(
                get: { selection.activeWhen ?? "" },
                set: { editor.setActiveWhen($0.isEmpty ? nil : $0) })) {
                Text(text("editor.condition.always", "Always")).tag("")
                ForEach(detectors, id: \.id) { detector in
                    Text(String(format: text("editor.condition.while", "While “%@” is on screen"), detector.name))
                        .tag(detector.id)
                }
            }
            .pickerStyle(.menu)
            hint(detectors.isEmpty
                 ? text("editor.condition.none",
                        "Add a detector under Screen Detection to make this work only in some situations.")
                 : text("editor.condition.help",
                        "Works, and shows its label, only while that detector is on screen. Elements on the same "
                        + "key can take turns this way, like F to talk in town and F for a skill in combat."))
        }
    }

    private var buttonControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            keyRow(text("editor.key", "Key"), selection.keyName)
            hint(text("editor.key.help", "Press any key, mouse button or controller button to change it."))

            Picker(text("editor.behavior", "When pressed"), selection: Binding(
                get: { selection.behavior?.kind ?? .hold },
                set: { editor.setBehavior($0) })) {
                ForEach(ButtonBehavior.Kind.allCases, id: \.self) { kind in
                    Text(behaviorName(kind)).tag(kind)
                }
            }
            .pickerStyle(.menu)
            hint(behaviorHelp(selection.behavior?.kind ?? .hold))

            if selection.behavior?.kind == .swipe {
                Text(text("editor.swipe.direction", "Direction"))
                DirectionPicker(selected: selection.behavior?.swipeDirection ?? 0)
            }
        }
    }

    private var joystickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            keyRow(text("editor.joystick.source", "Controlled by"), selection.keyName)
            if let keys = selection.joystickKeys, selection.keyName == "Keyboard" {
                let names = [text("editor.dir.up", "Up"), text("editor.dir.down", "Down"),
                             text("editor.dir.left", "Left"), text("editor.dir.right", "Right")]
                ForEach(0..<4, id: \.self) { index in
                    keyRow(names[index], keys[index], highlighted: selection.focusedDirection == index)
                }
                hint(text("editor.joystick.help",
                          "Click a direction on the stick, then press a key. Press a mouse button to "
                          + "drive it with the mouse, or move a controller stick to use that."))
            } else {
                hint(text("editor.joystick.analog.help",
                          "Press a keyboard key to drive it with keys again."))
            }
            Picker(text("editor.joystick.mode", "Mode"), selection: Binding(
                get: { selection.joystickMode ?? .FIXED },
                set: { editor.setJoystickMode($0) })) {
                Text(text("editor.joystick.fixed", "Fixed")).tag(JoystickMode.FIXED)
                Text(text("editor.joystick.floating", "Floating")).tag(JoystickMode.FLOATING)
            }
            .pickerStyle(.segmented)
        }
    }

    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            keyRow(text("editor.camera.source", "Controlled by"), selection.keyName)
            cameraSensitivity
            hint(text("editor.camera.help",
                      "With the cursor hidden (Option), moving the mouse turns the camera. Move a "
                      + "controller stick to use that instead. Press a keyboard key to turn this into "
                      + "a drag button."))
        }
    }

    private var cameraSensitivity: some View {
        let value = selection.cameraSensitivity ?? selection.gameSensitivity
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(text("editor.camera.sensitivity", "Mouse sensitivity"))
                Spacer()
                Text("\(Int(value.rounded()))")
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            Slider(value: Binding(get: { Double(value) },
                                  set: { editor.setCameraSensitivity(CGFloat($0)) }),
                   in: 1...100, step: 1,
                   onEditingChanged: { began in if began { editor.recordUndo() } })
            if selection.cameraSensitivity != nil {
                SwiftUI.Button(String(format: text("editor.camera.sensitivity.reset", "Use the Game Setting (%ld)"),
                                      Int(selection.gameSensitivity.rounded()))) {
                    editor.recordUndo()
                    editor.setCameraSensitivity(nil)
                }
                .buttonStyle(.bordered)
            } else {
                hint(text("editor.camera.sensitivity.help",
                          "Uses the game's setting. Drag to give this keymap its own, for example "
                          + "slower aiming in combat."))
            }
        }
    }

    private var dragControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            keyRow(text("editor.key", "Key"), selection.dragKey ?? "")
            hint(text("editor.drag.help",
                      "Hold the key and move the mouse to drag from here. Press another key to change it."))
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selection.kind != .text {
                Toggle(text("editor.label", "Label instead of circle"), isOn: Binding(
                    get: { selection.label }, set: { editor.setLabel($0) }))
            }
            Toggle(text("editor.label.inGame", "Show label while playing"), isOn: Binding(
                get: { selection.labelInGame }, set: { editor.setLabelInGame($0) }))
            hint(text("editor.label.help",
                      "A label is a dot with the key name under it, so it doesn't hide the game. "
                      + "While playing, labels show where keys press without blocking clicks."))
        }
    }

    private var sizeSlider: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(selection.behavior?.kind == .swipe
                 ? text("editor.swipe.length", "Swipe length")
                 : text("editor.size", "Size"))
            Slider(value: Binding(get: { Double(selection.size) },
                                  set: { editor.setSize(CGFloat($0)) }),
                   in: 2...50,
                   onEditingChanged: { began in if began { editor.recordUndo() } })
        }
    }

    private func keyRow(_ title: String, _ key: String, highlighted: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            KeyBadge(name: key, dimmed: false, highlighted: highlighted)
        }
    }

    private func hint(_ string: String) -> some View {
        Text(string)
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func behaviorName(_ kind: ButtonBehavior.Kind) -> String {
        switch kind {
        case .hold: return text("editor.behavior.hold", "Hold")
        case .tap: return text("editor.behavior.tap", "Tap")
        case .doubleTap: return text("editor.behavior.doubleTap", "Double tap")
        case .toggle: return text("editor.behavior.toggle", "Toggle")
        case .turbo: return text("editor.behavior.turbo", "Turbo")
        case .swipe: return text("editor.behavior.swipe", "Swipe")
        }
    }

    private func behaviorHelp(_ kind: ButtonBehavior.Kind) -> String {
        switch kind {
        case .hold: return text("editor.behavior.hold.help", "Touches for as long as the key is held.")
        case .tap: return text("editor.behavior.tap.help", "One quick tap per press, however long you hold.")
        case .doubleTap: return text("editor.behavior.doubleTap.help", "Two quick taps per press.")
        case .toggle: return text("editor.behavior.toggle.help", "Press to touch and stay down, press again to let go.")
        case .turbo: return text("editor.behavior.turbo.help", "Taps about 14 times a second while held.")
        case .swipe: return text("editor.behavior.swipe.help",
                                 "Swipes from here in the direction below. Size sets how far.")
        }
    }
}

/// Eight arrows around a centre, for picking a swipe direction
private struct DirectionPicker: View {
    let selected: Int
    // Grid positions of directions 0...7, clockwise from up
    private let layout: [[Int?]] = [[7, 0, 1], [6, nil, 2], [5, 4, 3]]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { column in
                        if let direction = layout[row][column] {
                            SwiftUI.Button {
                                editor.setSwipeDirection(direction)
                            } label: {
                                Text(ButtonBehavior.arrows[direction])
                                    .frame(width: 28, height: 22)
                            }
                            .buttonStyle(.bordered)
                            .tint(direction == selected ? .accentColor : .gray)
                        } else {
                            Color.clear.frame(width: 44, height: 30)
                        }
                    }
                }
            }
        }
    }
}

private struct KeyBadge: View {
    let name: String
    var dimmed = false
    var highlighted = false

    var body: some View {
        Text(name)
            .font(.system(.callout, design: .rounded).weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(highlighted ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.2)))
            .foregroundColor(dimmed ? .secondary : .primary)
    }
}

private func text(_ key: String, _ value: String) -> String {
    NSLocalizedString(key, tableName: "Playtools", value: value, comment: "")
}
