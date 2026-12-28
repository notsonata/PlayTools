//
//  EditorScreenSections.swift
//  PlayTools
//
//  Panel sections for screen detection, the pointer, and how the editor shows the game
//  (snapshot, labels while playing).
//

import SwiftUI

// PlayTools has its own `Button` (a keymap element), so SwiftUI's is always written in full here

/// A snapshot of the game to lay buttons out on, and the switch for labels while playing
struct EditorViewSection: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(text("editor.view.inGameLabels", "Show labels while playing"), isOn: Binding(
                get: { state.inGameLabels },
                set: { editor.setInGameLabels($0) }))

            HStack(spacing: 6) {
                SwiftUI.Button {
                    editor.takeSnapshot()
                } label: {
                    Label(state.hasSnapshot
                          ? text("editor.snapshot.retake", "Retake Snapshot")
                          : text("editor.snapshot.take", "Take Snapshot"),
                          systemImage: "camera")
                }
                .disabled(state.capturing)
                if state.hasSnapshot {
                    Spacer()
                    Toggle(text("editor.snapshot.show", "Show"), isOn: Binding(
                        get: { state.showingSnapshot },
                        set: { editor.setSnapshotVisible($0) }))
                        .fixedSize()
                    SwiftUI.Button {
                        editor.deleteSnapshot()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help(text("editor.snapshot.delete", "Delete this keymap's snapshot"))
                }
            }
            .buttonStyle(.bordered)

            hint(text("editor.snapshot.help",
                      "A snapshot keeps a moment for this keymap, like a fight, to lay it out on. It shows only "
                      + "after Take Snapshot, or with Show. The game keeps running behind it: iOS games can't "
                      + "be paused from outside."))
        }
    }
}

/// Parts of the screen to watch, and what each one does while it's on screen
struct EditorDetectionSection: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { state.detectionEnabled }, set: { editor.setDetectionEnabled($0) })) {
                Text(text("editor.detection.title", "Screen Detection"))
                    .font(.headline)
            }

            Toggle(text("editor.detection.status", "Show what's on screen while playing"), isOn: Binding(
                get: { state.showDetectionStatus }, set: { editor.setShowDetectionStatus($0) }))
            hint(text("editor.detection.status.help",
                      "To try detectors out: a bar at the top lists the ones on screen. A detector is only "
                      + "checked while it does something (switches a keymap, shows the pointer, or is an "
                      + "element's Active), or while this is on."))

            if state.detectors.isEmpty {
                hint(text("editor.detection.empty",
                          "A detector watches a piece of game UI that's only on screen in one situation, like the "
                          + "combat skill bar or a cutscene's skip button. While it's on screen it can switch "
                          + "keymaps, show the pointer, or turn on elements whose Active is set to it."))
            } else {
                ForEach(state.detectors, id: \.id) { detector in
                    DetectorRow(detector: detector, keymaps: state.keymapNames,
                                score: state.detectorScores[detector.id])
                    Divider()
                }
            }

            if state.selectingRegion {
                HStack {
                    Text(text("editor.auto.dragging", "Drag a box on the screen…"))
                        .foregroundColor(.accentColor)
                    Spacer()
                    SwiftUI.Button(text("editor.cancel", "Cancel")) { editor.cancelDetectorSelection() }
                }
            } else {
                HStack(spacing: 6) {
                    SwiftUI.Button {
                        editor.beginDetectorSelection()
                    } label: {
                        Label(text("editor.detection.add", "Add Detector"), systemImage: "viewfinder")
                    }
                    .disabled(state.capturing)
                    if !state.detectors.isEmpty {
                        SwiftUI.Button(text("editor.auto.check", "Check Now")) { editor.checkDetectors() }
                            .disabled(state.capturing)
                    }
                }
            }

            hint(state.showingSnapshot
                 ? text("editor.detection.snapshot",
                        "New detectors and Check Now use the snapshot, not the live game; Add Capture always "
                        + "samples the live game. Box the UI tightly, with as little game world as you can.")
                 : text("editor.detection.tips",
                        "Box the UI tightly, with as little game world as you can. Three captures are taken a "
                        + "moment apart; for more, use Add Capture when the world behind looks different."))
        }
        .buttonStyle(.bordered)
    }
}

private struct DetectorRow: View {
    let detector: ScreenDetector
    let keymaps: [String]
    let score: DetectorMatcher.Score?

    @ViewBuilder
    private func matchButton(_ match: ScreenDetector.Match, _ title: String) -> some View {
        if (detector.match ?? .normal) == match {
            SwiftUI.Button(title) { editor.setDetectorMatch(id: detector.id, match: match) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            SwiftUI.Button(title) { editor.setDetectorMatch(id: detector.id, match: match) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func methodButton(pixels: Bool, _ title: String) -> some View {
        if detector.comparesPixels == pixels {
            SwiftUI.Button(title) { editor.setDetectorComparesPixels(id: detector.id, pixels) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            SwiftUI.Button(title) { editor.setDetectorComparesPixels(id: detector.id, pixels) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    /// How alike the region looked in the latest check, and whether that's enough
    private func scoreText(_ score: DetectorMatcher.Score) -> String {
        var line = String(format: score.matches
                          ? text("editor.detector.onScreen", "On screen now: %ld%% alike")
                          : text("editor.detector.offScreen", "Not on screen now: %ld%% alike"),
                          score.percent)
        if !score.matches, detector.comparesPixels {
            let needed = Int(((detector.tolerance.pixels?.share ?? 0) * 100).rounded())
            line += String(format: text("editor.detector.needs", " (needs %ld%%)"), needed)
        }
        if let moved = score.movedBy {
            line += String(format: text("editor.detector.moved", ", found %ld, %ld px from its place"),
                           moved.dx, moved.dy)
        }
        return line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(detector.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Menu {
                    SwiftUI.Button(text("editor.detector.renameMenu", "Rename…")) {
                        editor.renameDetector(id: detector.id)
                    }
                    SwiftUI.Button(String(format: text("editor.detector.addCapture", "Add Capture (%ld so far)"),
                                          detector.samples.count)) {
                        editor.addDetectorSample(id: detector.id)
                    }
                    Divider()
                    SwiftUI.Button(role: .destructive) {
                        editor.deleteDetector(id: detector.id)
                    } label: {
                        Text(text("editor.detector.delete", "Delete"))
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            Picker(text("editor.detector.keymap", "Switches to"), selection: Binding(
                get: { detector.keymap ?? "" },
                set: { editor.setDetectorKeymap(id: detector.id, keymap: $0.isEmpty ? nil : $0) })) {
                Text(text("editor.detector.noKeymap", "No keymap")).tag("")
                ForEach(keymaps, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .pickerStyle(.menu)

            // Plain buttons: a segmented picker doesn't show its selection properly in games
            HStack(spacing: 4) {
                Text(text("editor.detector.match", "Match"))
                Spacer()
                matchButton(.strict, text("editor.trigger.strict", "Exact"))
                matchButton(.normal, text("editor.trigger.normal", "Normal"))
                matchButton(.loose, text("editor.trigger.loose", "Loose"))
            }

            HStack(spacing: 4) {
                Text(text("editor.detector.method", "Compare by"))
                Spacer()
                methodButton(pixels: false, text("editor.detector.method.shapes", "Shapes"))
                methodButton(pixels: true, text("editor.detector.method.pixels", "Pixels"))
            }
            hint(detector.comparesPixels
                 ? text("editor.detector.method.pixels.help",
                        "Pixels: best for solid menus and dialogs that don't move.")
                 : text("editor.detector.method.shapes.help",
                        "Shapes: best for see-through HUD over the game."))

            if detector.hasEmptyCaptures {
                Label(text("editor.detector.empty",
                           "Its captures are empty, from an earlier build. Delete it and add it again."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
            }

            if detector.keymap == nil && !(detector.showsPointer ?? false) {
                hint(text("editor.detector.unused",
                          "Unless an element's Active uses it, this does nothing yet: pick a keymap above, "
                          + "or turn it on under Pointer."))
            }

            if let score = score {
                Label(scoreText(score), systemImage: score.matches ? "checkmark.circle.fill" : "xmark.circle")
                    .font(.caption)
                    .foregroundColor(score.matches ? .green : .secondary)
            }
        }
    }
}

/// Everything about the pointer: the toggle key, the hold key, and showing it automatically
struct EditorPointerSection: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text("editor.pointer.title", "Pointer"))
                .font(.headline)

            Toggle(text("editor.pointer.option", "Option (⌥) shows and hides it"), isOn: Binding(
                get: { state.pointer.optionToggles ?? true },
                set: { editor.setOptionTogglesPointer($0) }))

            Picker(text("editor.pointer.hold", "Show while holding"), selection: Binding(
                get: { state.pointer.holdKey ?? state.defaultPointerHoldKey },
                set: { editor.setPointerHoldKey($0) })) {
                Text(text("settings.cursorPeek.command", "Command")).tag("command")
                Text(text("settings.cursorPeek.control", "Control")).tag("control")
                Text(text("settings.cursorPeek.shift", "Shift")).tag("shift")
                Text(text("settings.cursorPeek.off", "Off")).tag("off")
            }
            .pickerStyle(.menu)

            Text(text("editor.pointer.auto", "Show it automatically while on screen:"))
            if state.detectors.isEmpty {
                hint(text("editor.pointer.auto.empty",
                          "Add a detector under Screen Detection first, for example on a cutscene's skip button."))
            } else {
                ForEach(state.detectors, id: \.id) { detector in
                    Toggle(detector.name, isOn: Binding(
                        get: { detector.showsPointer ?? false },
                        set: { editor.setDetectorShowsPointer(id: detector.id, $0) }))
                }
            }
            hint(text("editor.pointer.help", "These apply to every keymap of this game."))
        }
    }
}

private func hint(_ string: String) -> some View {
    Text(string)
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

private func text(_ key: String, _ value: String) -> String {
    NSLocalizedString(key, tableName: "Playtools", value: value, comment: "")
}
