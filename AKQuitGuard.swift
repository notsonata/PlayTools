//
//  AKQuitGuard.swift
//  AKInterface
//
//  Command-Q and Command-W only quit the game when held. A short press shows a popup saying so,
//  so a stray shortcut while holding Command for the pointer can't close the game.
//

import AppKit

final class AKQuitGuard {
    static let keyQ: UInt16 = 12
    static let keyW: UInt16 = 13
    private static let holdDuration: TimeInterval = 1.0

    private var heldKey: UInt16?
    private var holdStart: Date?
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?

    private var panel: NSPanel?
    private var label: NSTextField?
    private var progress: NSProgressIndicator?

    static func guards(_ keyCode: UInt16) -> Bool {
        keyCode == keyQ || keyCode == keyW
    }

    /// Command-Q or Command-W went down
    func keyDown(_ keyCode: UInt16, isRepeat: Bool) {
        guard !isRepeat, heldKey == nil else { return }
        heldKey = keyCode
        holdStart = Date()
        show(text: keyCode == AKQuitGuard.keyQ ? "Hold ⌘Q to quit" : "Hold ⌘W to quit")
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func keyUp(_ keyCode: UInt16) {
        if keyCode == heldKey {
            cancel()
        }
    }

    func commandReleased() {
        if heldKey != nil {
            cancel()
        }
    }

    private func tick() {
        guard let holdStart else { return }
        let fraction = min(Date().timeIntervalSince(holdStart) / AKQuitGuard.holdDuration, 1)
        progress?.doubleValue = fraction
        if fraction >= 1 {
            stopTimer()
            label?.stringValue = "Quitting…"
            NSApplication.shared.terminate(nil)
        }
    }

    private func cancel() {
        stopTimer()
        progress?.doubleValue = 0
        scheduleHide(after: 1.2)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        heldKey = nil
        holdStart = nil
    }

    // MARK: Popup

    private func show(text: String) {
        hideWork?.cancel()
        hideWork = nil
        let panel = self.panel ?? makePanel()
        label?.stringValue = text
        progress?.doubleValue = 0
        position(panel)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func scheduleHide(after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                if self?.heldKey == nil {
                    panel.orderOut(nil)
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func position(_ panel: NSPanel) {
        let size = panel.frame.size
        let window = NSApplication.shared.keyWindow
            ?? NSApplication.shared.mainWindow
            ?? NSApplication.shared.windows.first(where: { $0.isVisible && $0 !== panel })
        let area = window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let origin = NSPoint(x: area.midX - size.width / 2,
                             y: area.maxY - size.height - min(120, area.height / 4))
        panel.setFrameOrigin(origin)
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 260, height: 66)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.frame = NSRect(x: 12, y: 30, width: size.width - 24, height: 22)

        let progress = NSProgressIndicator(frame: NSRect(x: 24, y: 14, width: size.width - 48, height: 10))
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small

        background.addSubview(label)
        background.addSubview(progress)
        panel.contentView = background

        self.panel = panel
        self.label = label
        self.progress = progress
        return panel
    }
}
