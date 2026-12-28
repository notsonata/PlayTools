//
//  NativeInput.swift
//  PlayTools
//
//  Gives the game the real mouse and keyboard instead of turning them into touches.
//
//  Pointer locked: movement, buttons and scrolling reach the game through GameController, and
//  clicks don't also become touches. Pointer free: clicks are touches, for menus, and the game's
//  mouse handlers are silent. The keyboard always goes to the game, except while typing.
//

import Foundation
import UIKit

final class NativeInput {
    static let shared = NativeInput()

    private var locked = false
    /// The player's choice. The pointer is still free while something below needs it.
    private var wantsLock = false
    private var peeking = false
    private var typing = false
    private var windowActive = true

    /// Mouse buttons whose press became a touch, so the release does too
    private var touchButtons = Set<Int>()
    private var framesUntilWrap = 0

    func initialize() {
        guard let plugin = AKInterface.shared else { return }
        // 50, the default, leaves movement unchanged
        PTNativeInput.mouseScale = PlaySettings.shared.sensitivity * 2

        plugin.setupKeyboard(keyboard: { _, _, isRepeat, _ in
            // The game reads keys from GameController. Repeats are only useful in text fields.
            isRepeat && !self.typing
        }, swapMode: {
            if !self.typing {
                self.wantsLock.toggle()
                self.update()
            }
            return false
        })
        plugin.setupMouseMoved { _, _ in self.locked }
        plugin.setupScrollWheel { _, _ in self.locked }
        plugin.setupMouseButton(left: true, right: false, handleButton)
        plugin.setupMouseButton(left: false, right: true, handleButton)
        plugin.setupMouseButton(left: false, right: false, handleButton)

        observeWindow()
        observeTyping()

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if !self.wantsLock {
                Toast.showHint(title: NSLocalizedString("hint.nativeInput.title", tableName: "Playtools",
                                                        value: "Native mouse and keyboard", comment: ""),
                               text: [NSLocalizedString("hint.nativeInput.content", tableName: "Playtools",
                                                        value: "Press option ⌥ to lock or free the pointer",
                                                        comment: "")],
                               timeout: 8)
            }
        }
    }

    /// Called every frame
    func poll() {
        // The game sets its handlers when it likes, and again when a mouse connects
        framesUntilWrap -= 1
        if framesUntilWrap <= 0 {
            framesUntilWrap = 30
            PTNativeInput.wrapHandlers()
        }

        // Holding Command frees the pointer, unless that's turned off
        let held = PlaySettings.shared.cursorPeekKey != "off" && AKInterface.shared?.cmdPressed == true
        if held != peeking {
            peeking = held
            update()
        }
    }

    func showStatus() {
        Toast.showHint(title: locked ? "Native input: pointer locked\n" : "Native input: pointer free\n",
                       text: PTNativeInput.status(), timeout: 10)
    }

    /// Returns whether to keep the click from becoming a touch
    private func handleButton(id: Int, pressed: Bool) -> Bool {
        if pressed {
            if locked {
                return true
            }
            touchButtons.insert(id)
            return false
        }
        return touchButtons.remove(id) == nil
    }

    private func update() {
        let shouldLock = wantsLock && !peeking && !typing && windowActive
        PTNativeInput.keyboardEnabled = !typing
        guard shouldLock != locked, let plugin = AKInterface.shared else { return }
        locked = shouldLock
        PTNativeInput.mouseEnabled = shouldLock
        if shouldLock {
            plugin.hideCursor()
        } else {
            plugin.unhideCursor()
        }
        if screen.fullscreen {
            screen.switchDock(!shouldLock)
        }
    }

    private func observeWindow() {
        let centre = NotificationCenter.default
        centre.addObserver(forName: NSNotification.Name("NSWindowDidBecomeKeyNotification"),
                           object: nil, queue: .main) { _ in
            self.windowActive = true
            self.update()
        }
        centre.addObserver(forName: NSNotification.Name("NSWindowDidResignKeyNotification"),
                           object: nil, queue: .main) { _ in
            self.windowActive = false
            self.update()
        }
    }

    private func observeTyping() {
        let centre = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { _ in
                self.typing = true
                self.update()
            }
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { _ in
                self.typing = false
                self.update()
            }
        }
    }
}
