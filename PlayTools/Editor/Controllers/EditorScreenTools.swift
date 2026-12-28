//
//  EditorScreenTools.swift
//  PlayTools
//
//  Editor tools that work with the game screen: snapshots to build a layout on, screen detectors,
//  pointer settings, labels instead of circles, and per-camera sensitivity.
//

// swiftlint:disable file_length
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
        captureGame(maxWidth: maxWidth, count: 1) { images in
            completion(images.first)
        }
    }

    /// Several captures a moment apart, with the editor hidden the whole time. What changes between
    /// them (the game world moving) is left out of a detector, what stays (the UI) is kept.
    func captureGame(maxWidth: Int, count: Int, interval: TimeInterval = 0.35,
                     completion: @escaping ([CGImage]) -> Void) {
        guard let plugin = AKInterface.shared else { return }
        guard plugin.screenCaptureAllowed else {
            // PlayCover's setup screen explains it when PlayCover takes the request: no hint on top
            AKInterface.requestScreenCaptureAccess { handled in
                guard !handled else { return }
                Toast.showHint(title: ScreenDetection.permissionTitle, text: [ScreenDetection.permissionText])
            }
            return
        }
        guard !state.capturing else { return }
        state.capturing = true
        let window = editorWindow
        window?.alpha = 0
        var images: [CGImage] = []

        func finish() {
            window?.alpha = 1
            self.state.capturing = false
            if images.isEmpty {
                Toast.showHint(title: text("editor.capture.failed", "Couldn't capture the game window"))
            }
            completion(images)
        }
        func next(_ remaining: Int) {
            plugin.captureWindow(maxWidth: maxWidth) { image in
                DispatchQueue.main.async {
                    if let image = image {
                        images.append(image)
                    }
                    if remaining > 1 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { next(remaining - 1) }
                    } else {
                        finish()
                    }
                }
            }
        }
        // Give the game a frame to draw without the editor on top
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            next(max(count, 1))
        }
    }

    // MARK: - Snapshot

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

    /// Captures the game, keeps it for this keymap and shows it behind the editor. The only way a
    /// snapshot is taken: opening the editor never captures anything.
    func takeSnapshot() {
        let name = keymap.currentKeymapName
        let session = editorSession
        captureGame(maxWidth: 0) { image in
            guard let image = image else { return }
            let picture = UIImage(cgImage: image)
            let url = EditorController.snapshotURL(for: name)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            do {
                try picture.pngData()?.writeReplacing(url)
            } catch {
                NSLog("[PlayTools] Failed to save snapshot: \(error)")
                DispatchQueue.main.async {
                    Toast.showOver(msg: "Couldn't save the snapshot: \(error.localizedDescription)")
                }
            }
            // Kept even if the editor closed meanwhile, but only shown in the session and keymap it was
            // taken for. From an earlier session it's still offered (Show, Retake), just not put up.
            guard self.editorMode, keymap.currentKeymapName == name else { return }
            guard self.editorSession == session else {
                self.refreshState()
                return
            }
            self.showSavedSnapshot = true
            self.showSnapshot(picture)
            self.refreshState()
        }
    }

    func setSnapshotVisible(_ visible: Bool) {
        showSavedSnapshot = visible
        refreshScreenTools()
    }

    func deleteSnapshot() {
        EditorController.removeSnapshotFile(for: keymap.currentKeymapName)
        hideSnapshot()
        refreshState()
        refreshScreenTools()
    }

    func showSnapshot(_ picture: UIImage) {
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

    func hideSnapshot() {
        snapshotView?.removeFromSuperview()
        snapshotView = nil
        state.showingSnapshot = false
    }

    var shownSnapshot: CGImage? {
        snapshotView?.image?.cgImage
    }

    // MARK: - Opening, closing, changing keymaps

    /// Shows the current keymap's snapshot if it was asked for in this editor session (Take Snapshot or
    /// Show), else the live game, and detector outlines
    func refreshScreenTools() {
        let url = EditorController.snapshotURL(for: keymap.currentKeymapName)
        if showSavedSnapshot, let picture = UIImage(contentsOfFile: url.path) {
            showSnapshot(picture)
        } else {
            hideSnapshot()
        }
        cancelDetectorSelection()
        updateDetectorOverlay()
        // Until Check is used: how detectors scored in the last check while playing
        if state.detectorScores.isEmpty {
            state.detectorScores = ScreenDetection.shared.lastScores
        }
    }

    func closeScreenTools() {
        cancelDetectorSelection()
        // The next time the editor opens it shows the live game again
        showSavedSnapshot = false
        editorSession += 1
        hideSnapshot()
        triggerOverlay?.removeFromSuperview()
        triggerOverlay = nil
        state.detectorScores = [:]
    }

    // MARK: - Pointer

    func setOptionTogglesPointer(_ enabled: Bool) {
        var pointer = KeymapBindings.shared.pointer
        pointer.optionToggles = enabled ? nil : false
        KeymapBindings.shared.pointer = pointer
        refreshState()
    }

    /// command, control, shift or off; nil goes back to PlayCover's setting
    func setPointerHoldKey(_ key: String?) {
        var pointer = KeymapBindings.shared.pointer
        pointer.holdKey = key
        KeymapBindings.shared.pointer = pointer
        refreshState()
    }

    // MARK: - Screen detectors

    private static let maxSamples = 6

    func setDetectionEnabled(_ enabled: Bool) {
        KeymapBindings.shared.detectionEnabled = enabled
        refreshState()
    }

    func setShowDetectionStatus(_ enabled: Bool) {
        KeymapBindings.shared.showDetectionStatus = enabled
        refreshState()
    }

    func beginDetectorSelection() {
        guard let window = editorWindow, regionSelector == nil else { return }
        let selector = RegionSelectView(frame: window.bounds) { [weak self] rect in
            // Not while the drag gesture that finished is still being handled
            DispatchQueue.main.async {
                self?.finishDetectorSelection(rect)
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

    func cancelDetectorSelection() {
        regionSelector?.removeFromSuperview()
        regionSelector = nil
        state.selectingRegion = false
    }

    /// Reference captures for a region: the snapshot if one is showing, else a few live captures
    private func referenceImages(count: Int, completion: @escaping ([CGImage]) -> Void) {
        if let snapshot = shownSnapshot {
            completion(DetectorSampler.normalized(snapshot).map { [$0] } ?? [])
        } else {
            captureGame(maxWidth: DetectorSampler.captureWidth, count: count) { images in
                completion(images.compactMap(DetectorSampler.normalized))
            }
        }
    }

    private func finishDetectorSelection(_ rect: CGRect) {
        cancelDetectorSelection()
        guard let window = editorWindow, window.bounds.width > 0, window.bounds.height > 0 else { return }
        guard rect.width >= 8, rect.height >= 8 else {
            Toast.showHint(title: text("editor.trigger.tooSmall", "Drag a bigger box"))
            return
        }
        let bounds = window.bounds
        let region = CGRect(x: rect.minX / bounds.width, y: rect.minY / bounds.height,
                            width: rect.width / bounds.width, height: rect.height / bounds.height)

        referenceImages(count: 3) { images in
            guard let first = images.first else { return }
            let grid = DetectorSampler.grid(for: region, in: first)
            let samples = images.compactMap {
                DetectorSampler.sample($0, rect: region, columns: grid.columns, rows: grid.rows)
            }
            guard !samples.isEmpty else { return }
            let suggestion = String(format: text("editor.detector.defaultName", "Detector %ld"),
                                    KeymapBindings.shared.detectors.count + 1)
            self.promptName(title: text("editor.detector.nameTitle", "Name This Detector"), initial: suggestion,
                            action: text("editor.detector.save", "Save"), cleanName: false) { name in
                KeymapBindings.shared.addDetector(ScreenDetector(
                    id: UUID().uuidString, name: name,
                    originX: Double(region.minX), originY: Double(region.minY),
                    width: Double(region.width), height: Double(region.height),
                    columns: grid.columns, rows: grid.rows, samples: samples, match: .normal,
                    keymap: nil, showsPointer: nil, captureAspect: DetectorSampler.aspect(of: first)))
                self.refreshState()
                self.updateDetectorOverlay()
                Toast.showHint(title: String(format: text("editor.detector.added", "“%@” added"), name),
                               text: [text("editor.detector.added.text",
                                           "Choose what it does under Screen Detection, or pick it under Active "
                                           + "for an element.")])
            }
        }
    }

    /// Another reference capture, ideally with different game world behind the UI
    func addDetectorSample(id: String) {
        guard let detector = KeymapBindings.shared.detector(id: id) else { return }
        // Always the live game: another capture of the snapshot would add nothing
        captureGame(maxWidth: DetectorSampler.captureWidth) { image in
            guard let image = image.flatMap(DetectorSampler.normalized) else { return }
            // In a window of another shape: where the region is found now, or else where it's expected
            let references = ScreenDetection.shared.references
            _ = references.scores([detector], in: image, searchNow: true)
            let rect = references.region(of: detector, aspect: DetectorSampler.aspect(of: image))
            guard let sample = DetectorSampler.sample(image, rect: rect,
                                                      columns: detector.columns, rows: detector.rows) else { return }
            KeymapBindings.shared.updateDetector(id: id) { detector in
                detector.samples = Array((detector.samples + [sample]).suffix(EditorController.maxSamples))
            }
            self.refreshState()
            Toast.showHint(title: text("editor.detector.sampleAdded", "Capture added"))
        }
    }

    func renameDetector(id: String) {
        guard let detector = KeymapBindings.shared.detector(id: id) else { return }
        promptName(title: text("editor.detector.renameTitle", "Rename Detector"), initial: detector.name,
                   action: text("editor.detector.rename", "Rename"), cleanName: false) { name in
            KeymapBindings.shared.updateDetector(id: id) { $0.name = name }
            self.refreshState()
            self.updateDetectorOverlay()
        }
    }

    func deleteDetector(id: String) {
        KeymapBindings.shared.removeDetector(id: id)
        // Elements on screen that depended on it work always again
        for control in controls where control.activeWhen == id {
            control.setActiveWhen(nil)
        }
        refreshState()
        updateDetectorOverlay()
    }

    func setDetectorKeymap(id: String, keymap name: String?) {
        KeymapBindings.shared.updateDetector(id: id) { $0.keymap = name }
        refreshState()
    }

    func setDetectorMatch(id: String, match: ScreenDetector.Match) {
        KeymapBindings.shared.updateDetector(id: id) { $0.match = match }
        refreshState()
    }

    /// Compare the region pixel by pixel instead of by its outlines. Takes effect at the next check.
    func setDetectorComparesPixels(id: String, _ pixels: Bool) {
        KeymapBindings.shared.updateDetector(id: id) { $0.method = pixels ? ScreenDetector.pixelsMethod : nil }
        // Its score was worked out the other way
        state.detectorScores[id] = nil
        ScreenDetection.shared.forgetScore(id: id)
        refreshState()
    }

    func setDetectorShowsPointer(id: String, _ enabled: Bool) {
        KeymapBindings.shared.updateDetector(id: id) { $0.showsPointer = enabled ? true : nil }
        refreshState()
    }

    /// Checks every detector against the game screen now, or against the snapshot if it's showing
    func checkDetectors() {
        let detectors = KeymapBindings.shared.detectors
        referenceImages(count: 1) { images in
            guard let image = images.first else { return }
            self.state.detectorScores = ScreenDetection.shared.references.scores(detectors, in: image,
                                                                                 searchNow: true)
            self.updateDetectorOverlay()
        }
    }

    func updateDetectorOverlay() {
        triggerOverlay?.removeFromSuperview()
        triggerOverlay = nil
        let detectors = KeymapBindings.shared.detectors
        guard let window = editorWindow, let root = window.rootViewController?.view,
              !detectors.isEmpty else { return }
        let overlay = UIView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        let bounds = window.bounds
        let aspect = Double(bounds.width / bounds.height)
        for detector in detectors {
            let region = ScreenDetection.shared.references.region(of: detector, aspect: aspect)
            let rect = CGRect(x: region.minX * bounds.width, y: region.minY * bounds.height,
                              width: region.width * bounds.width, height: region.height * bounds.height)
            let outline = CAShapeLayer()
            outline.path = UIBezierPath(rect: rect).cgPath
            outline.strokeColor = UIColor.systemYellow.cgColor
            outline.fillColor = UIColor.systemYellow.withAlphaComponent(0.08).cgColor
            outline.lineDashPattern = [6, 4]
            outline.lineWidth = 2
            overlay.layer.addSublayer(outline)

            let label = UILabel()
            label.text = " \(detector.name) "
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
                                         "Drag a box tightly around a piece of UI that's only on screen in this "
                                         + "situation") + "  "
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
