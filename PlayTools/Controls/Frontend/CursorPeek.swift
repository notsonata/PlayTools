//
//  CursorPeek.swift
//  PlayTools
//
//  Holding a key (Command by default) shows the pointer while the game has it hidden, so you can
//  click something without toggling with Option. Letting go hides it again.
//

import Foundation

final class CursorPeek {
    static let shared = CursorPeek()

    enum Key: String {
        case command, control, shift, off
    }

    /// Chosen in the keymap editor's Pointer section, or else in PlayCover's settings
    var key: Key {
        Key(rawValue: KeymapBindings.shared.pointer.holdKey ?? PlaySettings.shared.cursorPeekKey as String) ?? .command
    }

    private var showing = false
    private var lastCommandState = false

    /// Called every frame. Command can't be seen as a key event, so its state is polled.
    func poll() {
        guard let plugin = AKInterface.shared else { return }
        guard key == .command else {
            // Switched away from Command while it was held
            if lastCommandState {
                lastCommandState = false
                update(held: false)
            }
            return
        }
        let held = plugin.cmdPressed
        if held != lastCommandState {
            lastCommandState = held
            update(held: held)
        }
    }

    /// Called for every key event while keymapping is active
    func handleKey(keycode: UInt16, pressed: Bool) {
        switch key {
        case .control where keycode == 59 || keycode == 62,
             .shift where keycode == 56 || keycode == 60:
            update(held: pressed)
        default:
            break
        }
    }

    private func update(held: Bool) {
        if held, !showing, mode == .cameraRotate {
            showing = true
            mode.set(.arbitraryClick)
        } else if !held, showing {
            showing = false
            // Only hide it again if nothing else, like a text field, changed the mode meanwhile
            if mode == .arbitraryClick {
                mode.set(.cameraRotate)
            }
        }
    }
}
