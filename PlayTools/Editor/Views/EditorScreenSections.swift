//
//  EditorScreenSections.swift
//  PlayTools
//
//  Panel sections for how the editor shows the game (labels, snapshot) and for automatic
//  keymap switching with screen triggers.
//

import SwiftUI

// PlayTools has its own `Button` (a keymap element), so SwiftUI's is always written in full here

/// Labels instead of circles, and a frozen snapshot of the game to lay buttons out on
struct EditorViewSection: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(text("editor.view.inGameLabels", "Show labels while playing"), isOn: Binding(
                get: { state.inGameLabels },
                set: { editor.setInGameLabels($0) }))
            hint(text("editor.view.inGameLabels.help",
                      "Select an element to give it a label in the editor, while playing, or both."))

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
                      "A snapshot freezes the game screen behind the editor, so you can lay out a moment "
                      + "that's already over, like a fight. Each keymap keeps its own."))
        }
    }
}

/// Screen triggers that switch to the current keymap automatically
struct EditorAutoSwitchSection: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { state.autoSwitch }, set: { editor.setAutoSwitch($0) })) {
                Text(text("editor.auto.title", "Switch keymaps automatically"))
                    .font(.headline)
            }

            if state.triggers.isEmpty {
                hint(String(format: text("editor.auto.empty",
                                         "Add a screen trigger: drag a box around something that's only on screen "
                                         + "when “%@” should be used, like a combat skill bar. When it's gone, "
                                         + "the keymap from before comes back."), state.currentKeymap))
            } else {
                hint(String(format: text("editor.auto.list",
                                         "“%@” is used while any of these looks like it did:"), state.currentKeymap))
                ForEach(Array(state.triggers.enumerated()), id: \.element.id) { index, trigger in
                    TriggerRow(index: index, trigger: trigger, difference: state.triggerDifferences[trigger.id])
                }
            }

            if state.selectingRegion {
                HStack {
                    Text(text("editor.auto.dragging", "Drag a box on the screen…"))
                        .foregroundColor(.accentColor)
                    Spacer()
                    SwiftUI.Button(text("editor.cancel", "Cancel")) { editor.cancelTriggerSelection() }
                }
            } else {
                HStack(spacing: 6) {
                    SwiftUI.Button {
                        editor.beginTriggerSelection()
                    } label: {
                        Label(text("editor.auto.add", "Add Screen Trigger"), systemImage: "viewfinder")
                    }
                    .disabled(state.capturing)
                    if !state.triggers.isEmpty {
                        SwiftUI.Button(text("editor.auto.check", "Check Now")) { editor.checkTriggers() }
                            .disabled(state.capturing)
                    }
                }
            }

            if state.showingSnapshot {
                hint(text("editor.auto.snapshot", "New triggers and checks use the snapshot, not the live game."))
            }
        }
        .buttonStyle(.bordered)
    }
}

private struct TriggerRow: View {
    let index: Int
    let trigger: ScreenTrigger
    let difference: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(String(format: text("editor.trigger.name", "Trigger %ld"), index + 1))
                Spacer()
                Picker("", selection: Binding(
                    get: { trigger.match ?? .normal },
                    set: { editor.setTriggerMatch($0, id: trigger.id) })) {
                    Text(text("editor.trigger.strict", "Exact")).tag(ScreenTrigger.Match.strict)
                    Text(text("editor.trigger.normal", "Normal")).tag(ScreenTrigger.Match.normal)
                    Text(text("editor.trigger.loose", "Loose")).tag(ScreenTrigger.Match.loose)
                }
                .pickerStyle(.menu)
                .fixedSize()
                SwiftUI.Button {
                    editor.deleteTrigger(id: trigger.id)
                } label: {
                    Image(systemName: "trash")
                }
            }
            if let difference = difference {
                let matches = difference <= trigger.tolerance
                Label(String(format: matches
                             ? text("editor.trigger.matches", "Matches now (%ld%% different)")
                             : text("editor.trigger.noMatch", "Doesn't match now (%ld%% different)"),
                             Int((difference * 100).rounded())),
                      systemImage: matches ? "checkmark.circle.fill" : "xmark.circle")
                    .font(.caption)
                    .foregroundColor(matches ? .green : .secondary)
            }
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
