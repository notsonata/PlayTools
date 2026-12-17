//
//  EditorScreenTools.swift
//  PlayTools
//
//  Editor tools that work with the game screen: snapshots to build a layout on, screen triggers
//  for automatic keymap switching, labels instead of circles, and per-camera sensitivity.
//

import UIKit

extension EditorController {

    // MARK: - Labels

    /// Label instead of a circle, for the selected element
    func setLabel(_ enabled: Bool) {
        guard let control = focusedControl else { return }
        recordUndo()
        let inGame = control.display?.inGame ?? false
        control.setDisplay(enabled || inGame ? ElementDisplay(label: enabled, inGame: inGame) : nil)
        refreshState()
    }

    /// Show the selected element's key name while playing
    func setLabelInGame(_ enabled: Bool) {
        guard let control = focusedControl else { return }
        recordUndo()
        let label = control.display?.label ?? false
        control.setDisplay(enabled || label ? ElementDisplay(label: label, inGame: enabled) : nil)
        refreshState()
    }

    /// Turns all labels shown while playing on or off, without changing which elements have one
    func setInGameLabels(_ enabled: Bool) {
        InGameLabels.enabled = enabled
        state.inGameLabels = enabled
    }

    // MARK: - Camera

    func setCameraSensitivity(_ value: CGFloat?) {
        guard let camera = focusedControl as? MouseAreaModel else { return }
        camera.setSensitivity(value)
        refreshState()
    }

    // MARK: - Capturing the game

    /// Captures the game with the editor hidden, so it isn't in the picture
    func captureGame(maxWidth: Int, completion: @escaping (CGImage?) -> Void) {
        guard let plugin = AKInterface.shared else { return }
        guard plugin.screenCaptureAllowed else {
            plugin.requestScreenCaptureAccess()
            Toast.showHint(title: AutoSwitcher.permissionTitle, text: [AutoSwitcher.permissionText])
            return
        }
        guard !state.capturing else { return }
        state.capturing = true
        let window = editorWindow
        window?.alpha = 0
        // Give the game a frame to draw without the editor on top
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            plugin.captureWindow(maxWidth: maxWidth) { image in
                DispatchQueue.main.async {
                    window?.alpha = 1
                    self.state.capturing = false
                    if image == nil {
                        Toast.showHint(title: text("editor.capture.failed", "Couldn't capture the game window"))
                    }
                    completion(image)
                }
            }
        }
    }

    // MARK: - Snapshot

    private static let showSnapshotKey = "PlayTools.EditorShowSnapshot"

    static func snapshotURL(for keymapName: String) -> URL {
        keymap.baseURL.appendingPathComponent(".snapshots", isDirectory: true)
            .appendingPathComponent(keymapName).appendingPathExtension("png")
    }

    static func moveSnapshot(from oldName: String, to newName: String) {
        try? FileManager.default.moveItem(at: snapshotURL(for: oldName), to: snapshotURL(for: newName))
    }

    static func removeSnapshotFile(for keymapName: String) {
        try? FileManager.default.removeItem(at: snapshotURL(for: keymapName))
    }

    /// Freezes the game screen behind the editor, and keeps it for this keymap
    func takeSnapshot() {
        let name = keymap.currentKeymapName
        captureGame(maxWidth: 0) { image in
            guard let image = image else { return }
            let picture = UIImage(cgImage: image)
            let url = EditorController.snapshotURL(for: name)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? picture.pngData()?.write(to: url, options: .atomic)
            UserDefaults.standard.set(true, forKey: EditorController.showSnapshotKey)
            self.showSnapshot(picture)
            self.refreshState()
        }
    }

    func setSnapshotVisible(_ visible: Bool) {
        UserDefaults.standard.set(visible, forKey: EditorController.showSnapshotKey)
        refreshScreenTools()
    }

    func deleteSnapshot() {
        EditorController.removeSnapshotFile(for: keymap.currentKeymapName)
        hideSnapshot()
        refreshState()
    }

    private func showSnapshot(_ picture: UIImage) {
        guard let window = editorWindow else { return }
        let imageView = snapshotView ?? UIImageView(frame: window.bounds)
        imageView.image = picture
        imageView.contentMode = .scaleToFill
        imageView.frame = window.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.isUserInteractionEnabled = false
        if imageView.superview == nil {
            window.insertSubview(imageView, at: 0)
        }
        snapshotView = imageView
        state.showingSnapshot = true
    }

    private func hideSnapshot() {
        snapshotView?.removeFromSuperview()
        snapshotView = nil
        state.showingSnapshot = false
    }

    private var shownSnapshot: CGImage? {
        snapshotView?.image?.cgImage
    }

    // MARK: - Opening, closing, changing keymaps

    /// Shows the current keymap's snapshot (if wanted) and trigger outlines
    func refreshScreenTools() {
        let url = EditorController.snapshotURL(for: keymap.currentKeymapName)
        if UserDefaults.standard.bool(forKey: EditorController.showSnapshotKey),
           let picture = UIImage(contentsOfFile: url.path) {
            showSnapshot(picture)
        } else {
            hideSnapshot()
        }
        cancelTriggerSelection()
        updateTriggerOverlay()
    }

    func closeScreenTools() {
        cancelTriggerSelection()
        hideSnapshot()
        triggerOverlay?.removeFromSuperview()
        triggerOverlay = nil
        state.triggerDifferences = [:]
    }

    // MARK: - Screen triggers

    func setAutoSwitch(_ enabled: Bool) {
        KeymapBindings.shared.autoSwitchEnabled = enabled
        refreshState()
    }

    func beginTriggerSelection() {
        guard let window = editorWindow, regionSelector == nil else { return }
        let selector = RegionSelectView(frame: window.bounds) { [weak self] rect in
            // Not while the drag gesture that finished is still being handled
            DispatchQueue.main.async {
                self?.finishTriggerSelection(rect)
            }
        }
        selector.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let panel = panelContainer {
            window.insertSubview(selector, belowSubview: panel)
        } else {
            window.addSubview(selector)
        }
        regionSelector = selector
        state.selectingRegion = true
    }

    func cancelTriggerSelection() {
        regionSelector?.removeFromSuperview()
        regionSelector = nil
        state.selectingRegion = false
    }

    private func finishTriggerSelection(_ rect: CGRect) {
        cancelTriggerSelection()
        guard let window = editorWindow, window.bounds.width > 0, window.bounds.height > 0 else { return }
        guard rect.width >= 6, rect.height >= 6 else {
            Toast.showHint(title: text("editor.trigger.tooSmall", "Drag a bigger box"))
            return
        }
        let bounds = window.bounds
        let region = CGRect(x: rect.minX / bounds.width, y: rect.minY / bounds.height,
                            width: rect.width / bounds.width, height: rect.height / bounds.height)
        let name = keymap.currentKeymapName

        let makeTrigger: (CGImage) -> Void = { image in
            guard let image = TriggerSampler.normalized(image) else { return }
            let grid = TriggerSampler.grid(for: region, in: image)
            guard let sample = TriggerSampler.sample(image, rect: region,
                                                     columns: grid.columns, rows: grid.rows) else {
                Toast.showHint(title: text("editor.capture.failed", "Couldn't capture the game window"))
                return
            }
            KeymapBindings.shared.addTrigger(ScreenTrigger(
                id: UUID().uuidString, keymap: name,
                originX: Double(region.minX), originY: Double(region.minY),
                width: Double(region.width), height: Double(region.height),
                columns: grid.columns, rows: grid.rows, sample: sample, match: .normal))
            self.refreshState()
            self.updateTriggerOverlay()
            Toast.showHint(title: text("editor.trigger.added", "Screen trigger added"),
                           text: [String(format: text("editor.trigger.added.text",
                                                      "While this part of the screen looks like it does now, "
                                                      + "“%@” is used."), name)])
        }

        // With a snapshot showing, the trigger is made from the snapshot
        if let snapshot = shownSnapshot {
            makeTrigger(snapshot)
        } else {
            captureGame(maxWidth: TriggerSampler.captureWidth) { image in
                if let image = image {
                    makeTrigger(image)
                }
            }
        }
    }

    func deleteTrigger(id: String) {
        KeymapBindings.shared.removeTrigger(id: id)
        refreshState()
        updateTriggerOverlay()
    }

    func setTriggerMatch(_ match: ScreenTrigger.Match, id: String) {
        KeymapBindings.shared.setMatch(match, forTrigger: id)
        refreshState()
    }

    /// Compares each trigger with the game screen now, or with the snapshot if it's showing
    func checkTriggers() {
        let triggers = state.triggers
        let compare: (CGImage) -> Void = { image in
            guard let image = TriggerSampler.normalized(image) else { return }
            var differences: [String: Double] = [:]
            for trigger in triggers {
                differences[trigger.id] = TriggerSampler.difference(of: trigger, in: image)
            }
            self.state.triggerDifferences = differences
        }
        if let snapshot = shownSnapshot {
            compare(snapshot)
        } else {
            captureGame(maxWidth: TriggerSampler.captureWidth) { image in
                if let image = image {
                    compare(image)
                }
            }
        }
    }

    func updateTriggerOverlay() {
        triggerOverlay?.removeFromSuperview()
        triggerOverlay = nil
        guard let window = editorWindow, let root = window.rootViewController?.view,
              !state.triggers.isEmpty else { return }
        let overlay = UIView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        let bounds = window.bounds
        for (index, trigger) in state.triggers.enumerated() {
            let rect = CGRect(x: trigger.originX * bounds.width, y: trigger.originY * bounds.height,
                              width: trigger.width * bounds.width, height: trigger.height * bounds.height)
            let outline = CAShapeLayer()
            outline.path = UIBezierPath(rect: rect).cgPath
            outline.strokeColor = UIColor.systemYellow.cgColor
            outline.fillColor = UIColor.systemYellow.withAlphaComponent(0.08).cgColor
            outline.lineDashPattern = [6, 4]
            outline.lineWidth = 2
            overlay.layer.addSublayer(outline)

            let label = UILabel()
            label.text = " " + String(format: text("editor.trigger.name", "Trigger %ld"), index + 1) + " "
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .black
            label.backgroundColor = .systemYellow
            label.sizeToFit()
            label.frame.origin = CGPoint(x: rect.minX, y: max(rect.minY - label.frame.height - 2, 0))
            overlay.addSubview(label)
        }
        window.insertSubview(overlay, belowSubview: root)
        triggerOverlay = overlay
    }
}

/// Covers the screen while a new trigger's region is dragged out
final class RegionSelectView: UIView {
    private let onFinish: (CGRect) -> Void
    private let outline = CAShapeLayer()
    private let instructions = UILabel()
    private var start: CGPoint?

    init(frame: CGRect, onFinish: @escaping (CGRect) -> Void) {
        self.onFinish = onFinish
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.15)

        outline.strokeColor = UIColor.systemYellow.cgColor
        outline.fillColor = UIColor.systemYellow.withAlphaComponent(0.15).cgColor
        outline.lineDashPattern = [6, 4]
        outline.lineWidth = 2
        layer.addSublayer(outline)

        instructions.text = "  " + text("editor.trigger.instructions",
                                         "Drag a box around something that's only on screen when this keymap "
                                         + "should be used") + "  "
        instructions.font = .systemFont(ofSize: 13, weight: .semibold)
        instructions.textColor = .white
        instructions.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        instructions.layer.cornerRadius = 8
        instructions.layer.masksToBounds = true
        instructions.textAlignment = .center
        addSubview(instructions)

        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = instructions.sizeThatFits(CGSize(width: bounds.width - 40, height: 60))
        instructions.frame = CGRect(x: (bounds.width - size.width) / 2, y: 20,
                                    width: size.width, height: size.height + 12)
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            start = gesture.location(in: self).applying(
                CGAffineTransform(translationX: -gesture.translation(in: self).x,
                                  y: -gesture.translation(in: self).y))
            instructions.isHidden = true
        case .changed:
            outline.path = UIBezierPath(rect: selection(to: point)).cgPath
        case .ended:
            onFinish(selection(to: point))
        case .cancelled, .failed:
            outline.path = nil
            instructions.isHidden = false
        default:
            break
        }
    }

    private func selection(to point: CGPoint) -> CGRect {
        guard let start = start else { return .zero }
        return CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                      width: abs(point.x - start.x), height: abs(point.y - start.y))
            .intersection(bounds)
    }
}

private func text(_ key: String, _ value: String) -> String {
    NSLocalizedString(key, tableName: "Playtools", value: value, comment: "")
}
