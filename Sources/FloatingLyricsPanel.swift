import AppKit
import SwiftUI
import Observation
import QuartzCore

/// Unlike a SwiftUI-managed titled window, this panel accepts the exact frame,
/// including negative coordinates and a top edge beyond the current screen.
final class UnconstrainedLyricsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

struct LyricScreenOrder: Equatable {
    let screenCenter: CGFloat
    let left: CGFloat
    let width: CGFloat
    let alignment: CGFloat

    func distances(for positions: [CGFloat]) -> [Double] {
        let distances = positions.map { abs(left + $0 - screenCenter) }
        guard let nearest = distances.min(), let farthest = distances.max(), farthest > nearest else {
            return Array(repeating: 0, count: positions.count)
        }
        return distances.map { Double((farthest - $0) / (farthest - nearest)) }
    }
}

@MainActor @Observable final class ScreenCharacterMotion {
    var progress: Double
    var offset: CGSize
    var active = false
    var visibilityTransition = false
    var layout: FloatingLyricLayout?
    @ObservationIgnored private var activeLineChanges = 0
    var changingLine: Bool { activeLineChanges > 0 }
    var pendingExit: (() -> Void)?
    var duration: TimeInterval = 1
    var screenCenter: CGFloat = 0
    var entering = true
    var rightFirst = false
    var centerFirst = false
    init(progress: Double, offset: CGSize) { self.progress = progress; self.offset = offset }

    func updateLayout(_ next: FloatingLyricLayout, animated: Bool, showsNextLine: Bool) {
        guard animated, let previous = layout,
              previous.currentLine?.id != next.currentLine?.id ||
              previous.showsDots != next.showsDots ||
              previous.showsSongInformation != next.showsSongInformation ||
              (showsNextLine && previous.nextLine?.id != next.nextLine?.id) else {
            layout = next
            return
        }
        // The row, focus and fade animations have different curves. Wait for
        // the entire transaction, including any outgoing row still on screen.
        activeLineChanges += 1
        var transaction = Transaction()
        transaction.addAnimationCompletion(criteria: .removed) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.activeLineChanges -= 1
                guard !self.changingLine else { return }
                let exit = self.pendingExit
                self.pendingExit = nil
                exit?()
            }
        }
        withTransaction(transaction) { layout = next }
    }
}

enum CharacterScreenTransition {
    static let pauseDelay: TimeInterval = 5
    // Keep the original one-second motion for short phrases. Each additional
    // word or character adds travel time instead of compressing the stagger.
    static func duration(for unitCount: Int) -> TimeInterval {
        let extra = Double(max(0, unitCount - 6))
        return 1 + 0.055 * extra
    }

    struct Placement {
        let travel: Double
        let opacity: Double
    }

    static func placement(_ progress: Double, distanceFromEdge fraction: Double,
                          entering: Bool, duration: TimeInterval) -> Placement {
        guard duration > 1 else {
            return Placement(travel: travelProgress(progress, distanceFromEdge: fraction, entering: entering),
                             opacity: 1)
        }
        // The same local clock runs backwards on exit. A reversal reuses the
        // original curve and position, so a word never jumps to a new path.
        let phase = min(1, max(0, progress * duration - fraction * (duration - 1)))
        let travel = entering
            ? 0.84 * (1 - pow(1 - phase, 3)) + 0.16 * progress
            : 1 - (0.12 * (1 - progress) + 0.88 * pow(1 - phase, 3))
        return Placement(travel: travel, opacity: opacity(at: phase))
    }

    static func travelProgress(_ progress: Double, index: Int, total: Int, rightFirst: Bool = false, centerFirst: Bool = false, entering: Bool = true) -> Double {
        let fraction = orderFraction(index: index, total: total, rightFirst: rightFirst, centerFirst: centerFirst)
        return travelProgress(progress, distanceFromEdge: fraction, entering: entering)
    }

    static func travelProgress(_ progress: Double, distanceFromEdge fraction: Double, entering: Bool) -> Double {
        let phase = min(1, max(0, progress))
        if entering {
            // Stagger the speed instead of holding a glyph at either end of the path.
            let motion = phase * (1 - 0.85 * fraction * (1 - phase))
            let eased = 1 - pow(1 - motion, 3)
            return 0.84 * eased + 0.16 * phase
        }
        // The innermost word falls first. Every word keeps moving until the fade finishes.
        let motion = (1 - phase) * (1 - 0.85 * (1 - fraction) * phase)
        return 1 - (0.12 * motion + 0.88 * motion * motion * motion)
    }

    private static func orderFraction(index: Int, total: Int, rightFirst: Bool, centerFirst: Bool) -> Double {
        let order = rightFirst ? max(0, total - 1 - index) : index
        let fraction: Double
        if centerFirst && total > 1 {
            fraction = min(1, abs(Double(index) - Double(total - 1) / 2) / (Double(total - 1) / 2))
        } else {
            fraction = total > 1 ? min(1, max(0, Double(order) / Double(total - 1))) : 0
        }
        return fraction
    }

    static func presetOrder(offsetX: CGFloat) -> (rightFirst: Bool, centerFirst: Bool) {
        if abs(offsetX) < 0.5 { return (false, true) }
        return (offsetX < 0, false)
    }
    static let travelDistance: CGFloat = 96

    static func opacity(at progress: Double) -> Double {
        let t = min(1, max(0, progress * 2))
        return t * t * (3 - 2 * t)
    }

}

enum PlayerReturnTarget {
    case none, top, menuBar, beyondTop

    static func resolve(mouse: NSPoint, player: NSRect, screen: NSRect, visible: NSRect) -> Self {
        guard mouse.x >= screen.minX, mouse.x < screen.maxX, mouse.y >= screen.minY else { return .none }
        // macOS may clamp the pointer to the last row of the display.
        if mouse.y >= screen.maxY - 1 { return .beyondTop }
        if mouse.y >= visible.maxY { return .menuBar }
        return player.maxY >= visible.maxY - 2 ? .top : .none
    }
}

@MainActor @Observable final class FloatingLyricsWindowController: NSObject {
    static let shared = FloatingLyricsWindowController()
    var model: DesktopAppModel?
    private(set) var panel: UnconstrainedLyricsPanel?
    private(set) var isVisible = false
    private var autoHidden = false
    var wantsLyricsVisible: Bool { isVisible && !autoHidden }
    var isShowingLyrics: Bool { wantsLyricsVisible || screenMotion.pendingExit != nil }
    var lyricsActionTitle: String { wantsLyricsVisible ? "关闭歌词" : "打开歌词" }
    private var pendingPause: DispatchWorkItem?
    private var lastPlaying: Bool?
    private(set) var detached = false
    private(set) var compactPlayer = false

    func setCompactPlayer(_ compact: Bool) {
        guard detached, compactPlayer != compact else { return }
        compactPlayer = compact
        StatusBarController.shared.setDetachedStatusIconHidden(!compact)
    }
    private var playerPanel: PlayerPanel?
    private var restoreLyrics = false


    private var returnHint: NSPanel?
    private var overReturnTarget = false
    private func screenForDrag(_ mouse: NSPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return screens.first(where: { $0.frame.contains(mouse) })
            ?? screens.first(where: { mouse.x >= $0.frame.minX && mouse.x < $0.frame.maxX && mouse.y >= $0.frame.maxY })
    }

    fileprivate func updateReturnTarget(at mouse: NSPoint = NSEvent.mouseLocation) {
        guard let panel = playerPanel else { return }
        let screen = screenForDrag(mouse)
        let zone = screen.map {
            PlayerReturnTarget.resolve(mouse: mouse, player: panel.frame, screen: $0.frame, visible: $0.visibleFrame)
        } ?? .none
        let target = zone != .none
        if target != overReturnTarget {
            overReturnTarget = target
            DispatchQueue.main.async { [weak panel] in
                guard let panel, self.playerPanel === panel, self.overReturnTarget == target else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    panel.animator().alphaValue = target ? 0.55 : 1
                }
            }
        }
        if target {
            if returnHint == nil {
                let hint = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 210, height: 30),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                hint.isOpaque = false
                hint.backgroundColor = .clear
                hint.ignoresMouseEvents = true
                hint.level = .floating
                let label = NSTextField(labelWithString: "松手放回状态栏")
                label.font = .systemFont(ofSize: 12, weight: .medium)
                label.alignment = .center
                label.frame = NSRect(x: 0, y: 6, width: 210, height: 18)
                let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 210, height: 30))
                background.material = .popover
                background.state = .active
                background.wantsLayer = true
                background.layer?.cornerRadius = 15
                background.layer?.masksToBounds = true
                background.addSubview(label)
                hint.contentView = background
                returnHint = hint
            }
            if let hint = returnHint, let screen {
                let origin = NSPoint(x: mouse.x - hint.frame.width / 2, y: screen.visibleFrame.maxY - hint.frame.height - 8)
                let bounds = DesktopFloatingLyricsWindowMetrics.contained(NSRect(origin: origin, size: hint.frame.size), in: screen.visibleFrame)
                if hint.frame.origin != bounds.origin { hint.setFrameOrigin(bounds.origin) }
            }
            if returnHint?.isVisible != true { returnHint?.orderFrontRegardless() }
        } else if returnHint?.isVisible == true {
            returnHint?.orderOut(nil)
        }
    }

    func dropPlayer(at mouse: NSPoint = NSEvent.mouseLocation) {
        returnHint?.orderOut(nil)
        overReturnTarget = false
        guard let panel = playerPanel, let screen = screenForDrag(mouse) ?? panel.screen ?? NSScreen.main else { return }
        panel.alphaValue = 1
        let zone = PlayerReturnTarget.resolve(mouse: mouse, player: panel.frame, screen: screen.frame, visible: screen.visibleFrame)
        if zone != .none {
            returnPlayerToStatusBar()
            return
        }
        var visible = screen.frame
        visible.origin.y += LyricsPanelSizing.handleSpace
        visible.size.height = screen.visibleFrame.maxY - visible.minY
        let adjusted = DesktopFloatingLyricsWindowMetrics.contained(panel.frame, in: visible)
        if adjusted != panel.frame { panel.setFrame(adjusted, display: true) }
    }

    func openPlayer(model: DesktopAppModel, source: NSWindow, handle: PlayerHandlePanel,
                    onComplete: (() -> Void)? = nil) {
        guard !detached else { playerPanel?.orderFrontRegardless(); return }
        let visible = source.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? source.frame
        let seed = handle.openingRect
        let tint = NSColor(handle.tint)
        // Start each detachment with the song header and two lyric lines.
        let height = LyricsPanelSizing.minimumLyricsHeight
        UserDefaults.standard.set(Double(height), forKey: "player.lyricsHeight")
        compactPlayer = false
        let panel = PlayerPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: LyricsPanelSizing.playerChromeHeight + height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Flowflow 独立播放器"
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosting = PlayerTouchView(rootView: TrayMenu(standalone: true, model: model, handle: panel.handle))
        hosting.trackTouches(for: panel.handle)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
        hosting.autoresizingMask = [.width, .height]
        let container = NSView(frame: hosting.frame)
        container.wantsLayer = true
        container.layer?.cornerRadius = 18
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.addSubview(hosting)
        panel.contentView = container
        playerPanel = panel
        restoreLyrics = isVisible
        if restoreLyrics { hide() }
        detached = true
        model.setPlayerVisible(true)
        DispatchQueue.main.async {
            guard self.detached else { return }
            StatusBarController.shared.setDetachedStatusIconHidden(true)
        }
        let size = panel.frame.size
        let destination = NSRect(x: seed.midX - size.width / 2, y: seed.midY - size.height / 2,
                                 width: size.width, height: size.height)
        let available = NSRect(x: visible.minX, y: visible.minY + LyricsPanelSizing.handleSpace,
                               width: visible.width, height: visible.height - LyricsPanelSizing.handleSpace)
        let target = DesktopFloatingLyricsWindowMetrics.contained(destination, in: available)
        panel.setFrame(target, display: false)
        panel.handle.setTint(handle.tint)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = container.layer else {
            panel.orderFrontRegardless()
            panel.handle.attach(to: panel)
            if panel.isVisible { onComplete?() }
            return
        }
        let duration = 0.36
        let start = seed.offsetBy(dx: -target.minX, dy: -target.minY)
        let end = container.bounds
        let mask = CAShapeLayer()
        let border = CAShapeLayer()
        mask.frame = end
        border.frame = end
        let initialPath = CGPath(roundedRect: start, cornerWidth: 7, cornerHeight: 7, transform: nil)
        let finalPath = CGPath(roundedRect: end, cornerWidth: 18, cornerHeight: 18, transform: nil)
        let expand = CABasicAnimation(keyPath: "path")
        expand.fromValue = initialPath
        expand.toValue = finalPath
        expand.duration = duration
        expand.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.74, 0.25, 1)
        mask.path = finalPath
        mask.fillColor = NSColor.black.cgColor
        border.path = finalPath
        border.fillColor = NSColor.clear.cgColor
        border.strokeColor = tint.cgColor
        border.lineWidth = 1.5
        border.opacity = 0
        let dissolve = CABasicAnimation(keyPath: "opacity")
        dissolve.fromValue = 1
        dissolve.toValue = 0
        dissolve.duration = duration
        dissolve.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        hosting.alphaValue = 0
        panel.handle.prepareForSwitch()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.backgroundColor = NSColor(PlayerSurface.background(dark: dark)).cgColor
        layer.mask = mask
        layer.addSublayer(border)
        mask.add(expand, forKey: "opening")
        border.add(expand, forKey: "opening")
        border.add(dissolve, forKey: "dissolve")
        panel.orderFrontRegardless()
        CATransaction.commit()
        let finish: @MainActor @Sendable () -> Void = { [weak self, weak panel] in
            guard let self, let panel, self.playerPanel === panel else { return }
            layer.mask = nil
            layer.backgroundColor = nil
            border.removeFromSuperlayer()
            panel.hasShadow = true
            panel.ignoresMouseEvents = false
            panel.handle.attach(to: panel)
            panel.handle.finishSwitch(onComplete: onComplete)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            hosting.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
    }

    func returnPlayerToStatusBar(onComplete: (() -> Void)? = nil) {
        guard detached else { return }
        let closing = playerPanel
        StatusBarController.shared.setDetachedStatusIconHidden(false)
        closing?.handle.blurForSwitch()
        closing?.handle.detach(preservingLayout: true)
        closing?.ignoresMouseEvents = true
        playerPanel = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.26
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if let closing {
                if let anchor = StatusBarController.shared.statusAnchor {
                    closing.animator().setFrameOrigin(NSPoint(x: anchor.x - closing.frame.width / 2, y: anchor.y - closing.frame.height))
                }
                closing.animator().alphaValue = 0
            }
        } completionHandler: { closing?.orderOut(nil) }
        returnHint?.orderOut(nil)
        returnHint = nil
        overReturnTarget = false
        detached = false
        compactPlayer = false
        model?.setPlayerVisible(false)
        DispatchQueue.main.async {
            guard !self.detached else { return }
            StatusBarController.shared.restoreStatusPopup(onComplete: onComplete)
        }
        if restoreLyrics { show() }
    }

    private var transitionFrame: NSRect?
    private var normalContainer: NSView?
    private var hostingView: NSView?
    private let screenMotion = ScreenCharacterMotion(progress: 1, offset: .zero)
    private var generation = 0
    private var visibilityLink: CADisplayLink?
    private var visibilityStarted: CFTimeInterval = 0
    private var visibilityOrigin: Double = 0
    private var visibilityTarget: Double = 1
    private var visibilityCompletion: (() -> Void)?
    private var pendingWidth: (CGFloat, FloatingLyricsTextAlignment)?
    private var pendingPreset: LyricsPositionPreset?
    private var pendingPresetReposition: DispatchWorkItem?
    private var cachedPresetFrames: [LyricsPositionPreset: NSRect] = [:]
    private var cachedPresetInk: [LyricsPositionPreset: NSRect] = [:]

    private let bottomInsetKey = "floatingLyrics.referenceBottomInset"
    private let topCenterInsetKey = "floatingLyrics.referenceTopCenterInsetV2"
    private let presetOffsetXKey = "floatingLyrics.presetOffsetX"
    private let presetCenterKey = "floatingLyrics.presetCenterOffset"
    private let presetOffsetYKey = "floatingLyrics.presetOffsetY"
    private let pendingPlacementKey = "floatingLyrics.pendingPresetPlacement"

    private func visibleInk(in panel: NSWindow) -> NSRect? {
        if let ink = DesktopFloatingLyricsInkHitView.inkBounds(in: panel.contentView, window: panel) {
            return ink
        }
        guard isVisible, let prefs = model?.settings.floatingLyrics else { return nil }
        let scale = CGFloat(prefs.fontScale)
        let diameter = max(12, 18 * scale)
        let width = min(panel.frame.width - 28, WaitingDotsLayout.width(diameter: diameter))
        let inset: CGFloat = prefs.textEffect == .glow
            ? max(14, min(30 * max(1, scale) * 2.5 + 4, max(14, panel.frame.width * 0.18))) : 14
        let x: CGFloat = switch prefs.textAlignment {
        case .leading: inset
        case .center: (panel.frame.width - width) / 2
        case .trailing: panel.frame.width - inset - width
        }
        return NSRect(x: x, y: (panel.frame.height - diameter - 8) / 2, width: width, height: diameter + 8)
    }

    func captureReferencePositionIfNeeded() {
        guard let panel, transitionFrame == nil, let screen = panel.screen ?? NSScreen.main,
              let localInk = DesktopFloatingLyricsInkHitView.inkBounds(in: panel.contentView, window: panel) else { return }
        let ink = panel.convertToScreen(localInk)
        if UserDefaults.standard.object(forKey: bottomInsetKey) == nil {
            UserDefaults.standard.set(ink.minY - screen.frame.minY, forKey: bottomInsetKey)
        }
        if UserDefaults.standard.object(forKey: topCenterInsetKey) == nil {
            UserDefaults.standard.set(screen.frame.maxY - ink.maxY, forKey: topCenterInsetKey)
        }
    }

    func applyPositionPreset(_ preset: LyricsPositionPreset) {
        if !wantsLyricsVisible || panel?.isVisible != true {
            // A closed panel has no live text bounds. Save the choice now and
            // calculate its anchor from the next lyrics before showing them.
            cancelScheduledPresetReposition()
            pendingPreset = nil
            pendingAlignment = nil
            savePreset(preset, centerOffset: nil)
            applyAlignment(preset.alignment, animate: true)
            model?.settings.floatingLyrics.movingPreset = alignmentLink != nil
            return
        }
        if transitionFrame != nil { pendingPreset = preset; return }
        refreshPresetFrames()
        guard let panel, model != nil,
              let screen = panel.screen ?? NSScreen.main,
              let target = cachedPresetFrames[preset], let projectedInk = cachedPresetInk[preset],
              let originalInk = visibleInk(in: panel) else { return }
        let oldInk = panel.convertToScreen(originalInk)
        let offset = CGSize(width: oldInk.minX - projectedInk.minX,
                            height: oldInk.minY - projectedInk.minY)
        let reference = preset.verticalReference(screen: screen.frame, visible: screen.visibleFrame)
        savePreset(preset, centerOffset: target.midY - reference)
        moveToPreset(target, animated: true, initialOffset: offset, newAlignment: preset.alignment)
    }

    private func savePreset(_ preset: LyricsPositionPreset, centerOffset: CGFloat?) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: presetOffsetXKey)
        defaults.removeObject(forKey: presetOffsetYKey)
        defaults.set(centerOffset.map(Double.init), forKey: presetCenterKey)
        defaults.set(centerOffset == nil, forKey: pendingPlacementKey)
        defaults.set(preset.rawValue, forKey: LyricsPositionPreset.selectionKey)
    }

    private var deferredPreset: LyricsPositionPreset? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: pendingPlacementKey) else { return nil }
        return LyricsPositionPreset(rawValue: defaults.string(forKey: LyricsPositionPreset.selectionKey) ?? "")
    }

    private func preparePendingPreset(_ layout: FloatingLyricLayout) {
        guard let preset = deferredPreset,
              let panel, let hosting = hostingView, let prefs = model?.settings.floatingLyrics,
              let screen = panel.screen ?? NSScreen.main else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            screenMotion.layout = layout
        }
        ensureLyricsWidth(layout.requiredWidth(prefs), alignment: prefs.textAlignment)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        refreshPresetFrames()
        guard var target = cachedPresetFrames[preset] else { return }
        let defaults = UserDefaults.standard
        let reference = preset.verticalReference(screen: screen.frame, visible: screen.visibleFrame)
        defaults.set(Double(target.midY - reference), forKey: presetCenterKey)
        defaults.removeObject(forKey: pendingPlacementKey)
        target.origin.x += CGFloat(defaults.double(forKey: presetOffsetXKey))
        target.origin.y += CGFloat(defaults.double(forKey: presetOffsetYKey))
        moveToPreset(target, animated: false)
    }

    private var pendingAlignment: FloatingLyricsTextAlignment?

    func applyTextAlignment(_ alignment: FloatingLyricsTextAlignment) {
        if transitionFrame != nil {
            pendingAlignment = alignment
            return
        }
        applyAlignment(alignment, animate: true)
        if alignmentLink == nil { model?.settings.floatingLyrics.movingPreset = false }
    }

    private let presetDuration: TimeInterval = 0.72
    private var alignmentLink: CADisplayLink?
    private var alignmentStarted: CFTimeInterval = 0

    private func applyAlignment(_ alignment: FloatingLyricsTextAlignment, animate: Bool) {
        guard let prefs = model?.settings.floatingLyrics else { return }
        guard prefs.textAlignment != alignment || !animate else { return }
        let previous = prefs.displayedAlignment
        alignmentLink?.invalidate()
        alignmentLink = nil
        let animate = animate && previous != alignment.fraction &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && model?.resourceSaving != true
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            prefs.alignmentOrigin = animate ? previous : nil
            prefs.alignmentProgress = animate ? 0 : 1
            prefs.textAlignment = alignment
        }
        guard animate else { return }
        guard let screen = panel?.screen ?? NSScreen.main else {
            prefs.alignmentOrigin = nil
            prefs.alignmentProgress = 1
            return
        }
        alignmentStarted = CACurrentMediaTime()
        let link = screen.displayLink(target: self, selector: #selector(advanceAlignment(_:)))
        let fps = UserDefaults.standard.object(forKey: "animation.targetFPS") as? Double ?? AnimationFrameRate.defaultValue
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: 165,
            preferred: Float(1 / AnimationFrameRate.interval(fps)))
        alignmentLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advanceAlignment(_ link: CADisplayLink) {
        guard link === alignmentLink, let prefs = model?.settings.floatingLyrics else {
            link.invalidate()
            return
        }
        let t = min(1, max(0, (link.targetTimestamp - alignmentStarted) / presetDuration))
        prefs.alignmentProgress = t * t * (3 - 2 * t)
        if t == 1 {
            prefs.alignmentOrigin = nil
            link.invalidate()
            alignmentLink = nil
            if transitionFrame == nil || screenMotion.visibilityTransition {
                prefs.movingPreset = false
            }
        }
    }

    private func applyPendingAlignment() {
        guard let alignment = pendingAlignment else { return }
        pendingAlignment = nil
        applyTextAlignment(alignment)
    }

    func nudgePosition(dx: CGFloat, dy: CGFloat) {
        guard let panel, transitionFrame == nil else { return }
        let defaults = UserDefaults.standard
        let hasPreset = LyricsPositionPreset(rawValue: defaults.string(forKey: LyricsPositionPreset.selectionKey) ?? "") != nil
        if hasPreset {
            defaults.set(defaults.double(forKey: presetOffsetXKey) + Double(dx), forKey: presetOffsetXKey)
            defaults.set(defaults.double(forKey: presetOffsetYKey) + Double(dy), forKey: presetOffsetYKey)
        }
        var frame = panel.frame
        frame.origin.x += dx
        frame.origin.y += dy
        panel.setFrame(frame, display: true)
        DesktopFloatingLyricsFramePersistence.save(frame, window: panel, clearPreset: !hasPreset)
        cachedPresetFrames.removeAll()
        cachedPresetInk.removeAll()
    }

    func cancelScheduledPresetReposition() {
        pendingPresetReposition?.cancel()
        pendingPresetReposition = nil
    }

    // Cache targets after the text and screen geometry settle, before selection.
    func schedulePresetReposition() {
        pendingPresetReposition?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPresetReposition = nil
            // A transition temporarily expands the panel and moves its hosting view.
            // Measure only after its final frame has been restored.
            guard self.transitionFrame == nil, self.wantsLyricsVisible else { return }
            self.captureReferencePositionIfNeeded()
            self.refreshPresetFrames(restoring: true)
            self.repositionSelectedPreset()
            self.keepCustomPositionVisible()
        }
        pendingPresetReposition = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    private func refreshPresetFrames(restoring: Bool = false) {
        // Never apply a target calculated for an earlier line or screen when
        // there is currently no measurable lyric content (for example, dots).
        cachedPresetFrames.removeAll()
        cachedPresetInk.removeAll()
        guard let panel, transitionFrame == nil, let screen = panel.screen ?? NSScreen.main,
              let localInk = visibleInk(in: panel),
              let model else { return }
        let frame = panel.frame
        let scale = CGFloat(model.settings.floatingLyrics.fontScale)
        let glow = model.settings.floatingLyrics.textEffect == .glow
        let inset = glow ? max(14, min(30 * max(1, scale) * 2.5 + 4, max(14, frame.width * 0.18))) : 14
        let currentInk = panel.convertToScreen(localInk)
        let bottomInset = (UserDefaults.standard.object(forKey: bottomInsetKey) as? NSNumber)?.doubleValue ?? 12
        let topInset = (UserDefaults.standard.object(forKey: topCenterInsetKey) as? NSNumber)?.doubleValue ?? 50
        var frames: [LyricsPositionPreset: NSRect] = [:]
        var inks: [LyricsPositionPreset: NSRect] = [:]
        for preset in LyricsPositionPreset.allCases {
            let x = preset.cell.0
            var projected = currentInk
            let alignment = model.settings.floatingLyrics.textAlignment
            if (x == 0 && alignment != .leading) || (x == 1 && alignment != .center) || (x == 2 && alignment != .trailing) {
                projected.origin.x = x == 0 ? frame.minX + inset : x == 2 ? frame.maxX - inset - projected.width : frame.midX - projected.width / 2
            }
            var target = frame
            let delta = preset.displacement(ink: projected, screen: screen.frame, visible: screen.visibleFrame,
                topLimit: screen.frame.maxY - screen.safeAreaInsets.top,
                bottomInset: CGFloat(bottomInset), topCenterInset: CGFloat(topInset) - 5)
            target.origin.x += delta.x
            target.origin.y += delta.y
            let defaults = UserDefaults.standard
            if restoring && preset.rawValue == defaults.string(forKey: LyricsPositionPreset.selectionKey) {
                target.origin.x += CGFloat(defaults.double(forKey: presetOffsetXKey))
                let adjustment = CGFloat(defaults.double(forKey: presetOffsetYKey))
                if preset == .topLeft || preset == .topRight {
                    target.origin.y += adjustment
                } else {
                    let reference = preset.verticalReference(screen: screen.frame, visible: screen.visibleFrame)
                    let centerOffset: CGFloat
                    if let saved = defaults.object(forKey: presetCenterKey) as? NSNumber {
                        centerOffset = CGFloat(saved.doubleValue)
                    } else {
                        // Existing installations already saved the adjusted frame.
                        centerOffset = frame.midY - reference - adjustment
                        defaults.set(Double(centerOffset), forKey: presetCenterKey)
                    }
                    target.origin.y = preset.restoredOriginY(frame: frame, screen: screen.frame,
                        visible: screen.visibleFrame, centerOffset: centerOffset, adjustment: adjustment)
                }
                let actualTargetInk = projected.offsetBy(dx: target.minX - frame.minX, dy: target.minY - frame.minY)
                target.origin.x += DesktopFloatingLyricsWindowMetrics.horizontalCorrection(for: actualTargetInk, in: screen.visibleFrame)
            }
            projected.origin.x += target.minX - frame.minX
            projected.origin.y += target.minY - frame.minY
            frames[preset] = target
            inks[preset] = projected
        }
        cachedPresetFrames = frames
        cachedPresetInk = inks
    }

    private func keepCustomPositionVisible() {
        guard UserDefaults.standard.string(forKey: LyricsPositionPreset.selectionKey) == nil,
              !DesktopFloatingLyricsFramePersistence.isUserAdjusting,
              let panel, let screen = panel.screen ?? NSScreen.main,
              let localInk = DesktopFloatingLyricsInkHitView.inkBounds(in: panel.contentView, window: panel) else { return }
        let ink = panel.convertToScreen(localInk)
        let correction = DesktopFloatingLyricsWindowMetrics.horizontalCorrection(for: ink, in: screen.visibleFrame)
        guard abs(correction) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.x += correction
        panel.setFrame(frame, display: true)
        DesktopFloatingLyricsFramePersistence.save(frame, window: panel, clearPreset: false)
    }

    private func repositionSelectedPreset() {
        guard !DesktopFloatingLyricsFramePersistence.isUserAdjusting,
              let preset = LyricsPositionPreset(rawValue: UserDefaults.standard.string(forKey: LyricsPositionPreset.selectionKey) ?? ""),
              let panel, let target = cachedPresetFrames[preset] else { return }
        guard abs(target.minX - panel.frame.minX) > 0.5 || abs(target.minY - panel.frame.minY) > 0.5 else { return }
        guard panel.isVisible, isVisible, !autoHidden,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            moveToPreset(target, animated: false)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }
        DesktopFloatingLyricsFramePersistence.save(target, window: panel, clearPreset: false)
    }

    private func moveToPreset(_ target: NSRect, animated: Bool, initialOffset: CGSize? = nil,
                              newAlignment: FloatingLyricsTextAlignment? = nil) {
        guard let panel, let hosting = hostingView,
              animated, panel.isVisible, isVisible, !autoHidden,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if let newAlignment { applyAlignment(newAlignment, animate: false) }
            if let panel { panel.setFrame(target, display: true); DesktopFloatingLyricsFramePersistence.save(target, window: panel, clearPreset: false) }
            return
        }
        cancelScheduledPresetReposition()
        generation += 1
        let token = generation
        transitionFrame = target
        panel.ignoresMouseEvents = true
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let newAlignment, let preferences = model?.settings.floatingLyrics {
                preferences.movingPreset = true
                applyAlignment(newAlignment, animate: true)
            }
        }
        // Move the whole lyric stack with a single transform. Preserve its starting
        // ink position when the new alignment changes the layout inside the panel.
        if let initialOffset {
            panel.setFrameOrigin(NSPoint(x: target.minX + initialOffset.width,
                                         y: target.minY + initialOffset.height))
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = presetDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel, self.generation == token else { return }
                self.transitionFrame = nil
                DesktopFloatingLyricsFramePersistence.save(target, window: panel, clearPreset: false)
                self.refreshPresetFrames()
                self.applyPendingAlignment()
                if let pending = self.pendingPreset {
                    self.pendingPreset = nil
                    self.applyPositionPreset(pending)
                }
                if self.transitionFrame == nil, self.alignmentLink == nil,
                   let prefs = self.model?.settings.floatingLyrics {
                    prefs.movingPreset = false
                }
                if let (width, alignment) = self.pendingWidth {
                    self.pendingWidth = nil
                    self.ensureLyricsWidth(width, alignment: alignment)
                }
                self.schedulePresetReposition()
            }
        }
    }

    func ensureLyricsWidth(_ width: CGFloat, alignment: FloatingLyricsTextAlignment) {
        guard width.isFinite, width > 0, let panel else { return }
        if transitionFrame != nil { pendingWidth = (width, alignment); return }
        let limit = min((panel.screen ?? NSScreen.main)?.visibleFrame.width ?? 800, 800)
        let width = min(width, limit)
        guard width > panel.frame.width + 1 else { return }
        var frame = panel.frame
        let extra = ceil(width) - frame.width
        if alignment == .trailing { frame.origin.x -= extra }
        else if alignment == .center { frame.origin.x -= extra / 2 }
        frame.size.width += extra
        if UserDefaults.standard.string(forKey: LyricsPositionPreset.selectionKey) == nil,
           let screen = panel.screen ?? NSScreen.main {
            // A wider line may need horizontal clearance. Keep the panel's vertical anchor.
            frame.origin.x = DesktopFloatingLyricsWindowMetrics.contained(frame, in: screen.visibleFrame).minX
        }
        panel.setFrame(frame, display: true)
    }

    func show() {
        guard let model, !detached else { return }
        if isVisible && !autoHidden && panel?.isVisible == true { return }
        if panel == nil {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var initial = DesktopFloatingLyricsFramePersistence.savedFrame()
            ?? NSRect(x: screen.midX - 210, y: screen.midY - 66, width: 420, height: 132)
        if !NSScreen.screens.contains(where: { $0.frame.intersects(initial) }) {
            initial = DesktopFloatingLyricsWindowMetrics.contained(initial, in: screen)
        }
        if initial.width > min(screen.width, 800) {
            initial.origin.x = initial.midX - min(screen.width, 800) / 2
            initial.size.width = min(screen.width, 800)
        }
        let panel = UnconstrainedLyricsPanel(contentRect: initial,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.title = "悬浮歌词"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        // Follow desktops and full-screen Spaces without detecting or hiding for other apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 300, height: 112)
        panel.isMovableByWindowBackground = false
        let container = NSView(frame: NSRect(origin: .zero, size: initial.size))
        container.clipsToBounds = false
        let hosting = NSHostingView(rootView: DesktopFloatingLyricsWindow(screenMotion: screenMotion).environment(model))
        hosting.sizingOptions = []
        hosting.clipsToBounds = false
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        self.normalContainer = container
        self.hostingView = hosting
        // Content installation is allowed to size its view, never to choose the position.
        panel.setFrame(initial, display: false)
        self.panel = panel
        }
        cancelScheduledPresetReposition()
        isVisible = true; autoHidden = false
        model.setLyricsVisible(true)
        animateCharacters(entering: true) {}
        if lastPlaying == false { schedulePause() }
    }

    @objc func toggleLyrics() {
        if wantsLyricsVisible { hide() } else { show() }
    }

    private func hide() {
        pendingPause?.cancel(); pendingPause = nil
        isVisible = false; autoHidden = false
        animateCharacters(entering: false) {}
    }

    func playbackChanged(_ playing: Bool) {
        guard lastPlaying != playing else { return }
        lastPlaying = playing
        pendingPause?.cancel(); pendingPause = nil
        if playing {
            if isVisible && autoHidden {
                autoHidden = false
                model?.setLyricsVisible(true)
                animateCharacters(entering: true) {}
            }
        } else if isVisible { schedulePause() }
    }

    private func schedulePause() {
        pendingPause?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.lastPlaying == false, self.isVisible else { return }
                self.pendingPause = nil; self.autoHidden = true
                self.animateCharacters(entering: false) {}
            }
        }
        pendingPause = task
        DispatchQueue.main.asyncAfter(deadline: .now() + CharacterScreenTransition.pauseDelay, execute: task)
    }

    private func animateCharacters(entering: Bool, completion: @escaping () -> Void) {
        guard let panel, let model, let hosting = hostingView, let normalContainer else { completion(); return }
        // Finish the old exit before opening at a newly selected position.
        // Reversing that exit would expose the previous screen coordinates.
        if entering, deferredPreset != nil,
           screenMotion.pendingExit != nil || (screenMotion.visibilityTransition && visibilityTarget == 0) {
            return
        }
        if entering, screenMotion.pendingExit != nil {
            // The panel never left the screen. Resume normal playback in place.
            screenMotion.pendingExit = nil
            completion()
            return
        }
        if !entering, screenMotion.changingLine, !screenMotion.visibilityTransition {
            screenMotion.pendingExit = { [weak self] in
                self?.animateCharacters(entering: false, completion: completion)
            }
            return
        }
        if !entering { model.setLyricsVisible(false) }
        generation += 1
        visibilityLink?.invalidate()
        visibilityLink = nil
        visibilityCompletion = nil
        // Finish any preset relocation before starting a visibility transition.
        if !screenMotion.visibilityTransition, let frame = transitionFrame {
            model.settings.floatingLyrics.movingPreset = alignmentLink != nil
            panel.ignoresMouseEvents = true
            panel.setFrame(frame, display: false)
            hosting.frame = normalContainer.bounds
            hosting.autoresizingMask = [.width, .height]
            transitionFrame = nil
        }
        let layout = (entering ? nil : screenMotion.layout)
            ?? FloatingLyricLayout(model: model, time: model.player.estimatedProgress())
        if entering && transitionFrame == nil { preparePendingPreset(layout) }
        guard let activeScreen = (panel.screen ?? NSScreen.main)?.frame,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if let frame = transitionFrame {
                panel.setFrame(frame, display: false)
                hosting.frame = normalContainer.bounds
                hosting.autoresizingMask = [.width, .height]
                transitionFrame = nil
            }
            screenMotion.layout = entering ? layout : nil
            screenMotion.active = false; screenMotion.visibilityTransition = false; screenMotion.progress = 1
            if entering { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
            completion(); return
        }
        if transitionFrame == nil {
            let frame = panel.frame
            let distance = CharacterScreenTransition.travelDistance
            // A reversal reuses the layout until the final frame. On exit keep
            // the row already on screen, even if a new transport sample arrived.
            let prefs = model.settings.floatingLyrics
            let duration = layout.visibilityDuration(showsNextLine: prefs.showsNextLine, showsTranslation: prefs.showsTranslation)
            // Reserve only the local travel path. AppKit and SwiftUI use opposite Y axes.
            let bounds = frame.union(frame.offsetBy(dx: 0, dy: -distance))
            var preparation = Transaction(animation: nil)
            preparation.disablesAnimations = true
            withTransaction(preparation) {
                screenMotion.layout = layout
                screenMotion.duration = duration
                screenMotion.visibilityTransition = true
                screenMotion.offset = CGSize(width: 0, height: distance)
                screenMotion.screenCenter = activeScreen.midX - frame.minX
                screenMotion.entering = entering
                screenMotion.rightFirst = false
                screenMotion.centerFirst = false
                screenMotion.progress = entering ? 0 : 1
                screenMotion.active = true
            }
            // Keep the same hosting view in the same window. Expanding its
            // surface provides room for the animation without reparenting it.
            transitionFrame = frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosting.autoresizingMask = []
            panel.ignoresMouseEvents = true
            panel.setFrame(bounds, display: false)
            hosting.frame = NSRect(x: frame.minX - bounds.minX, y: frame.minY - bounds.minY,
                                   width: frame.width, height: frame.height)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            panel.orderFrontRegardless()
            CATransaction.commit()
        }
        // Drive both the glyph positions and opacity from the same display clock.
        // A reversal starts at the last displayed progress, without resetting the view.
        visibilityOrigin = screenMotion.progress
        visibilityTarget = entering ? 1 : 0
        visibilityStarted = CACurrentMediaTime()
        visibilityCompletion = completion
        let link = panel.displayLink(target: self, selector: #selector(advanceVisibility(_:)))
        visibilityLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advanceVisibility(_ link: CADisplayLink) {
        guard link === visibilityLink, let panel, let hosting = hostingView, let normalContainer else {
            link.invalidate()
            return
        }
        let elapsed = max(0, link.targetTimestamp - visibilityStarted) / screenMotion.duration
        let distance = abs(visibilityTarget - visibilityOrigin)
        let step = min(elapsed, distance)
        let finished = step >= distance
        let progress = finished ? visibilityTarget : visibilityOrigin + (visibilityTarget > visibilityOrigin ? step : -step)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { screenMotion.progress = progress }
        guard finished else { return }
        link.invalidate()
        visibilityLink = nil
        let entering = visibilityTarget == 1
        let completion = visibilityCompletion
        visibilityCompletion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !entering || !self.isVisible || self.autoHidden { panel.orderOut(nil) }
        if let frame = self.transitionFrame {
            panel.setFrame(frame, display: false)
            hosting.frame = normalContainer.bounds
            hosting.autoresizingMask = [.width, .height]
        }
        self.transitionFrame = nil
        var cleanup = Transaction(animation: nil)
        cleanup.disablesAnimations = true
        withTransaction(cleanup) {
            if !entering { self.screenMotion.layout = nil }
            self.screenMotion.active = false
            self.screenMotion.visibilityTransition = false
            self.screenMotion.progress = 1
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        if let (width, alignment) = self.pendingWidth {
            self.pendingWidth = nil
            self.ensureLyricsWidth(width, alignment: alignment)
        }
        CATransaction.commit()
        completion?()
        self.applyPendingAlignment()
        if let pending = self.pendingPreset {
            self.pendingPreset = nil
            self.applyPositionPreset(pending)
        }
        if !entering && wantsLyricsVisible {
            model?.setLyricsVisible(true)
            animateCharacters(entering: true) {}
        }
    }

    func prepareToTerminate(_ completion: @escaping () -> Void) -> Bool {
        pendingPause?.cancel(); pendingPause = nil
        guard isShowingLyrics, panel != nil else { return false }
        isVisible = false
        animateCharacters(entering: false, completion: completion)
        return true
    }
}

@MainActor final class FlowflowDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        InterfaceAppearance.apply()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                InterfaceAppearance.apply()
                FloatingLyricsWindowController.shared.model?.refreshBeatPreference()
            }
        }
        if let model = FloatingLyricsWindowController.shared.model {
            FlowflowApp.installStatusItem(model: model)
        }
        FloatingLyricsWindowController.shared.show()
        FlowflowAutoStart.install()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        FloatingLyricsWindowController.shared.show()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let animated = FloatingLyricsWindowController.shared.prepareToTerminate {
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return animated ? .terminateLater : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct PlayerProgressRegion: NSViewRepresentable {
    var controls = false
    func makeNSView(context: Context) -> NSView {
        let view = Region()
        view.controls = controls
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Region: NSView {
        var controls = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if controls { (window as? PlayerPanel)?.controlsRegion = self }
            else { (window as? PlayerPanel)?.progressRegion = self }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private final class PlayerPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private var neighbors: [NSRect] = []

    private func captureNeighbors() {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let desktopTop = NSScreen.screens.first?.frame.maxY ?? 0
        neighbors = windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  window[kCGWindowNumber as String] as? Int != windowNumber,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 80, rect.height >= 60 else { return nil }
            return NSRect(x: rect.minX, y: desktopTop - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    private func snappedOrigin(_ origin: NSPoint) -> NSPoint {
        let proposed = NSRect(origin: origin, size: frame.size)
        let tolerance: CGFloat = 8
        var dx: CGFloat?
        var dy: CGFloat?
        for other in neighbors {
            if proposed.maxY >= other.minY - tolerance && proposed.minY <= other.maxY + tolerance {
                for gap in [other.minX - proposed.maxX, other.maxX - proposed.minX,
                            other.minX - proposed.minX, other.maxX - proposed.maxX] {
                    if abs(gap) <= tolerance && abs(gap) < abs(dx ?? .infinity) { dx = gap }
                }
            }
            if proposed.maxX >= other.minX - tolerance && proposed.minX <= other.maxX + tolerance {
                for gap in [other.minY - proposed.maxY, other.maxY - proposed.minY,
                            other.minY - proposed.minY, other.maxY - proposed.maxY] {
                    if abs(gap) <= tolerance && abs(gap) < abs(dy ?? .infinity) { dy = gap }
                }
            }
        }
        return NSPoint(x: origin.x + (dx ?? 0), y: origin.y + (dy ?? 0))
    }

    weak var progressRegion: NSView?
    weak var controlsRegion: NSView?
    private var down: NSEvent?
    private var origin = NSPoint.zero
    private var initialFrame = NSRect.zero
    private var dragging = false
    private var controlPressed = false
    let handle = PlayerHandlePanel(standalone: true)

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            handle.scroll(event)
        case .leftMouseDown:
            if let region = progressRegion, region.bounds.contains(region.convert(event.locationInWindow, from: nil)) {
                down = nil
                super.sendEvent(event)
                return
            }
            controlPressed = controlsRegion.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
            if controlPressed { super.sendEvent(event) }
            down = event
            origin = NSEvent.mouseLocation
            initialFrame = frame
            dragging = false
        case .leftMouseDragged, .leftMouseUp:
            guard let down else { super.sendEvent(event); return }
            let mouse = NSEvent.mouseLocation
            if !dragging && hypot(mouse.x - origin.x, mouse.y - origin.y) >= 4 {
                dragging = true
                captureNeighbors()
            }
            if dragging {
                if controlPressed {
                    controlPressed = false
                    if let cancel = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -100, y: -100),
                                                       modifierFlags: [], timestamp: event.timestamp, windowNumber: windowNumber,
                                                       context: nil, eventNumber: event.eventNumber, clickCount: 1, pressure: 0) {
                        super.sendEvent(cancel)
                    }
                }
                let newOrigin = NSPoint(x: initialFrame.minX + mouse.x - origin.x,
                                        y: initialFrame.minY + mouse.y - origin.y)
                let destination = event.modifierFlags.contains(.option) ? newOrigin : snappedOrigin(newOrigin)
                if frame.origin != destination { setFrameOrigin(destination) }
                if event.type == .leftMouseDragged { FloatingLyricsWindowController.shared.updateReturnTarget(at: mouse) }
            }
            guard event.type == .leftMouseUp else { return }
            self.down = nil
            if dragging {
                FloatingLyricsWindowController.shared.dropPlayer(at: mouse)
            } else if controlPressed {
                super.sendEvent(event)
            } else {
                deliverClick(down, event)
            }
        default:
            super.sendEvent(event)
        }
    }

    private func deliverClick(_ down: NSEvent, _ up: NSEvent) {
        super.sendEvent(down)
        super.sendEvent(up)
    }
}
