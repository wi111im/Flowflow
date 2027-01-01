import SwiftUI
import AppKit
import ApplicationServices

enum AnimationFrameRate {
    static let defaultValue = 30.0
    static let range = 5.0...165.0
    static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : defaultValue
    }

    static func interval(_ value: Double, saving: Bool = false) -> TimeInterval {
        let fps = clamped(value)
        return 1.0 / (saving ? min(15, fps) : fps)
    }
}

enum InterfaceAppearance: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "跟随系统"; case .dark: "深色模式"; case .light: "浅色模式" }
    }
    @MainActor static func apply() {
        let mode = Self(rawValue: UserDefaults.standard.string(forKey: "interface.appearance") ?? "") ?? .system
        let appearance: NSAppearance.Name? = mode == .system ? nil : mode == .dark ? .darkAqua : .aqua
        guard NSApp.appearance?.name != appearance else { return }
        NSApp.appearance = appearance.flatMap { NSAppearance(named: $0) }
    }
}

enum PlayerSurface {
    static func background(dark: Bool) -> Color {
        Color(white: dark ? 0.14 : 0.94)
    }

    @MainActor static func popover(frame: NSRect, radius: CGFloat) -> NSVisualEffectView {
        let surface = NSVisualEffectView(frame: frame)
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = radius
        surface.layer?.masksToBounds = true
        // Clip the backdrop material itself as well as the hosted content.
        let diameter = radius * 2 + 2
        let mask = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { [radius] bounds in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        surface.maskImage = mask
        return surface
    }
}

enum LyricsPanelSizing {
    static let minimumLyricsHeight: CGFloat = 64
    static let maximumLyricsHeight: CGFloat = 320
    static let playerChromeHeight: CGFloat = 146
    static let songOnlyHeight: CGFloat = 132
    static let compactLyricsHeight: CGFloat = 100
    static let detachTravel: CGFloat = 44
    static let detachThreshold: CGFloat = 26
    static let returnTravel: CGFloat = 30
    static let returnThreshold: CGFloat = 18
    static let handleSpace: CGFloat = 36
}

@main struct FlowflowApp: App {
    @NSApplicationDelegateAdaptor(FlowflowDelegate.self) private var appDelegate
    @State private var model: DesktopAppModel
    init() {
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--artwork-color-test"),
           ProcessInfo.processInfo.arguments.indices.contains(index + 1),
           let image = NSImage(contentsOfFile: ProcessInfo.processInfo.arguments[index + 1]),
           let rgb = ArtworkLyricColor.dominantColor(image) {
            print(String(format: "#%02X%02X%02X", Int((rgb.0 * 255).rounded()), Int((rgb.1 * 255).rounded()), Int((rgb.2 * 255).rounded())))
            exit(0)
        }
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--qq-source-test") {
            let args = ProcessInfo.processInfo.arguments
            SelfTests.runQQSource(fixture: args.indices.contains(index + 1) ? args[index + 1] : nil)
            exit(0)
        }
        if ProcessInfo.processInfo.arguments.contains("--sync-recovery-test") {
            SelfTests.runSyncRecovery()
            exit(0)
        }
        if ProcessInfo.processInfo.arguments.contains("--recovery-test") {
            SelfTests.runRecovery()
            exit(0)
        }
        if ProcessInfo.processInfo.arguments.contains("--integration-test") {
            SelfTests.runLive()
            exit(0)
        }
        if ProcessInfo.processInfo.arguments.contains("--self-test") {
            SelfTests.run()
            exit(0)
        }
        PreferencesMigration.run()
        let model = DesktopAppModel()
        _model = State(initialValue: model)
        model.start()
        FloatingLyricsWindowController.shared.model = model
    }

    private static let menuIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        for name in ["MenuQuotes", "MenuQuotes@2x"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let bitmap = NSBitmapImageRep(data: data) else { continue }
            bitmap.size = image.size
            image.addRepresentation(bitmap)
        }
        if image.representations.isEmpty {
            return NSImage(systemSymbolName: "quote.opening", accessibilityDescription: "Flowflow")!
        }
        image.isTemplate = true
        return image
    }()

    var body: some Scene {
        Settings { EmptyView() }
    }

    @MainActor static func installStatusItem(model: DesktopAppModel) {
        StatusBarController.shared.install(model: model, icon: menuIcon)
    }
}

// Keep the hosting view at its final size while the window reveals it from the top.
// This avoids relaying every window resize into SwiftUI's layout engine.
private final class TrayPopupPanel: NSPanel {
    private let shadowPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
    private let shadowLayer = CALayer()
    private let shadowMask = CAShapeLayer()
    private let radius: CGFloat = 14
    private var clickMonitor: Any?
    private var outsideMonitor: Any?
    weak var settingsWindow: NSWindow?
    var menuTracking = false
    private(set) var presentationID = UUID()
    private var top: CGFloat = 0
    private var previousAnchor: NSRect?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 338),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Flowflow 状态栏播放器"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = PlayerSurface.popover(frame: NSRect(origin: .zero, size: frame.size), radius: radius)
        shadowPanel.isOpaque = false
        shadowPanel.backgroundColor = .clear
        shadowPanel.hasShadow = false
        shadowPanel.ignoresMouseEvents = true
        shadowPanel.isReleasedWhenClosed = false
        shadowPanel.level = level
        shadowPanel.collectionBehavior = collectionBehavior
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.layer?.addSublayer(shadowLayer)
        shadowMask.fillRule = .evenOdd
        shadowLayer.mask = shadowMask
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.28
        shadowLayer.shadowRadius = 10
        shadowLayer.shadowOffset = CGSize(width: 0, height: -5)
        shadowPanel.contentView = shadow
    }

    let handle = PlayerHandlePanel(standalone: false)
    var isResizingHandle: Bool { handle.isResizing }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            handle.scroll(event)
        } else {
            super.sendEvent(event)
        }
    }

    private func updateShadow() {
        let margin: CGFloat = 36
        shadowPanel.setFrame(frame.insetBy(dx: -margin, dy: -margin), display: false)
        let bounds = NSRect(origin: .zero, size: shadowPanel.frame.size).insetBy(dx: margin, dy: margin)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = NSRect(origin: .zero, size: shadowPanel.frame.size)
        let outline = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        shadowLayer.shadowPath = outline
        let outside = CGMutablePath()
        outside.addRect(shadowLayer.bounds)
        outside.addPath(outline)
        shadowMask.frame = shadowLayer.bounds
        shadowMask.path = outside
        CATransaction.commit()
    }

    private var menuContent: TrayMenu?

    func install(_ menu: TrayMenu) {
        menuContent = menu
    }

    private func mountMenu() {
        guard let menu = menuContent, hostedView == nil else { return }
        let hosting = NSHostingView(rootView: menu.fixedSize(horizontal: false, vertical: true))
        hosting.sizingOptions = []
        let view = hosting as NSView
        view.autoresizingMask = []
        view.frame = NSRect(x: 0, y: 0, width: 360, height: frame.height)
        contentView?.addSubview(view)
        hostedView = view
        resize(to: menu.preferredHeight)
    }

    private var hostedView: NSView?

    func prepareContent(height: CGFloat) {
        guard let hostedView else { return }
        hostedView.frame = NSRect(x: 0, y: (contentView?.bounds.height ?? height) - height, width: 360, height: height)
    }

    func resize(to height: CGFloat, updateContent: Bool = true) {
        let scale = backingScaleFactor
        let h = (height * scale).rounded() / scale
        var next = frame
        if isShown { next.origin.y = top - h }
        next.size.height = h
        if next != frame {
            // Let AppKit coalesce the surface, shadow and SwiftUI changes in one display pass.
            setFrame(next, display: false)
            if isShown {
                updateShadow()
                handle.align()
            }
        }
        // Keep the hosted content pinned to the screen-space top of the panel.
        if let hostedView {
            let contentHeight = updateContent ? height : hostedView.frame.height
            let contentFrame = NSRect(x: 0, y: h - contentHeight, width: 360, height: contentHeight)
            if hostedView.frame != contentFrame { hostedView.frame = contentFrame }
        }
    }

    private(set) var isShown = false

    func show(under button: NSStatusBarButton) {
        guard !isShown else { return }
        ignoresMouseEvents = false
        mountMenu()
        if FloatingLyricsWindowController.shared.compactPlayer { resize(to: LyricsPanelSizing.songOnlyHeight) }
        else if let menuContent { resize(to: menuContent.preferredHeight) }
        let rect = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
        let screens = NSScreen.screens
        let anchorScreen = screens.first { screen in
            screen.frame.intersects(rect) && rect.midY >= screen.visibleFrame.maxY - 4
        }
        guard let screen = anchorScreen ?? screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let center: CGFloat
        if anchorScreen != nil {
            previousAnchor = rect
            center = rect.midX
            top = min(visible.maxY, rect.minY - 5)
        } else {
            center = previousAnchor.flatMap { screen.frame.intersects($0) ? $0.midX : nil } ?? visible.midX
            top = visible.maxY - 5
        }
        var next = frame
        next.origin.x = min(max(visible.minX + 4, center - next.width / 2), visible.maxX - next.width - 4)
        next.origin.y = max(visible.minY + LyricsPanelSizing.handleSpace, top - next.height)
        top = next.maxY
        setFrame(next, display: false)
        if let hostedView { hostedView.frame.origin.y = next.height - hostedView.frame.height }
        isShown = true
        menuContent?.model.setPlayerVisible(true)
        updateShadow()
        alphaValue = 0
        shadowPanel.alphaValue = 0
        orderFrontRegardless()
        if shadowPanel.parent !== self { addChildWindow(shadowPanel, ordered: .below) }
        handle.attach(to: self)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
            shadowPanel.animator().alphaValue = 1
        }
        presentationID = UUID()
        let currentID = presentationID
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, !self.menuTracking else { return event }
            var target = event.window
            while let window = target {
                if window === self || window === self.handle || window === button.window || window === self.settingsWindow {
                    return event
                }
                target = window.sheetParent ?? window.parent
            }
            self.performClose(nil)
            return event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.isShown, self.presentationID == currentID, !self.menuTracking else { return }
                if let window = button.window, window.convertToScreen(button.convert(button.bounds, to: nil)).contains(location) { return }
                self.performClose(nil)
            }
        }
    }

    override func performClose(_ sender: Any?) {
        guard isShown else { return }
        isShown = false
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        clickMonitor = nil
        outsideMonitor = nil
        handle.detach()
        ignoresMouseEvents = true
        let closingID = presentationID
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.19
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = 0
            shadowPanel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isShown, self.presentationID == closingID else { return }
                self.removeChildWindow(self.shadowPanel)
                self.shadowPanel.orderOut(nil)
                self.orderOut(nil)
                self.hostedView?.removeFromSuperview()
                self.hostedView = nil
                self.ignoresMouseEvents = false
                self.alphaValue = 1
                if !FloatingLyricsWindowController.shared.detached {
                    self.menuContent?.model.setPlayerVisible(false)
                }
            }
        }
    }
}

@MainActor final class StatusBarController: NSObject, NSWindowDelegate {
    static let shared = StatusBarController()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = TrayPopupPanel()
    private var menuHeight: CGFloat = 0
    private var resizeTimer: Timer?
    private var resizeStart: TimeInterval = 0
    private var startHeight: CGFloat = 0
    private let resizeDuration: TimeInterval = 0.65
    private var model: DesktopAppModel?
    private var settings: NSWindow?
    private var search: NSWindow?

    func install(model: DesktopAppModel, icon: NSImage) {
        self.model = model
        item.isVisible = true
        guard let button = item.button else { return }
        button.image = icon
        button.setAccessibilityLabel("Flowflow")
        button.target = self
        button.action = #selector(click)
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        popover.install(TrayMenu(model: model, handle: popover.handle))
    }

    var isResizingHandle: Bool { popover.isResizingHandle }

    func resizeMenu(to height: CGFloat, animated: Bool) {
        guard height > 0, height.isFinite,
              abs(menuHeight - height) >= 0.5 || abs(popover.frame.height - height) >= 0.5 else { return }
        menuHeight = height
        resizeTimer?.invalidate()
        resizeTimer = nil
        guard animated, popover.isShown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            popover.resize(to: height)
            return
        }
        startHeight = popover.frame.height
        popover.prepareContent(height: max(startHeight, height))
        resizeStart = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(advanceMenuResize),
                          userInfo: nil, repeats: true)
        resizeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func advanceMenuResize() {
        let progress = min(1, (ProcessInfo.processInfo.systemUptime - resizeStart) / resizeDuration)
        let eased = progress * progress * (3 - 2 * progress)
        let height = startHeight + (menuHeight - startHeight) * CGFloat(eased)
        popover.resize(to: height, updateContent: false)
        if progress >= 1 || !popover.isShown {
            resizeTimer?.invalidate()
            resizeTimer = nil
            popover.resize(to: menuHeight)
        }
    }

    @objc private func click() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            popover.menuTracking = true
            defer { popover.menuTracking = false }
            let menu = NSMenu()
            menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 Flowflow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(under: button)
        }
    }

    @objc func showSettings() {
        guard let model else { return }
        NSApp.setActivationPolicy(.regular)
        if settings == nil {
            settings = makeWindow(title: "Flowflow 设置", size: NSSize(width: 680, height: 550),
                                  content: PreferencesView(model: model))
        }
        guard let settings else { return }
        popover.settingsWindow = settings
        if popover.isShown, let screen = popover.screen, settings.frame.intersects(popover.frame) {
            let visible = screen.visibleFrame
            let left = popover.frame.minX - settings.frame.width - 16
            let right = popover.frame.maxX + 16
            if left >= visible.minX || right + settings.frame.width <= visible.maxX {
                let x = left >= visible.minX ? left : right
                settings.setFrameOrigin(NSPoint(x: x, y: settings.frame.minY))
            }
        }
        settings.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func restoreStatusPopup(onComplete: (() -> Void)? = nil) {
        guard !FloatingLyricsWindowController.shared.detached else { return }
        item.isVisible = true
        popover.handle.restoreFullMenu()
        popover.performClose(nil)
        Task { @MainActor [weak self] in
            for attempt in 0..<30 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !FloatingLyricsWindowController.shared.detached, !self.popover.isShown else { return }
                if let button = self.item.button,
                   attempt == 29 || (button.window?.isVisible == true && !button.bounds.isEmpty) {
                    self.popover.handle.focusAfterSwitch(onComplete: onComplete)
                    self.popover.show(under: button)
                    return
                }
            }
        }
    }

    func setDetachedStatusIconHidden(_ hidden: Bool) {
        if hidden && popover.isShown { popover.performClose(nil) }
        item.isVisible = !hidden
    }

    var statusAnchor: NSPoint? {
        guard let button = item.button, let window = button.window else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return NSPoint(x: rect.midX, y: rect.minY)
    }

    fileprivate func handleMenu(standalone: Bool) -> NSMenu {
        let menu = NSMenu()
        let title = standalone ? "放回状态栏" : "独立窗口"
        let action = standalone ? #selector(returnPlayerToStatusBar) : #selector(openIndependentWindowFromMenu)
        menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        if !standalone {
            let lyrics = FloatingLyricsWindowController.shared
            menu.addItem(withTitle: lyrics.lyricsActionTitle, action: #selector(FloatingLyricsWindowController.toggleLyrics),
                         keyEquivalent: "").target = lyrics
        }
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Flowflow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        return menu
    }

    @objc private func returnPlayerToStatusBar() {
        FloatingLyricsWindowController.shared.returnPlayerToStatusBar()
    }

    @objc private func openIndependentWindowFromMenu() {
        openIndependentWindow(onComplete: nil)
    }

    fileprivate func openIndependentWindow(onComplete: (() -> Void)?) {
        guard let model else { return }
        popover.handle.blurForSwitch()
        FloatingLyricsWindowController.shared.openPlayer(model: model, source: popover, handle: popover.handle,
                                                         onComplete: onComplete)
        popover.performClose(nil)
    }

    @objc func showSearch() {
        guard let model else { return }
        if search == nil {
            search = makeWindow(title: "搜索歌词", size: NSSize(width: 520, height: 520),
                                content: LyricsSearchView(model: model))
        }
        search?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow<Content: View>(title: String, size: NSSize, content: Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentView = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        window.delegate = self
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settings {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

private struct PlayerControlPressStyle: ButtonStyle {
    let highlight: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? highlight : Color.primary)
            .scaleEffect(configuration.isPressed ? 0.68 : 1)
            .animation(reduceMotion ? nil : (configuration.isPressed ? .easeOut(duration: 0.10) : .spring(response: 0.30, dampingFraction: 0.58)), value: configuration.isPressed)
    }
}

private struct ArtworkPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.08 : 0.16), value: configuration.isPressed)
    }
}

private struct TrayPlaybackButton: View {
    let symbol: String
    let label: String
    let glowColor: Color
    let action: () -> Void
    @State private var proximity = 0.0
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("floatingLyrics.projectionStrength") private var projectionStrength = 0.45
    @AppStorage("floatingLyrics.readabilityStrength") private var readabilityStrength = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: playbackControlSymbolWeight(symbol)))
                .shadow(color: .black.opacity(min(1, max(0, projectionStrength)) * 0.45), radius: 2.5, y: 1.5)
                .shadow(color: .black.opacity(max(0, min(1, readabilityStrength) - 0.5) * 0.6), radius: 2, y: 0.5)
                .frame(width: 32, height: 32)
                .background {
                    Circle().fill(glowColor.opacity(0.8 * proximity))
                        .frame(width: 36, height: 36).blur(radius: 13)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerControlPressStyle(highlight: ArtworkLyricColor.adaptiveTextColor(glowColor, dark: colorScheme == .dark)))
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let distance = hypot(point.x - 16, point.y - 16)
                proximity = max(0, 1 - distance / 27)
            case .ended: proximity = 0
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: proximity)
        .help(label).accessibilityLabel(label)
    }
}

private struct TrayProgressBar: View {
    @Environment(\.panelMotion) private var motion
    @Environment(\.panelContentVisible) private var visible
    @Bindable var model: DesktopAppModel
    let color: Color
    let highlightColor: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @State private var hovered = false
    @State private var hoverX: CGFloat = 0
    @State private var proximity = 0.0
    @State private var preview: Double?
    @State private var dragSongID: String?
    @State private var dragStretch: CGFloat = 0
    @State private var dragVertical: CGFloat = 0
    @State private var seekToken = UUID()
    @State private var isDraggingProgress = false
    @State private var animatingClickSeek = false

    private var duration: Double {
        let value = model.player.currentSong?.duration ?? 0
        return value.isFinite && value > 0 ? value : 0
    }

    var body: some View {
        let _ = model.player.progress
        let fraction = duration > 0 ? min(1, max(0, (preview ?? model.player.playbackPosition()) / duration)) : 0
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let thickness: CGFloat = dragSongID != nil ? 7 : 4 + 3 * proximity
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.20))
                Capsule().fill(color.opacity(0.85))
                    .frame(width: width * fraction)
                    .overlay(alignment: .trailing) {
                        TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS), paused: !visible || motion?.stopped == true || !model.player.isPlaying || reduceMotion || model.resourceSaving)) { context in
                            let pulse = model.player.isPlaying && !reduceMotion && !model.resourceSaving
                                ? 0.90 + 0.10 * (sin((motion?.time(context.date) ?? context.date).timeIntervalSinceReferenceDate * 2 * .pi / 3.2) + 1) / 2 : 0.95
                            LinearGradient(colors: [.clear, highlightColor.opacity(0.45 * pulse), .white.opacity(0.60 * pulse)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                        .frame(width: min(30, width * fraction))
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                    }
                    .clipShape(Capsule())
                    .shadow(color: color.opacity(0.65), radius: hovered ? 7 : 4)
                Capsule().fill(RadialGradient(
                    colors: [.white.opacity(0.55), highlightColor.opacity(0.55), .clear],
                    center: UnitPoint(x: width > 0 ? min(1, max(0, hoverX / width)) : 0, y: 0.5),
                    startRadius: 0, endRadius: 14))
                    .mask(alignment: .leading) {
                        Capsule().frame(width: width * fraction)
                    }
                    .blendMode(.plusLighter)
                    .opacity(hovered ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(height: thickness)
            .animation(reduceMotion ? nil : (animatingClickSeek ? .easeOut(duration: 0.4) : (preview == nil ? .linear(duration: 0.12) : nil)), value: fraction)
            .scaleEffect(x: hovered || dragSongID != nil ? 1.035 : 1, y: 1, anchor: .center)
            .scaleEffect(x: 1 + abs(dragStretch), y: 1, anchor: dragStretch < 0 ? .trailing : .leading)
            .scaleEffect(x: 1, y: 1 + abs(dragVertical) / 3 * 0.06, anchor: dragVertical < 0 ? .bottom : .top)
            .offset(y: dragVertical)
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.68), value: dragStretch)
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.68), value: dragVertical)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard duration > 0, width > 0 else { return }
                hoverX = event.location.x
                if dragSongID == nil {
                    seekToken = UUID()
                    dragSongID = model.player.currentSong?.id
                    isDraggingProgress = false
                    animatingClickSeek = false
                }
                guard dragSongID == model.player.currentSong?.id else { preview = nil; return }
                if !isDraggingProgress && hypot(event.translation.width, event.translation.height) < 3 { return }
                isDraggingProgress = true
                dragStretch = min(0.035, max(-0.035, event.translation.width / 1800))
                dragVertical = min(3, max(-3, event.translation.height * 0.10))
                preview = duration * min(1, max(0, event.location.x / width))
            }.onEnded { event in
                if duration > 0, width > 0, dragSongID == model.player.currentSong?.id {
                    let target = duration * min(1, max(0, event.location.x / width))
                    animatingClickSeek = !isDraggingProgress
                    preview = target
                    model.seekPlayback(to: target)
                    let token = UUID(); seekToken = token
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        if seekToken == token { self.preview = nil; animatingClickSeek = false }
                    }
                } else { preview = nil }
                dragSongID = nil
                isDraggingProgress = false
                dragStretch = 0
                dragVertical = 0
                hovered = CGRect(origin: .zero, size: geometry.size).contains(event.location)
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverX = point.x
                    hovered = true
                    proximity = max(0, 1 - abs(point.y - geometry.size.height / 2) / 11)
                case .ended: hovered = false; proximity = 0
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.68), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: proximity)
        }
        .frame(height: 22)
        .opacity(duration > 0 ? 1 : 0.35)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(fraction * 100))%")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let delta = direction == .increment ? 5.0 : -5.0
            model.seekPlayback(to: model.player.playbackPosition() + delta)
        }
        .onChange(of: model.player.currentSong?.id) { _, _ in preview = nil; dragSongID = nil; isDraggingProgress = false; animatingClickSeek = false; dragStretch = 0; dragVertical = 0; seekToken = UUID() }
    }
}

private struct SongInfoSnapshot: Equatable {
    let title: String
    let artist: String?
    let album: String?

    init(_ song: Song?) {
        title = song?.name ?? "等待播放"
        artist = song?.artist
        album = song?.albumName
    }
}

enum SongInfoMotion {
    static let distance: CGFloat = 12
    static let duration = 0.46

    static func offset(direction: Int, incoming: Bool, progress: CGFloat) -> CGFloat {
        let sign: CGFloat = direction < 0 ? -1 : 1
        return sign * distance * (incoming ? 1 - progress : -progress)
    }
}

private struct SongInfoTransition: View {
    let song: SongInfoSnapshot
    let direction: Int
    let reduceMotion: Bool
    @State private var displayed: SongInfoSnapshot?
    @State private var outgoing: SongInfoSnapshot?
    @State private var progress: CGFloat = 1
    @State private var transitionDirection = 1
    @State private var transitionID = UUID()

    var body: some View {
        ZStack(alignment: .leading) {
            if let outgoing {
                songText(outgoing)
                    .offset(y: SongInfoMotion.offset(direction: transitionDirection, incoming: false, progress: progress))
                    .opacity(1 - progress)
                    .accessibilityHidden(true)
            }
            songText(displayed ?? song)
                .offset(y: outgoing == nil ? 0 : SongInfoMotion.offset(direction: transitionDirection, incoming: true, progress: progress))
                .opacity(outgoing == nil ? 1 : progress)
        }
        .onChange(of: song, initial: true) { _, next in
            guard let previous = displayed, previous != next, !reduceMotion else {
                transitionID = UUID()
                displayed = next
                outgoing = nil
                progress = 1
                return
            }
            let id = UUID()
            transitionID = id
            transitionDirection = direction
            outgoing = previous
            displayed = next
            progress = 0
            DispatchQueue.main.async {
                guard transitionID == id else { return }
                withAnimation(.easeInOut(duration: SongInfoMotion.duration)) { progress = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + SongInfoMotion.duration) {
                    guard transitionID == id else { return }
                    outgoing = nil
                }
            }
        }
    }

    private func songText(_ info: SongInfoSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ScrollingName(value: info.title).font(.system(size: 18, weight: .bold))
            if let artist = info.artist {
                ScrollingName(value: artist).font(.system(size: 14)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ScrollingName: View {
    @Environment(\.panelMotion) private var motion
    @Environment(\.panelContentVisible) private var visible
    @Environment(DesktopAppModel.self) private var model
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @State private var textWidth: CGFloat = 0
    @State private var start = Date()

    var body: some View {
        Text(value)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let overflow = textWidth - width
                    if visible && overflow > 0 && !reduceMotion && !model.resourceSaving {
                        TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS), paused: motion?.stopped == true)) { context in
                            let period = Double(textWidth + 32) / 28
                            let elapsed = max(0, (motion?.time(context.date) ?? context.date).timeIntervalSince(start))
                            let phase = elapsed.truncatingRemainder(dividingBy: period + 1.5)
                            let distance = CGFloat(max(0, phase - 1.5) * 28)
                            HStack(spacing: 32) {
                                Text(value)
                                Text(value)
                            }
                            .fixedSize()
                            .offset(x: -distance)
                            .frame(width: width, height: geometry.size.height, alignment: .leading)
                            .mask {
                                HStack(spacing: 0) {
                                    LinearGradient(colors: [.black.opacity(max(0, 1 - distance / 12)), .black], startPoint: .leading, endPoint: .trailing)
                                        .frame(width: 12)
                                    Color.black
                                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                        .frame(width: 12)
                                }
                            }
                        }
                    } else {
                        Text(value).lineLimit(1)
                    }
                }
            }
            .background {
                Text(value).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        textWidth = width
                        start = motion?.time(Date()) ?? Date()
                    }
            }
            .onChange(of: value) { _, _ in start = motion?.time(Date()) ?? Date() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(value)
    }
}

private struct NetEaseFavoriteButton: View {
    @Environment(\.panelMotion) private var motion
    @Environment(DesktopAppModel.self) private var model
    let songID: String?
    let supported: Bool
    let color: Color
    let glowColor: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @State private var favorite: Bool?
    @State private var displayedFavorite = false
    @State private var isHovered = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Button {
            guard AXIsProcessTrusted() else {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                AXIsProcessTrustedWithOptions(options)
                message = "请在系统设置中允许 Flowflow 使用辅助功能"
                return
            }
            guard let favorite, !busy else { return }
            let requestedSong = songID
            busy = true
            message = nil
            Task {
                let result = await Task.detached { NetEaseFavorite.toggle(expected: favorite) }.value
                guard requestedSong == songID else { busy = false; return }
                self.favorite = result
                if result == nil { message = "无法确认收藏状态，请检查网易云音乐" }
                busy = false
            }
        } label: {
            ZStack {
                if displayedFavorite && !model.resourceSaving && model.playerVisible {
                    TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS), paused: reduceMotion || motion?.stopped == true)) { context in
                        let angle = reduceMotion ? 0 : (motion?.time(context.date) ?? context.date).timeIntervalSinceReferenceDate * 45
                        Circle().fill(AngularGradient(colors: [glowColor.opacity(0.05), glowColor.opacity(0.8), glowColor.opacity(0.55), glowColor.opacity(0.1)], center: .center, angle: .degrees(angle)))
                            .blur(radius: 8).frame(width: 28, height: 28)
                    }
                    .transition(.opacity)
                }
                Image(systemName: "star")
                    .foregroundStyle(color)
                    .opacity(displayedFavorite ? 0 : 1)
                    .scaleEffect(isHovered ? 1.2 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.52), value: isHovered)
                Image(systemName: "star.fill")
                    .foregroundStyle(color)
                    .opacity(displayedFavorite ? 1 : 0)
                    .scaleEffect(isHovered ? 1.2 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.52), value: isHovered)
            }
            .font(.system(size: 18, weight: .medium))
            .id(songID)
            .transition(.opacity)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(ArtworkPressStyle())
        .onHover { isHovered = $0 }
        .disabled(!supported || songID == nil || busy || (AXIsProcessTrusted() && favorite == nil))
        .opacity(supported ? 1 : 0.4)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: displayedFavorite)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: songID)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: color)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: glowColor)
        .help(message ?? (favorite == true ? "取消喜欢" : "喜欢这首歌"))
        .accessibilityLabel(favorite == true ? "取消喜欢这首歌" : "喜欢这首歌")
        .onChange(of: favorite) { _, value in
            if let value { displayedFavorite = value }
        }
        .task(id: "\(supported)|\(songID ?? "")") {
            favorite = nil
            displayedFavorite = false
            message = nil
            guard supported, songID != nil else { return }
            while !Task.isCancelled {
                if !busy {
                    let value = await Task.detached { NetEaseFavorite.read() }.value
                    guard !Task.isCancelled else { return }
                    if favorite != value { favorite = value }
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
}

private enum SpectrumStyle: String, CaseIterable, Identifiable {
    case aurora = "极光"
    case neon = "霓虹曲线"
    var title: String { self == .neon ? "曲线" : rawValue }

    var id: String { rawValue }
}

private enum SpectrumHeight {
    static let range = 0.05...3.0
    static let defaultValue = 1.5
}

private struct SpectrumWave: Shape {
    private struct Sample {
        let first: Int
        let weights: [Double]
        let total: Double
    }

    // Keep only the last kernel for each layer, even while dragging the sharpness slider.
    private final class KernelCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Int: (count: Int, sharpness: Double, samples: [Sample])] = [:]

        func samples(count: Int, sharpness: Double, layer: Int) -> [Sample] {
            lock.lock()
            defer { lock.unlock() }
            if let entry = entries[layer], entry.count == count, entry.sharpness == sharpness {
                return entry.samples
            }
            let samples = (0...160).map { step in
                let x = Double(step) / 160
                let position = min(Double(count - 1), max(0, x * Double(count - 1) + Double(layer - 1) * 0.7))
                let center = Int(position)
                let first = max(0, center - 3)
                let weights = (first...min(count - 1, center + 3)).map { index in
                    let distance = Double(index) - position
                    return exp(-distance * distance / (1.65 - 1.5 * sharpness))
                }
                return Sample(first: first, weights: weights, total: max(0.001, weights.reduce(0, +)))
            }
            entries[layer] = (count, sharpness, samples)
            return samples
        }
    }

    private static let kernels = KernelCache()
    private let heights: [Double]
    private let layerScale: Double
    var outline = false

    static func contrast(_ levels: [Float], sharpness: Double) -> [Double] {
        guard !levels.isEmpty else { return [] }
        let knee = 0.8
        let peakRange = 1.25 - knee
        let mean = Double(levels.reduce(0, +)) / Double(levels.count)
        return levels.indices.map { index -> Double in
            let value = Double(levels[index])
            let left = Double(levels[max(0, index - 1)])
            let right = Double(levels[min(levels.count - 1, index + 1)])
            let local = (left + right) / 2
            let contrast = (value - mean) * 1.25 + (value - local) * 1.6
            let adjusted = max(0, value + contrast * (0.35 + 0.65 * sharpness))
            // Compress only the tallest peaks, keeping the valleys free to move.
            return adjusted <= knee ? adjusted : knee + peakRange * (1 - exp(-(adjusted - knee) / peakRange))
        }
    }

    init(contrasted: [Double], layer: Int, sharpness: Double, gain: Double) {
        layerScale = 0.98 - Double(layer) * 0.09
        guard !contrasted.isEmpty else {
            heights = []
            return
        }
        let normalization = 1 - exp(-max(3.0, gain * 1.25))
        let samples = Self.kernels.samples(count: contrasted.count, sharpness: sharpness, layer: layer)
        heights = samples.map { sample in
            var energy = 0.0
            for index in sample.weights.indices {
                energy += contrasted[sample.first + index] * sample.weights[index]
            }
            let level = pow(energy / sample.total, 1.65 - 0.65 * sharpness)
            return (1 - exp(-level * gain)) / normalization
        }
    }

    func withOutline() -> Self {
        var copy = self
        copy.outline = true
        return copy
    }

    func path(in rect: CGRect) -> Path {
        guard !heights.isEmpty else { return Path() }
        var path = Path()
        if !outline { path.move(to: CGPoint(x: rect.minX, y: rect.maxY)) }
        for step in heights.indices {
            let x = Double(step) / 160
            let y = rect.maxY - heights[step] * rect.height * layerScale
            let point = CGPoint(x: rect.minX + x * rect.width, y: y)
            if step == 0 && outline { path.move(to: point) } else { path.addLine(to: point) }
        }
        if !outline {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

private struct SpectrumGraphic: View {
    let style: SpectrumStyle
    let levels: [Float]
    let color: Color
    let sharpness: Double
    let blur: Double
    let height: Double

    @ViewBuilder var body: some View {
        let contrasted = SpectrumWave.contrast(levels, sharpness: sharpness)
        switch style {
        case .aurora:
            ZStack {
                ForEach(0..<3) { layer in
                    SpectrumWave(contrasted: contrasted, layer: layer, sharpness: sharpness, gain: height)
                        .fill(LinearGradient(colors: [color.opacity(0.15), color.opacity(0.95), color.opacity(0.25)],
                                             startPoint: .leading, endPoint: .trailing))
                        .blur(radius: 0.5 + blur * (2 + Double(layer) * 2))
                }
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .white.opacity(0.32), location: 0.36),
                                       .init(color: .white.opacity(0.8), location: 0.7),
                                       .init(color: .white, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        case .neon:
            let wave = SpectrumWave(contrasted: contrasted, layer: 1, sharpness: sharpness, gain: height)
            ZStack {
                wave
                    .fill(LinearGradient(colors: [color.opacity(0.46), color.opacity(0.03)],
                                         startPoint: .top, endPoint: .bottom))
                wave.withOutline()
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .shadow(color: color.opacity(0.85), radius: 2 + 8 * blur)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var playerLyricColor: Color? = nil
}

// Resolve and interpolate once for the whole player, independently of the
// spectrum's audio-driven animation and the lyrics' line transitions.
private struct PlayerLyricTint: ViewModifier, Animatable {
    var red: Double
    var green: Double
    var blue: Double

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(red, AnimatablePair(green, blue)) }
        set {
            red = newValue.first
            green = newValue.second.first
            blue = newValue.second.second
        }
    }

    var color: Color { Color(red: red, green: green, blue: blue) }

    func body(content: Content) -> some View {
        content.environment(\.playerLyricColor, color)
    }
}

private struct BottomSpectrum: View {
    @Environment(\.panelMotion) private var motion
    @Environment(\.panelContentVisible) private var visible
    @Environment(\.playerLyricColor) private var color
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("spectrum.style") private var style = SpectrumStyle.aurora
    @AppStorage("spectrum.sharpness") private var sharpness = 0.7
    @AppStorage("spectrum.blur") private var blur = 0.25
    @AppStorage("spectrum.height") private var height = SpectrumHeight.defaultValue
    private let spectrum = AudioSpectrum.shared
    @State private var lastLevels = [Float](repeating: 0, count: 24)

    var body: some View {
        SpectrumGraphic(style: style, levels: lastLevels, color: color ?? .primary,
                        sharpness: min(1, max(0, sharpness)), blur: min(1, max(0, blur)),
                        height: min(SpectrumHeight.range.upperBound, max(SpectrumHeight.range.lowerBound, height)))
            .scaleEffect(y: playing ? 1 : 0.01, anchor: .bottom)
            .opacity(playing ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: playing)
            .onChange(of: motion?.stopped == true || !visible || !playing ? nil : spectrum.levels, initial: true) { _, levels in
                guard let levels else { return }
                let speed = Float(motion?.speed(at: Date()) ?? 1)
                lastLevels = zip(lastLevels, levels).map { old, new in old + (new - old) * speed }
            }
    }
}

private final class HandleMenuPanel: NSPanel {
    var pointerChanged: (() -> Void)?

    override func mouseExited(with event: NSEvent) { pointerChanged?() }
    override func mouseEntered(with event: NSEvent) { pointerChanged?() }
}

private struct StatusHandleMenu: View {
    let menu: NSMenu
    let state: HandleState
    let standalone: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let dismiss: () -> Void

    static func size(standalone: Bool) -> NSSize {
        NSSize(width: 122, height: standalone ? 92 : 116)
    }

    var body: some View {
        let size = Self.size(standalone: standalone)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menu.items, id: \.self) { item in
                if item.isSeparatorItem {
                    Divider().padding(.horizontal, 9).padding(.vertical, 3)
                } else {
                    let togglesLyrics = item.action == #selector(FloatingLyricsWindowController.toggleLyrics)
                    let title = togglesLyrics ? FloatingLyricsWindowController.shared.lyricsActionTitle : item.title
                    Button {
                        if !togglesLyrics { dismiss() }
                        if let action = item.action {
                            NSApp.sendAction(action, to: item.target, from: item)
                        }
                    } label: {
                        ZStack(alignment: .leading) {
                            Text(title)
                                .id(title)
                                .transition(.opacity)
                        }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: title)
                            .font(.system(size: 14, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(title)
                    .buttonStyle(StatusHandleMenuStyle(tint: state.tint))
                }
            }
        }
        .padding(6)
        .frame(width: size.width, height: size.height)
        .background {
            if standalone {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(PlayerSurface.background(dark: colorScheme == .dark))
            }
        }
    }
}

private extension Color {
    // Choose the higher contrast foreground for the opaque song-colored selection.
    var contrastingForeground: Color {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return .primary }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
}

private struct StatusHandleMenuStyle: ButtonStyle {
    let tint: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovered ? tint.contrastingForeground : .primary)
            .background(hovered ? tint : .clear, in: RoundedRectangle(cornerRadius: 5))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .onHover { hovered = $0 }
    }
}

// Resting fingers can outlast a scroll phase. Observe contacts on both
// surfaces so lifting the fingers, rather than a pause, releases the player.
final class PlayerTouchView<Content: View>: NSHostingView<Content> {
    weak var handle: PlayerHandlePanel?

    func trackTouches(for handle: PlayerHandlePanel) {
        self.handle = handle
        allowedTouchTypes.insert(.indirect)
        wantsRestingTouches = true
    }

    override func touchesBegan(with event: NSEvent) {
        handle?.trackpadContactChanged(true)
        super.touchesBegan(with: event)
    }

    override func touchesEnded(with event: NSEvent) {
        handle?.trackpadContactChanged(!event.touches(matching: .touching, in: self).isEmpty)
        super.touchesEnded(with: event)
    }

    override func touchesCancelled(with event: NSEvent) {
        handle?.trackpadContactChanged(false, cancelled: true)
        super.touchesCancelled(with: event)
    }
}

@MainActor final class PlayerHandlePanel: NSPanel {
    private let standalone: Bool
    private let state = HandleState()
    func setTint(_ color: Color) {
        if state.tint != color { state.tint = color }
    }
    var tint: Color { state.tint }
    var openingRect: NSRect {
        NSRect(x: frame.midX - 26, y: frame.maxY - 31, width: 52, height: 30)
    }
    var dragHeight: CGFloat? { state.dragHeight }
    var headerCollapse: CGFloat { state.headerCollapse }
    private var startCollapse: CGFloat = 0
    private var settleTimer: Timer?
    private var startFrame: NSRect?
    private var scrollLink: CADisplayLink?
    private var lastScrollTime: TimeInterval = 0
    private var lastScrollFrame: TimeInterval = 0
    private var scrollEnded = false
    private var phasedScroll = false
    private var preciseScroll = false
    private var switchConfirmedAtRelease = false
    private var switchThresholdActive = false
    private var trackpadContact = false
    private var returnReleasedAt: TimeInterval = 0
    private var cancelMonitor: Any?
    private var wheelArmed = false
    private var wheelCanSwitch = false
    private var momentumActive = false
    private var scrollDistance: CGFloat = 0
    private var minimumScrollDistance: CGFloat = 0
    var isResizing: Bool { (startFrame != nil && moved) || settleTimer != nil }
    var resizing: Bool { state.resizing }
    var menuCompact: Bool { state.menuCompact }
    var returnProgress: CGFloat { state.returnProgress }
    var detachProgress: CGFloat { state.detachProgress }
    var switchBlur: CGFloat { state.switchBlur }
    let motion = PanelMotion()
    private var focusTask: Task<Void, Never>?

    func blurForSwitch() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        focusTask?.cancel()
        motion.setPaused(true)
        withAnimation(.easeOut(duration: 0.11)) { state.switchBlur = 18 }
    }

    func prepareForSwitch() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        focusTask?.cancel()
        motion.setPaused(true, immediate: true)
        state.switchBlur = 18
    }

    func finishSwitch(onComplete: (() -> Void)? = nil) {
        guard state.switchBlur > 0 else {
            if parent?.isVisible == true { onComplete?() }
            return
        }
        motion.setPaused(false)
        withAnimation(.easeInOut(duration: 0.25)) {
            state.switchBlur = 0
        } completion: { [weak self] in
            guard let self, self.parent?.isVisible == true, self.state.switchBlur == 0 else { return }
            onComplete?()
        }
    }

    func focusAfterSwitch(onComplete: (() -> Void)? = nil) {
        prepareForSwitch()
        focusTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.parent != nil else { return }
            self.finishSwitch(onComplete: onComplete)
        }
    }
    func restoreFullMenu() { state.menuCompact = false }
    var menuHeight: CGFloat? { state.menuHeight }
    private var startY: CGFloat = 0
    private var moved = false
    private var hoverTimer: Timer?
    private var returnArrowPanel: NSPanel?
    private var returnArrowVisible = false
    private var handleMenuPanel: NSPanel?
    private var menuFadingOut = false
    private var enteredMenu = false
    private var menuKeyMonitor: Any?

    init(standalone: Bool) {
        self.standalone = standalone
        super.init(contentRect: NSRect(x: 0, y: 0, width: 136, height: LyricsPanelSizing.handleSpace),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Flowflow 底部控制"
        isOpaque = false
        // Keep the transparent margins in the window's mouse hit region.
        backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255.0)
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        let host = PlayerTouchView(rootView: PlayerHandle(state: state, standalone: standalone))
        if standalone { host.trackTouches(for: self) }
        host.sizingOptions = []
        contentView = host
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                           owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        refreshHover()
    }

    override func mouseExited(with event: NSEvent) {
        refreshHover()
    }

    override func mouseMoved(with event: NSEvent) {
        refreshHover()
    }

    private func refreshHover(at mouse: NSPoint = NSEvent.mouseLocation) {
        guard let parent else { return }
        let near = frame.insetBy(dx: -22, dy: -24).contains(mouse)
        let hovered = frame.contains(mouse)
        let bar = NSRect(x: frame.midX - 43, y: frame.maxY - 16, width: 86, height: 16)
        updateHandleMenu(bar: bar, mouse: mouse, parent: parent)
        let visible = near || parent.frame.contains(mouse) || state.pressed || handleMenuPanel != nil
        if state.visible != visible { state.visible = visible }
        if state.hovered != hovered { state.hovered = hovered }
    }

    private func updateHandleMenu(bar: NSRect, mouse: NSPoint, parent: NSWindow) {
        guard !state.pressed, !isResizing else {
            hideHandleMenu()
            return
        }
        guard let handleMenuPanel else {
            if !standalone && bar.contains(mouse) { showHandleMenu(parent) }
            return
        }
        // Keep the direct path from the handle to the menu open without a time delay.
        let menuFrame = handleMenuPanel.frame
        let overMenu = menuFrame.contains(mouse)
        if overMenu { enteredMenu = true }
        let inTransit = !enteredMenu && ((standalone ? frame : bar).contains(mouse) ||
            (mouse.x >= bar.minX && mouse.x <= bar.maxX && bar.union(menuFrame).contains(mouse)))
        let inside = overMenu || inTransit
        if inside && menuFadingOut {
            menuFadingOut = false
            fadeMenu(handleMenuPanel, visible: true)
        } else if !inside && !menuFadingOut {
            menuFadingOut = true
            fadeMenu(handleMenuPanel, visible: false)
        }
    }

    private func fadeMenu(_ panel: NSPanel, visible: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = visible ? 1 : 0
        } completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard !visible, let self, let panel, self.handleMenuPanel === panel, self.menuFadingOut else { return }
                self.hideHandleMenu()
            }
        }
    }

    private func showHandleMenu(_ parent: NSWindow) {
        let size = StatusHandleMenu.size(standalone: standalone)
        let visible = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent.frame
        let x = min(max(visible.minX, parent.frame.midX - size.width / 2), visible.maxX - size.width)
        let below = parent.frame.minY - 16 - size.height
        let y = below >= visible.minY ? below : parent.frame.maxY + 6
        let panel = HandleMenuPanel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Flowflow 快捷菜单"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        let menu = StatusBarController.shared.handleMenu(standalone: standalone)
        let host = NSHostingView(rootView: StatusHandleMenu(menu: menu, state: state, standalone: standalone) { [weak self] in
            self?.hideHandleMenu()
        })
        host.sizingOptions = []
        if standalone {
            panel.contentView = host
        } else {
            let surface = PlayerSurface.popover(frame: NSRect(origin: .zero, size: size), radius: 14)
            host.frame = surface.bounds
            surface.addSubview(host)
            panel.contentView = surface
        }
        panel.pointerChanged = { [weak self] in self?.refreshHover() }
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                           owner: panel, userInfo: nil))
        handleMenuPanel = panel
        menuKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            self.hideHandleMenu()
            return nil
        }
        panel.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        fadeMenu(panel, visible: true)
    }

    private func hideHandleMenu() {
        menuFadingOut = false
        enteredMenu = false
        if let menuKeyMonitor { NSEvent.removeMonitor(menuKeyMonitor) }
        menuKeyMonitor = nil
        guard let panel = handleMenuPanel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        handleMenuPanel = nil
    }

    func attach(to player: NSWindow) {
        level = player.level
        collectionBehavior = player.collectionBehavior
        // Hover controls visibility only. A click may arrive before the next hover check.
        ignoresMouseEvents = false
        player.addChildWindow(self, ordered: .above)
        align()
        orderFrontRegardless()
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHover() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        refreshHover()
    }

    func align() {
        guard let player = parent else { return }
        // Overlap the bottom edge so rounding during a resize cannot expose a gap.
        let origin = NSPoint(x: player.frame.midX - frame.width / 2, y: player.frame.minY - frame.height + 1)
        if frame.origin != origin { setFrameOrigin(origin) }
    }

    private func updateReturnArrow() {
        let ready = state.returnProgress * LyricsPanelSizing.returnTravel >= LyricsPanelSizing.returnThreshold
        if let panel = returnArrowPanel {
            if returnArrowVisible != ready { fadeReturnArrow(panel, visible: ready) }
            return
        }
        guard ready else { return }
        let size = NSSize(width: 64, height: 54)
        let origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - 16 - size.height)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = level
        panel.collectionBehavior = collectionBehavior
        let host = NSHostingView(rootView: ReturnArrow(state: state))
        host.sizingOptions = []
        panel.contentView = host
        returnArrowPanel = panel
        panel.alphaValue = 0
        addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        fadeReturnArrow(panel, visible: true)
    }

    private func fadeReturnArrow(_ panel: NSPanel, visible: Bool) {
        returnArrowVisible = visible
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = visible ? 1 : 0
        } completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard !visible, let self, let panel, self.returnArrowPanel === panel, !self.returnArrowVisible else { return }
                self.removeReturnArrow()
            }
        }
    }

    private func removeReturnArrow() {
        guard let panel = returnArrowPanel else { return }
        removeChildWindow(panel)
        panel.orderOut(nil)
        returnArrowPanel = nil
        returnArrowVisible = false
    }

    func detach(preservingLayout: Bool = false) {
        removeReturnArrow()
        hideHandleMenu()
        hoverTimer?.invalidate()
        hoverTimer = nil
        state.visible = false
        scrollLink?.invalidate()
        scrollLink = nil
        stopListeningForCancel()
        settleTimer?.invalidate()
        settleTimer = nil
        if !preservingLayout {
            state.dragHeight = nil
            state.menuHeight = nil
            state.headerCollapse = 0
            state.returnProgress = 0
            state.detachProgress = 0
            state.switchBlur = 0
            focusTask?.cancel()
            motion.setPaused(false, immediate: true)
        }
        startFrame = nil
        trackpadContact = false
        state.pressed = false
        state.hovered = false
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    private func updateStandalone(_ player: NSWindow, top: CGFloat, height: CGFloat, collapse: CGFloat) {
        let compression = max(0, LyricsPanelSizing.compactLyricsHeight - height)
        let progress = compression / LyricsPanelSizing.returnTravel
        let lyricsHeight = max(LyricsPanelSizing.minimumLyricsHeight, height + compression - LyricsPanelSizing.playerChromeHeight * (1 - collapse))
        if state.headerCollapse != collapse { state.headerCollapse = collapse }
        if state.dragHeight != lyricsHeight { state.dragHeight = lyricsHeight }
        let returnChanged = state.returnProgress != progress
        if returnChanged { state.returnProgress = progress }
        let next = NSRect(x: player.frame.minX, y: top - height, width: player.frame.width, height: height)
        if next != player.frame { player.setFrame(next, display: false) }
        align()
        if returnChanged { updateReturnArrow() }
    }

    private func updateMenu(height: CGFloat) {
        if let player = parent {
            let limit = maximumHeight(player, top: player.frame.maxY)
            let progress = max(0, height - limit) / LyricsPanelSizing.detachTravel
            if state.detachProgress != progress { state.detachProgress = progress }
        }
        if state.menuHeight != height { state.menuHeight = height }
        StatusBarController.shared.resizeMenu(to: height, animated: false)
    }

    private func settle(_ player: NSWindow, compact: Bool, destination: CGFloat? = nil) {
        let sizing = LyricsPanelSizing.self
        let expandedMin = sizing.playerChromeHeight + sizing.minimumLyricsHeight
        let start = player.frame.height
        let top = player.frame.maxY
        let end = destination ?? (compact ? (standalone ? sizing.compactLyricsHeight : sizing.songOnlyHeight)
            : min(maximumHeight(player, top: top), max(expandedMin, start)))
        let from = state.headerCollapse
        let target: CGFloat = compact ? 1 : 0
        let started = ProcessInfo.processInfo.systemUptime
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.24
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak player] timer in
            MainActor.assumeIsolated {
                guard let self, let player else { timer.invalidate(); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                let t = duration == 0 || start == end ? 1 : min(1, elapsed / duration)
                let progress = CGFloat(1 - pow(1 - t, 3))
                let height = start + (end - start) * progress
                if self.standalone {
                    self.updateStandalone(player, top: top, height: height, collapse: from + (target - from) * progress)
                } else {
                    self.updateMenu(height: height)
                }
                guard t == 1 else { return }
                timer.invalidate()
                if self.standalone {
                    UserDefaults.standard.set(Double(max(sizing.minimumLyricsHeight, end - sizing.playerChromeHeight)), forKey: "player.lyricsHeight")
                    self.state.dragHeight = nil
                    FloatingLyricsWindowController.shared.setCompactPlayer(compact)
                } else {
                    if !compact {
                        UserDefaults.standard.set(Double(end - sizing.playerChromeHeight), forKey: "menu.lyricsHeight")
                    }
                    self.state.menuCompact = compact
                    self.state.menuHeight = nil
                }
                withAnimation(.easeOut(duration: 0.2)) { self.state.resizing = false }
                self.settleTimer = nil
            }
        }
        settleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func hitsHandle(_ point: NSPoint) -> Bool {
        NSRect(origin: .zero, size: frame.size).contains(point)
    }

    private func beginResize(_ player: NSWindow) {
        hideHandleMenu()
        settleTimer?.invalidate()
        settleTimer = nil
        startFrame = player.frame
        switchThresholdActive = false
        state.resizing = true
        stopListeningForCancel()
        cancelMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.startFrame != nil else { return event }
            self.cancelResize()
            return nil
        }
        startCollapse = standalone ? state.headerCollapse : (player.frame.height == LyricsPanelSizing.songOnlyHeight ? 1 : 0)
    }

    private func stopListeningForCancel() {
        if let cancelMonitor { NSEvent.removeMonitor(cancelMonitor) }
        cancelMonitor = nil
    }

    private func cancelResize() {
        guard let player = parent, let initial = startFrame else { return }
        scrollLink?.invalidate()
        scrollLink = nil
        stopListeningForCancel()
        startFrame = nil
        state.pressed = false
        let maximum = maximumHeight(player, top: initial.maxY)
        let minimum = standalone ? LyricsPanelSizing.compactLyricsHeight : LyricsPanelSizing.songOnlyHeight
        let destination = min(maximum, max(minimum, initial.height))
        settle(player, compact: destination == minimum, destination: destination)
    }

    private func maximumHeight(_ player: NSWindow, top: CGFloat) -> CGFloat {
        let sizing = LyricsPanelSizing.self
        let screenBounds = standalone ? player.screen?.frame : player.screen?.visibleFrame
        let bottom = (screenBounds?.minY ?? 0) + sizing.handleSpace
        return min(sizing.playerChromeHeight + sizing.maximumLyricsHeight,
                   max(sizing.playerChromeHeight + sizing.minimumLyricsHeight, top - bottom))
    }

    private var collapseResistance: CGFloat {
        let sizing = LyricsPanelSizing.self
        let expandedMin = sizing.playerChromeHeight + sizing.minimumLyricsHeight
        return (expandedMin - sizing.compactLyricsHeight) / (sizing.playerChromeHeight * 1.35)
    }

    private func standaloneCompactDelta(from height: CGFloat) -> CGFloat {
        let sizing = LyricsPanelSizing.self
        let expandedMin = sizing.playerChromeHeight + sizing.minimumLyricsHeight
        let base = min(expandedMin, max(sizing.compactLyricsHeight, height))
        return base - height + (sizing.compactLyricsHeight - base) / collapseResistance
    }

    private func resizeHeight(_ player: NSWindow, from initial: NSRect, delta: CGFloat) -> CGFloat {
        let sizing = LyricsPanelSizing.self
        let expandedMin = sizing.playerChromeHeight + sizing.minimumLyricsHeight
        let compactMin = standalone ? sizing.compactLyricsHeight : sizing.songOnlyHeight
        let maximum = maximumHeight(player, top: initial.maxY)
        let height = initial.height + delta
        if standalone && delta < 0 && height < expandedMin {
            // Continue the same pull past lyrics-only mode into the return gesture.
            let compactDelta = standaloneCompactDelta(from: initial.height)
            if delta < compactDelta {
                let compression = sizing.returnTravel * (1 - exp((delta - compactDelta) / 65))
                return compactMin - compression
            }
            return compactMin + (delta - compactDelta) * collapseResistance
        }
        // Apply resistance while the pointer is moving, then settle back to the limit.
        let elastic: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 12
        if height < compactMin {
            return compactMin - elastic * (1 - exp((height - compactMin) / 24))
        }
        if height > maximum && !standalone {
            return maximum + sizing.detachTravel * (1 - exp((maximum - height) / 80))
        }
        if height > maximum {
            return maximum + elastic * (1 - exp((maximum - height) / 24))
        }
        return height
    }

    private func applyHeight(_ player: NSWindow, top: CGFloat, height: CGFloat) {
        let sizing = LyricsPanelSizing.self
        let expandedMin = sizing.playerChromeHeight + sizing.minimumLyricsHeight
        let compactMin = standalone ? sizing.compactLyricsHeight : sizing.songOnlyHeight
        if standalone {
            let collapse = min(1, max(0, (expandedMin - height) / (expandedMin - compactMin)))
            updateStandalone(player, top: top, height: height, collapse: collapse)
        } else {
            updateMenu(height: height)
        }
        // Feedback follows live input only; settling and momentum remain silent.
        guard state.pressed || (phasedScroll && preciseScroll && !scrollEnded) else { return }
        var active = reachedSwitchThreshold(player, height: player.frame.height)
        if active, !state.pressed, let initial = startFrame {
            let requested = resizeHeight(player, from: initial, delta: scrollDistance)
            active = reachedSwitchThreshold(player, height: requested)
        }
        guard active != switchThresholdActive else { return }
        switchThresholdActive = active
        HapticFeedback.perform()
    }

    private func reachedSwitchThreshold(_ player: NSWindow, height: CGFloat) -> Bool {
        if standalone {
            return height <= LyricsPanelSizing.compactLyricsHeight - LyricsPanelSizing.returnThreshold
        }
        return height >= maximumHeight(player, top: player.frame.maxY) + LyricsPanelSizing.detachThreshold
    }

    private func finishResize(_ player: NSWindow, allowSwitch: Bool = true) {
        if allowSwitch && reachedSwitchThreshold(player, height: player.frame.height) {
            if standalone {
                FloatingLyricsWindowController.shared.returnPlayerToStatusBar()
            } else {
                StatusBarController.shared.openIndependentWindow(onComplete: nil)
            }
            return
        }
        let expandedMin = LyricsPanelSizing.playerChromeHeight + LyricsPanelSizing.minimumLyricsHeight
        let compactMin = standalone ? LyricsPanelSizing.compactLyricsHeight : LyricsPanelSizing.songOnlyHeight
        let fraction = (expandedMin - player.frame.height) / (expandedMin - compactMin)
        settle(player, compact: fraction > (startCollapse > 0.5 ? 0.28 : 0.58))
    }

    private func endScroll() {
        guard let scrollLink else { return }
        stopListeningForCancel()
        scrollLink.invalidate()
        self.scrollLink = nil
        if let parent {
            if !preciseScroll, let initial = startFrame {
                let limit = maximumHeight(parent, top: initial.maxY) - initial.height
                wheelArmed = standalone ? scrollDistance < minimumScrollDistance : scrollDistance > limit
                switchConfirmedAtRelease = wheelCanSwitch && wheelArmed
            }
            finishResize(parent, allowSwitch: switchConfirmedAtRelease)
        }
        startFrame = nil
    }

    @objc private func advanceScroll(_ link: CADisplayLink) {
        guard let player = parent, let initial = startFrame else {
            link.invalidate()
            scrollLink = nil
            return
        }
        let now = CACurrentMediaTime()
        let elapsed = min(0.032, max(0, now - lastScrollFrame))
        lastScrollFrame = now
        let current = player.frame.height
        let target = resizeHeight(player, from: initial, delta: scrollDistance).rounded()
        let remaining = target - current
        let waitingForRelease = standalone && switchConfirmedAtRelease &&
            (trackpadContact || now - returnReleasedAt < 0.12)
        let finished = !waitingForRelease && (!momentumActive || now - lastScrollTime > 0.2) &&
            (scrollEnded ? now - lastScrollTime > 0.08 : !phasedScroll && now - lastScrollTime > 0.14)
        // AppKit can quantize a panel frame to whole points even on Retina.
        let close = abs(remaining) < 1
        if finished && close {
            endScroll()
            return
        }
        guard !close else { return }
        // Precise events already describe continuous finger travel. Only ease discrete
        // wheel steps and the short coast after release, once per display refresh.
        let interval = max(elapsed, link.targetTimestamp - link.timestamp)
        let response = scrollEnded ? 0.040 : 0.016
        let fraction = preciseScroll && !scrollEnded ? 1 : 1 - exp(-interval / response)
        let maximumStep = CGFloat(min(1.0 / 60, interval) * 1920)
        let step = min(maximumStep, max(-maximumStep, remaining * CGFloat(fraction)))
        let rounded = (current + step).rounded()
        let height = rounded == current ? current + (remaining > 0 ? 1 : -1) : rounded
        applyHeight(player, top: initial.maxY, height: height)
        if finished && height == target { endScroll() }
    }

    func trackpadContactChanged(_ touching: Bool, cancelled: Bool = false) {
        trackpadContact = touching
        guard scrollLink != nil else { return }
        if cancelled {
            cancelResize()
        } else if touching {
            scrollEnded = false
            switchConfirmedAtRelease = false
        } else {
            returnReleasedAt = CACurrentMediaTime()
        }
    }

    func scroll(_ event: NSEvent) {
        guard let player = parent, !state.pressed else { return }
        let momentum = !event.momentumPhase.isEmpty
        if momentum {
            guard scrollLink != nil, scrollEnded, !switchConfirmedAtRelease else { return }
            momentumActive = !event.momentumPhase.contains(.ended) && !event.momentumPhase.contains(.cancelled)
            lastScrollTime = CACurrentMediaTime()
            guard momentumActive else { return }
        }
        if !momentum && event.phase.contains(.cancelled) {
            cancelResize()
            return
        }
        if !momentum && event.phase.contains(.ended) {
            guard !scrollEnded, let initial = startFrame else { return }
            // Only deliberate travel before release can authorize a window switch.
            let requested = resizeHeight(player, from: initial, delta: scrollDistance)
            // The display link may still be catching up to the last finger movement.
            switchConfirmedAtRelease = preciseScroll && reachedSwitchThreshold(player, height: requested)
            returnReleasedAt = CACurrentMediaTime()
            lastScrollTime = returnReleasedAt
            momentumActive = false
            scrollEnded = true
            return
        }
        guard event.scrollingDeltaY != 0, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              scrollLink != nil || event.window !== self || hitsHandle(event.locationInWindow) else { return }
        let now = CACurrentMediaTime()
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        if !momentum && scrollEnded && scrollLink != nil {
            scrollLink?.invalidate()
            scrollLink = nil
        }
        if scrollLink == nil {
            phasedScroll = !event.phase.isEmpty
            let settled = settleTimer == nil && !state.resizing
            beginResize(player)
            scrollDistance = 0
            momentumActive = false
            wheelCanSwitch = wheelArmed && !event.hasPreciseScrollingDeltas && settled
            wheelArmed = false
            lastScrollTime = now
            let sizing = LyricsPanelSizing.self
            minimumScrollDistance = standalone
                ? standaloneCompactDelta(from: player.frame.height)
                : sizing.songOnlyHeight - player.frame.height
            moved = true
            lastScrollFrame = now
            let link = player.displayLink(target: self, selector: #selector(advanceScroll(_:)))
            scrollLink = link
            link.add(to: .main, forMode: .common)
        }
        guard let initial = startFrame else { return }
        if !momentum {
            phasedScroll = phasedScroll || !event.phase.isEmpty
            preciseScroll = event.hasPreciseScrollingDeltas
            scrollEnded = false
            momentumActive = false
            switchConfirmedAtRelease = false
        }
        lastScrollTime = now
        let step: CGFloat = preciseScroll ? 1 : 12
        let movement = event.scrollingDeltaY * direction * step
        let delta = scrollDistance + movement
        let upper = maximumHeight(player, top: initial.maxY) - initial.height
        let lower = minimumScrollDistance - (standalone ? 240 : 54)
        if momentum {
            let lowerLimit = min(minimumScrollDistance, scrollDistance)
            let upperLimit = max(upper, scrollDistance)
            scrollDistance = min(upperLimit, max(lowerLimit, delta))
        } else if !preciseScroll && wheelCanSwitch {
            let outward = standalone ? movement < 0 : movement > 0
            if outward {
                scrollDistance = standalone ? lower : upper + 240
            } else {
                wheelCanSwitch = false
                scrollDistance = delta
            }
        } else {
            scrollDistance = min(upper + (standalone ? 54 : 240), max(lower, delta))
        }
    }

    override func sendEvent(_ event: NSEvent) {
        guard let player = parent else { return }
        switch event.type {
        case .scrollWheel:
            scroll(event)
        case .leftMouseDown:
            guard hitsHandle(event.locationInWindow) else { return }
            if scrollLink != nil { cancelResize() }
            wheelArmed = false
            beginResize(player)
            startY = event.cgEvent?.location.y ?? -convertPoint(toScreen: event.locationInWindow).y
            moved = false
            state.visible = true
            state.hovered = true
            state.pressed = true
        case .leftMouseDragged, .leftMouseUp:
            guard state.pressed, let initial = startFrame else { return }
            let currentY = event.cgEvent?.location.y ?? -convertPoint(toScreen: event.locationInWindow).y
            let delta = currentY - startY
            if moved || abs(delta) >= 1 {
                moved = true
                let height = resizeHeight(player, from: initial, delta: delta)
                applyHeight(player, top: initial.maxY, height: height)
            }
            guard event.type == .leftMouseUp else { return }
            stopListeningForCancel()
            startFrame = nil
            state.pressed = false
            if moved {
                finishResize(player)
            } else {
                state.resizing = false
            }
            guard !moved, hitsHandle(event.locationInWindow) else { return }
            showHandleMenu(player)
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor @Observable private final class HandleState {
    var visible = false
    var dragHeight: CGFloat?
    var headerCollapse: CGFloat = 0
    var returnProgress: CGFloat = 0
    var detachProgress: CGFloat = 0
    var switchBlur: CGFloat = 0
    var menuHeight: CGFloat?
    var menuCompact = false
    var tint: Color = .primary
    var pressed = false
    var hovered = false
    var resizing = false
}

private struct PlayerHandle: View {
    let state: HandleState
    let standalone: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            let progress = min(1, state.detachProgress)
            let morph = min(1, progress * 1.7)
            RoundedRectangle(cornerRadius: 3 + 4 * morph, style: .continuous)
                .fill(state.tint)
                .overlay {
                    RoundedRectangle(cornerRadius: 3 + 4 * morph, style: .continuous)
                        .fill(PlayerSurface.background(dark: colorScheme == .dark).opacity(Double(morph)))
                        .strokeBorder(state.tint, lineWidth: 1.5 * morph)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: state.tint)
                .frame(width: ((state.hovered ? 86 : 74) - 54 * state.returnProgress) * (1 - morph) + 52 * morph,
                       height: (state.hovered ? 6 : 5) * (1 - morph) + 30 * morph)
                .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
                .scaleEffect(state.pressed && state.detachProgress == 0 ? 0.85 : 1)
                .frame(height: 16 + 16 * morph)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: state.pressed)
            if standalone && state.hovered && state.returnProgress == 0 {
                Text("Flowflow by wi111im")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.5))
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .lineLimit(1)
                    .frame(width: 136, height: 14)
                    .padding(.top, 15)
                    .transition(.opacity)
            }
        }
        .frame(width: 136, height: LyricsPanelSizing.handleSpace, alignment: .top)
        .offset(y: state.visible ? 0 : -LyricsPanelSizing.handleSpace)
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state.visible)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("歌词区高度和快捷菜单")
    }
}

private struct ReturnArrow: View {
    let state: HandleState
    @AppStorage("animation.resourceSaving") private var saving = false
    var body: some View {
        SwitchArrow(upward: true, color: state.tint, saving: saving)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct SwitchArrow: View {
    let upward: Bool
    let color: Color
    let saving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS, saving: saving),
                                paused: reduceMotion)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(start))
            let phase = (elapsed / 0.86).truncatingRemainder(dividingBy: 1)
            let travel = reduceMotion ? 0.5 : bounce(phase)
            let compression = reduceMotion ? 0 : max(0, 1 - abs(phase - 0.44) / 0.12)
            Image(systemName: upward ? "arrow.up" : "arrow.down")
                .font(.system(size: upward ? 30 : 40, weight: .bold))
                .foregroundStyle(color)
                .shadow(color: .black.opacity(0.4), radius: 3)
                .scaleEffect(x: 1 + compression * 0.07, y: 1 - compression * 0.1,
                             anchor: upward ? .top : .bottom)
                .offset(y: (1 - travel) * (upward ? 7 : -12))
        }
        .padding(.bottom, upward ? 0 : 20)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bounce(_ phase: Double) -> Double {
        // Accelerate toward the switch, then rebound and settle at the starting point.
        let impact = 0.44
        if phase < impact {
            let fraction = phase / impact
            return fraction * fraction
        }
        let remaining = (1 - phase) / (1 - impact)
        return remaining * remaining * remaining
    }
}

struct TrayMenu: View {
    var standalone = false

    @Bindable var model: DesktopAppModel
    weak var handle: PlayerHandlePanel? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("floatingLyrics.artworkColorEnabled") private var artworkColorEnabled = true
    @AppStorage("floatingLyrics.customColorEnabled") private var customColorEnabled = false
    @AppStorage("floatingLyrics.colorRed") private var colorRed = 1.0
    @AppStorage("floatingLyrics.colorGreen") private var colorGreen = 1.0
    @AppStorage("floatingLyrics.colorBlue") private var colorBlue = 1.0
    @State private var artwork: NSImage?
    @State private var artworkData: Data?
    @State private var artworkRevision: UUID?
    @State private var artworkHover: CGPoint?
    @AppStorage("menu.lyricsHeight") private var savedHeight = 145.0
    @AppStorage("player.lyricsHeight") private var detachedHeight = Double(LyricsPanelSizing.minimumLyricsHeight)
    private var maximumHeight: CGFloat {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let available = (screen?.visibleFrame.height ?? 900) - LyricsPanelSizing.playerChromeHeight - LyricsPanelSizing.handleSpace - 12
        return min(LyricsPanelSizing.maximumLyricsHeight, max(LyricsPanelSizing.minimumLyricsHeight, available))
    }

    var preferredHeight: CGFloat {
        if headerOnly { return LyricsPanelSizing.songOnlyHeight }
        let height = UserDefaults.standard.object(forKey: "menu.lyricsHeight") as? Double ?? 145
        return min(maximumHeight, max(LyricsPanelSizing.minimumLyricsHeight, height)) + LyricsPanelSizing.playerChromeHeight
    }

    private var lyricsHeight: CGFloat {
        if let height = handle?.menuHeight {
            return max(LyricsPanelSizing.minimumLyricsHeight, height - LyricsPanelSizing.playerChromeHeight)
        }
        if let height = handle?.dragHeight { return height }
        if standalone && collapse == 1 { return LyricsPanelSizing.compactLyricsHeight }
        return standalone ? min(LyricsPanelSizing.maximumLyricsHeight, max(LyricsPanelSizing.minimumLyricsHeight, CGFloat(detachedHeight)))
            : min(maximumHeight, max(LyricsPanelSizing.minimumLyricsHeight, CGFloat(savedHeight)))
    }
    private var headerOnly: Bool {
        guard !standalone else { return false }
        if let height = handle?.menuHeight { return height <= LyricsPanelSizing.songOnlyHeight }
        return controller.compactPlayer || handle?.menuCompact == true
    }
    private var spectrumVisibility: Double {
        guard !standalone else { return 1 }
        guard !headerOnly else { return 0 }
        let height = handle?.menuHeight ?? (lyricsHeight + LyricsPanelSizing.playerChromeHeight)
        let progress = min(1, max(0, (height - LyricsPanelSizing.songOnlyHeight) / 64))
        return Double(progress * progress * (3 - 2 * progress))
    }
    private var collapse: CGFloat { standalone ? (handle?.headerCollapse ?? 0) : 0 }
    private var switchReady: Bool {
        !standalone && (handle?.detachProgress ?? 0) * LyricsPanelSizing.detachTravel >= LyricsPanelSizing.detachThreshold
    }
    private var surfaceBlur: CGFloat {
        guard !reduceMotion else { return 0 }
        let switchBlur = handle?.switchBlur ?? 0
        if standalone {
            let compression = (handle?.returnProgress ?? 0) * LyricsPanelSizing.returnTravel
            let onset = LyricsPanelSizing.returnThreshold / 2
            let progress = max(0, compression - onset) / (LyricsPanelSizing.returnTravel - onset)
            return max(switchBlur, progress * 18)
        }
        return max(switchBlur, (handle?.detachProgress ?? 0) * 9)
    }
    private var returnSurfaceHeight: CGFloat? {
        guard standalone, let progress = handle?.returnProgress, progress > 0 else { return nil }
        return LyricsPanelSizing.compactLyricsHeight - progress * LyricsPanelSizing.returnTravel
    }
    private var artworkTiltX: Double {
        guard !reduceMotion, let point = artworkHover else { return 0 }
        return Double(min(1, max(-1, (point.y - 48) / 48))) * 8
    }
    private var artworkTiltY: Double {
        guard !reduceMotion, let point = artworkHover else { return 0 }
        return -Double(min(1, max(-1, (point.x - 48) / 48))) * 8
    }
    private var lyricColor: Color {
        model.lyricColor(artworkEnabled: artworkColorEnabled, customEnabled: customColorEnabled,
                         customColor: Color(red: colorRed, green: colorGreen, blue: colorBlue))
    }
    private let controller = FloatingLyricsWindowController.shared
    var body: some View {
        let rgb = ArtworkLyricColor.adaptiveRGB(lyricColor, dark: colorScheme == .dark)
        let tint = PlayerLyricTint(red: rgb.0, green: rgb.1, blue: rgb.2)
        Group {
        VStack(alignment: .leading, spacing: 0) {
            playerCard
        }
        .environment(model)
        .padding(.horizontal, 18)
        .padding(.top, 18 * (1 - collapse))
        .padding(.bottom, headerOnly ? 18 : 10 * (1 - collapse))
        .fixedSize(horizontal: false, vertical: !standalone)
        .frame(width: 360, height: handle?.menuHeight ?? (headerOnly ? LyricsPanelSizing.songOnlyHeight : lyricsHeight + LyricsPanelSizing.playerChromeHeight * (1 - collapse)), alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { old, new in
            if !standalone && !StatusBarController.shared.isResizingHandle && handle?.menuHeight == nil {
                StatusBarController.shared.resizeMenu(to: new, animated: old > 0)
            }
        }
        // Keep the lyric layout at its normal size and clip the surface at the actual panel edge.
        .frame(height: returnSurfaceHeight, alignment: .top)
        .frame(maxHeight: standalone ? .infinity : nil, alignment: .top)
        .focusEffectDisabled()
        .overlay(alignment: .bottom) {
            if model.showsSpectrum && !headerOnly {
                BottomSpectrum(playing: model.playbackControlIsPlaying)
                    .frame(height: 180)
                    .opacity(spectrumVisibility)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: spectrumVisibility)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .compositingGroup()
        .blur(radius: surfaceBlur)
        .background {
            if standalone {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(PlayerSurface.background(dark: colorScheme == .dark))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(.primary.opacity(0.12), lineWidth: 0.8)
                    }
            }
        }
        .environment(\.panelMotion, handle?.motion)
        .environment(\.panelContentVisible, model.playerVisible)
        .onChange(of: surfaceBlur > 0) { _, blurred in
            handle?.motion.setPaused(blurred)
        }
        .onChange(of: !headerOnly && model.playerVisible, initial: true) { _, visible in
            if model.playerVisible && standalone == controller.detached { model.setSpectrumVisible(visible) }
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if switchReady {
                    SwitchArrow(upward: false, color: tint.color, saving: model.resourceSaving)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: switchReady)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .overlay {
            if !standalone, let progress = handle?.detachProgress, progress > 0 {
                let strength = min(1, progress * 1.7)
                RoundedRectangle(cornerRadius: 14 + 5 * strength, style: .continuous)
                    .strokeBorder(tint.color.opacity(Double(strength) * 0.8), lineWidth: 1.5)
                    .padding(6 * strength)
                    .allowsHitTesting(false)
            }
        }
        .modifier(tint)
        .onChange(of: tint.animatableData, initial: true) { _, _ in
            handle?.setTint(tint.color)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: tint.animatableData)
        .clipShape(RoundedRectangle(cornerRadius: standalone ? 18 : 18 * (handle?.detachProgress ?? 0), style: .continuous))

        }
        .task(id: model.player.currentSong.map { SongInfoSnapshot($0) }) {
            guard let song = model.player.currentSong else {
                artwork = nil; artworkData = nil; artworkRevision = nil
                return
            }
            let requestedSong = SongInfoSnapshot(song)
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
                guard !Task.isCancelled else { return }
                if let data = await ArtworkLyricColor.loadArtwork(for: song), let image = NSImage(data: data) {
                    guard !Task.isCancelled, model.player.currentSong != nil,
                          SongInfoSnapshot(model.player.currentSong) == requestedSong else { return }
                    if data != artworkData {
                        artwork = image
                        artworkData = data
                        artworkRevision = UUID()
                    }
                    if artworkColorEnabled, let rgb = await ArtworkLyricColor.color(for: data),
                       !Task.isCancelled, model.player.currentSong?.id == song.id {
                        let color = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
                        if model.artworkColor != color { model.artworkColor = color }
                    }
                    return
                }
            }
            if !Task.isCancelled, model.player.currentSong != nil,
               SongInfoSnapshot(model.player.currentSong) == requestedSong {
                artwork = nil; artworkData = nil; artworkRevision = nil
            }
        }
        .onDisappear { artworkHover = nil }
    }

    private var playerCard: some View {
        VStack(spacing: 0) {
            if collapse < 1 {
            HStack(spacing: 14) {
                Button {
                    if model.player.currentSong == nil {
                        model.openRecentPlayer()
                        return
                    }
                    guard let id = model.playingApplicationBundleIdentifier,
                          SupportedPlayers.contains(id) else { return }
                    let player = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
                    player?.unhide()
                    guard let url = player?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                        player?.activate(options: [])
                        return
                    }
                    let options = NSWorkspace.OpenConfiguration()
                    options.activates = true
                    options.addsToRecentItems = false
                    NSWorkspace.shared.openApplication(at: url, configuration: options) { _, error in
                        if let error { NSLog("Flowflow could not open player: %@", error.localizedDescription) }
                    }
                } label: {
                    ZStack {
                        Group {
                            if let artwork {
                                Image(nsImage: artwork).resizable().scaledToFill()
                            } else {
                                Color(nsColor: .windowBackgroundColor)
                                    .overlay { Rectangle().fill(.quaternary) }
                                    .overlay {
                                        FlowflowQuotes()
                                            .frame(width: 32, height: 32)
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }
                        .frame(width: 96, height: 96)
                        .id(artworkRevision)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(x: CGFloat(model.trackTransitionDirection) * 8)),
                            removal: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(x: CGFloat(model.trackTransitionDirection) * -8))))
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: artworkRevision)
                    .frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 12))
                    .rotation3DEffect(.degrees(artworkTiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.65)
                    .rotation3DEffect(.degrees(artworkTiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.65)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.38), value: artworkHover)
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(ArtworkPressStyle())
                .focusEffectDisabled()
                .background {
                    GeometryReader { geometry in
                        if let point = artworkHover {
                            let angle = atan2(point.y - geometry.size.height / 2, point.x - geometry.size.width / 2) * 180 / .pi
                            let distanceX = abs(point.x - geometry.size.width / 2) / max(1, geometry.size.width / 2)
                            let distanceY = abs(point.y - geometry.size.height / 2) / max(1, geometry.size.height / 2)
                            let edgeProximity = min(1, max(distanceX, distanceY))
                            RoundedRectangle(cornerRadius: 18)
                                .fill(lyricColor.opacity(0.50))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18)
                                        .fill(AngularGradient(gradient: Gradient(stops: [
                                            .init(color: .white.opacity(0.55), location: 0),
                                            .init(color: lyricColor.opacity(0.55), location: 0.10),
                                            .init(color: .clear, location: 0.25),
                                            .init(color: .clear, location: 0.75),
                                            .init(color: lyricColor.opacity(0.55), location: 0.90),
                                            .init(color: .white.opacity(0.55), location: 1)
                                        ]), center: .center, angle: .degrees(angle)))
                                        .blendMode(.plusLighter)
                                        .opacity(0.15 + 0.85 * edgeProximity)
                                }
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .blur(radius: 18).transition(.opacity)
                        }
                    }.allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: artworkHover != nil)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): artworkHover = point
                    case .ended: artworkHover = nil
                    }
                }
                .disabled(model.player.currentSong != nil && model.playingApplicationBundleIdentifier == nil)
                .help(model.player.currentSong == nil ? "打开最近使用的音乐软件" : "打开正在播放的音乐软件")
                .accessibilityLabel(model.player.currentSong == nil ? "打开最近使用的音乐软件" : "打开正在播放的音乐软件")
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 4) {
                        SongInfoTransition(song: SongInfoSnapshot(model.player.currentSong),
                                           direction: model.trackTransitionDirection, reduceMotion: reduceMotion)
                        NetEaseFavoriteButton(songID: model.player.currentSong?.id,
                                              supported: model.playingApplicationBundleIdentifier == NetEaseFavorite.bundleID,
                                              color: ArtworkLyricColor.adaptiveTextColor(lyricColor, dark: colorScheme == .dark),
                                              glowColor: saturatedGlow(lyricColor))
                            .offset(y: -5)
                    }
                    TrayProgressBar(model: model,
                        color: ArtworkLyricColor.adaptiveTextColor(lyricColor, dark: colorScheme == .dark),
                        highlightColor: lyricColor)
                        .background {
                            if standalone { PlayerProgressRegion() }
                        }
                    HStack(spacing: 10) {
                        TrayPlaybackButton(symbol: "minus", label: "歌词延后 0.1 秒", glowColor: lyricColor) { model.player.adjustOffset(by: -0.1) }
                        TrayPlaybackButton(symbol: "backward.end.fill", label: "上一首", glowColor: lyricColor) { model.sendPlaybackCommand(5) }
                        TrayPlaybackButton(symbol: model.playbackControlIsPlaying ? "pause.fill" : "play.fill", label: model.playbackControlIsPlaying ? "暂停" : "播放", glowColor: lyricColor) { model.sendPlaybackCommand(2) }
                        TrayPlaybackButton(symbol: "forward.end.fill", label: "下一首", glowColor: lyricColor) { model.sendPlaybackCommand(4) }
                        TrayPlaybackButton(symbol: "plus", label: "歌词提前 0.1 秒", glowColor: lyricColor) { model.player.adjustOffset(by: 0.1) }
                    }
                    .buttonStyle(ArtworkPressStyle())
                    .frame(maxWidth: .infinity)
                    .background { if standalone { PlayerProgressRegion(controls: true) } }
                    .offset(y: 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 96)
            .scaleEffect(x: 1 - collapse * 0.12, y: 1 - collapse * 0.26, anchor: .top)
            .offset(y: -96 * collapse)
            .opacity(1 - collapse)
            .frame(height: 110 * (1 - collapse), alignment: .top)
            .mask {
                // Leave room for the glow, then hide the header as it slides away.
                Rectangle()
                    .padding(.horizontal, -18)
                    .padding(.top, -18 * (1 - collapse))
                    .padding(.bottom, -18 * (1 - collapse))
            }
            .allowsHitTesting(collapse < 0.05)
            }
            if !headerOnly {
                DesktopFloatingLyricsWindow(menuPreview: true, previewHeight: lyricsHeight, lyricsOnly: standalone && collapse > 0.95)
                    .frame(width: 360)
                    .frame(width: 324)
            }
        }
        .frame(width: 324, height: headerOnly ? 96 : 110 * (1 - collapse) + lyricsHeight, alignment: .top)
        .contentShape(Rectangle())
    }

    private func saturatedGlow(_ color: Color) -> Color {
        guard let rgb = NSColor(color).usingColorSpace(.deviceRGB) else { return color }
        return Color(nsColor: NSColor(calibratedHue: rgb.hueComponent,
                                     saturation: min(1, rgb.saturationComponent * 1.45),
                                     brightness: rgb.brightnessComponent, alpha: 1))
    }
}

private enum HapticFeedback {
    static var enabled: Bool {
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: "interaction.hapticsEnabled") as? Bool { return value }
        return defaults.string(forKey: "interaction.hapticStrength") != "off"
    }
    static func perform() {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

private enum PreferencesCategory: String, CaseIterable, Identifiable {
    case lyrics = "歌词", window = "窗口与界面", spectrum = "频谱", performance = "性能", about = "关于"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .lyrics: return "text.quote"
        case .window: return "macwindow"
        case .spectrum: return "waveform"
        case .performance: return "speedometer"
        case .about: return "info.circle"
        }
    }
}

private struct PreferencesOffsets: PreferenceKey {
    struct Value: Equatable {
        var headings: [PreferencesCategory: CGFloat] = [:]
        var bottom: CGFloat = .infinity
    }

    static var defaultValue: Value { Value() }
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.headings.merge(next.headings, uniquingKeysWith: { _, new in new })
        value.bottom = min(value.bottom, next.bottom)
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .padding(.horizontal, -10)
                }
        }
    }
}

private struct SettingsRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .frame(width: 98, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsAccent: Color = .accentColor
}

private struct SettingsActionStyle: ButtonStyle {
    @Environment(\.settingsAccent) private var accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(accent)
            .padding(.vertical, 4)
            .padding(.trailing, 10)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(accent.opacity(configuration.isPressed ? 0.2 : 0.07))
                    .padding(.leading, -10)
            }
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

private struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.settingsAccent) private var accent
    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }
    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(ColoredCheckbox(accent: accent))
    }
}

private struct ColoredCheckbox: ToggleStyle {
    let accent: Color
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                configuration.label
                RoundedRectangle(cornerRadius: 4)
                    .fill(configuration.isOn ? accent : Color.primary.opacity(0.1))
                    .frame(width: 16, height: 16)
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(accent.contrastingForeground)
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "已勾选" : "未勾选")
    }
}

private struct ProjectLink: View {
    let accent: Color
    @State private var proximity: CGFloat = 0
    private var hovered: Bool { proximity == 1 }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Link(destination: URL(string: "https://github.com/wi111im/Flowflow")!) {
            ZStack(alignment: .leading) {
                Text("Flowflow by wi111im")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .overlay {
                        Text("Flowflow by wi111im")
                            .font(.caption)
                            .foregroundStyle(accent)
                            .opacity(proximity)
                    }
                    .opacity(hovered ? 0 : 1)
                Text("在Github上访问")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(accent)
                    .scaleEffect(hovered || reduceMotion ? 1 : 0.8, anchor: .leading)
                    .opacity(hovered ? 1 : 0)
            }
            // Reserve the full size of both labels throughout the transition.
            .fixedSize()
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(PointerDistance(proximity: $proximity))
            .animation(.easeInOut(duration: 0.24), value: hovered)
        }
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .accessibilityLabel("在Github上访问")
    }
}

private struct PointerDistance: NSViewRepresentable {
    @Binding var proximity: CGFloat
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.view = view
        context.coordinator.update = { proximity = $0 }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    @MainActor final class Coordinator: NSObject {
        weak var view: NSView?
        var update: ((CGFloat) -> Void)?
        private var timer: Timer?
        private var last: CGFloat = 0
        override init() {
            super.init()
            let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(sample), userInfo: nil, repeats: true)
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        @objc private func sample() {
            guard let view, let window = view.window, window.isVisible else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let dx = max(0, abs(point.x - view.bounds.midX) - view.bounds.width / 2)
            let dy = max(0, abs(point.y - view.bounds.midY) - view.bounds.height / 2)
            let value = max(0, 1 - hypot(dx, dy) / 100)
            if value != last { last = value; update?(value) }
        }
        func stop() { timer?.invalidate() }
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.stop() }
}

private struct PreferencesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var category: PreferencesCategory = .lyrics
    @State private var navigatingFromSidebar = false
    @Namespace private var sidebarSelection
    @AppStorage("interaction.hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("interface.appearance") private var interfaceAppearance = InterfaceAppearance.system
    @AppStorage("spectrum.style") private var spectrumStyle = SpectrumStyle.aurora
    @AppStorage("spectrum.sharpness") private var spectrumSharpness = 0.7
    @AppStorage("spectrum.blur") private var spectrumBlur = 0.25
    @AppStorage("spectrum.height") private var spectrumHeight = SpectrumHeight.defaultValue
    @Bindable var model: DesktopAppModel
    @AppStorage("floatingLyrics.hoverControls") private var hoverControls = true
    @AppStorage("floatingLyrics.readabilityStrength") private var readabilityStrength = 0.5
    @AppStorage("floatingLyrics.projectionStrength") private var projectionStrength = 0.45
    @AppStorage("floatingLyrics.beatFlash") private var beatFlash = false
    @AppStorage("floatingLyrics.beatBrightness") private var beatBrightness = 0.5
    @AppStorage("floatingLyrics.blackOutline") private var blackOutline = false
    @AppStorage("floatingLyrics.characterFloat") private var characterFloat = true
    @AppStorage("floatingLyrics.floatAmplitude") private var floatAmplitude = 6.0
    @AppStorage("floatingLyrics.artworkColorEnabled") private var artworkColorEnabled = true
    @AppStorage("floatingLyrics.customColorEnabled") private var customColorEnabled = false
    @AppStorage("floatingLyrics.colorRed") private var colorRed = 1.0
    @AppStorage("floatingLyrics.colorGreen") private var colorGreen = 1.0
    @AppStorage("floatingLyrics.colorBlue") private var colorBlue = 1.0
    @AppStorage("floatingLyrics.positionPreset") private var positionPreset = ""
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @State private var installedFonts = [String]()
    @State private var lastFontRefresh = -Double.infinity
    @State private var confirmingReset = false
    @State private var confirmingResetAgain = false
    @AppStorage("floatingLyrics.fixedPosition") private var fixedPosition = false
    var body: some View {
        @Bindable var prefs = model.settings.floatingLyrics
        let songColor = model.lyricColor(artworkEnabled: artworkColorEnabled, customEnabled: customColorEnabled,
                                         customColor: Color(red: colorRed, green: colorGreen, blue: colorBlue))
        let rgb = ArtworkLyricColor.adaptiveRGB(songColor, dark: colorScheme == .dark)
        let settingsTint: Color = rgb == (0, 0, 0) ? .black : Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        let selectionColor = settingsTint.opacity(colorScheme == .dark ? 0.85 : 0.9)
        ScrollViewReader { proxy in
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(PreferencesCategory.allCases) { item in
                    Button {
                        category = item
                        navigatingFromSidebar = true
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(item, anchor: .top)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).frame(width: 20)
                            Text(item.rawValue)
                        }
                            .foregroundStyle(category == item ? settingsTint.contrastingForeground : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background {
                                if category == item {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(selectionColor)
                                        .matchedGeometryEffect(id: "selection", in: sidebarSelection)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(10)
            .animation(.timingCurve(0.16, 1, 0.30, 1, duration: 0.28), value: category)
            .frame(width: 150)
            .background(.regularMaterial)
            Divider()
                GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        marker(.lyrics)
            SettingsGroup("歌词内容") {
                Button("搜索歌词") { StatusBarController.shared.showSearch() }
                    .buttonStyle(SettingsActionStyle())
                    .disabled(model.player.currentSong == nil)
                SettingsToggle("显示翻译", isOn: $prefs.showsTranslation)
                SettingsToggle("显示后续歌词", isOn: $prefs.showsNextLine)
                    .help("桌面悬浮歌词显示下一句，播放器按歌词区高度显示后续多句。")
                SettingsToggle("为没有逐词歌词的歌曲估算逐词高亮", isOn: $prefs.estimateWordTiming)
                    .help("缺少逐词或逐字时间时，按词或字平均分配该句的播放时间。已有时间标记的歌词沿用原标记。")
            }
            SettingsGroup("歌词文字") {
                SettingsRow("字体") {
                    LyricsFontPicker(selection: $prefs.fontFamily, families: installedFonts)
                        .frame(width: 240, height: 24)
                }
                SettingsRow("字号") {
                    NumericSlider(value: $prefs.fontScale, range: FloatingLyricsPreferences.fontScaleRange, scale: 100, suffix: "%", label: "字号", aligned: true)
                }
                SettingsRow("字重") {
                    Picker("字重", selection: $prefs.fontWeight) {
                    ForEach(LyricsFontWeight.allCases) { Text($0.title).tag($0) }
                }
                    .labelsHidden()
                }
                SettingsRow("对齐") {
                    Picker("对齐", selection: Binding(get: { prefs.textAlignment }, set: { FloatingLyricsWindowController.shared.applyTextAlignment($0) })) {
                        ForEach(FloatingLyricsTextAlignment.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                }
                SettingsRow("文字效果") {
                    Picker("文字效果", selection: $prefs.textEffect) {
                    ForEach(FloatingLyricsTextEffect.allCases) { Text($0.title).tag($0) }
                }
                    .labelsHidden()
                }
                if prefs.textEffect == .glow {
                    SettingsRow("发光强度") { NumericSlider(value: $prefs.glowIntensity, range: FloatingLyricsPreferences.glowIntensityRange, label: "发光强度", aligned: true) }
                    SettingsRow("发光范围") { NumericSlider(value: $prefs.glowRadius, range: 2...30, label: "发光范围", aligned: true) }
                }
                SettingsRow("文字不透明度") { NumericSlider(value: $prefs.textOpacity, range: FloatingLyricsPreferences.textOpacityRange, scale: 100, suffix: "%", label: "文字不透明度", aligned: true) }
                SettingsRow("行间距") { NumericSlider(value: $prefs.lineSpacing, range: FloatingLyricsPreferences.lineSpacingRange, label: "行间距", aligned: true) }
            }
            SettingsGroup("歌词颜色与清晰度") {
                SettingsToggle("跟随歌曲封面颜色", isOn: artworkColorBinding)
                SettingsToggle("自定义歌词颜色", isOn: customColorBinding)
                if customColorEnabled && !artworkColorEnabled {
                    ColorPicker("歌词颜色", selection: lyricColor, supportsOpacity: false)
                }
                SettingsToggle("文字细黑边", isOn: $blackOutline)
                SettingsRow("易读性强度") {
                    NumericSlider(value: $readabilityStrength, range: 0...1, step: 0.01, scale: 100, suffix: "%", label: "易读性强度", aligned: true)
                }
                .help("调节歌词附近的调暗和柔和阴影；开启细黑边时也会适度增强黑边。")
                SettingsRow("歌词投影") {
                    NumericSlider(value: $projectionStrength, range: 0...1, step: 0.01, scale: 100, suffix: "%", label: "歌词投影", aligned: true)
                }.help("调整桌面悬浮歌词下方深色投影的强度。")
            }
            SettingsGroup("歌词动态效果") {
                SettingsToggle("唱过的歌词逐渐淡出", isOn: $prefs.dimCompletedLyrics)
                    .help("关闭后，唱过的文字和辉光保持原有透明度。")
                SettingsToggle("逐字轻微漂浮", isOn: $characterFloat)
                SettingsRow("漂浮幅度") {
                    NumericSlider(value: $floatAmplitude, range: 0...6, step: 0.1, label: "漂浮幅度", aligned: true)
                }
                .disabled(!characterFloat)
                SettingsToggle("歌词随鼓点闪动", isOn: $beatFlash)
                    .help("开启后需要系统音频权限。仅在本机检测鼓点。")
                if beatFlash {
                    SettingsRow("闪动亮度") {
                        NumericSlider(value: $beatBrightness, range: 0...1, step: 0.01, scale: 100, suffix: "%", label: "闪动亮度", aligned: true)
                    }
                }
            }
                        marker(.window)
            SettingsGroup("歌词位置") {
                SettingsRow("预设位置") {
                    Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                        ForEach(0..<3) { y in
                            GridRow {
                                ForEach(0..<3) { x in
                                    let preset = LyricsPositionPreset.allCases[y * 3 + x]
                                    Button {
                                        FloatingLyricsWindowController.shared.applyPositionPreset(preset)
                                    } label: {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(positionPreset == preset.rawValue ? settingsTint : Color.primary.opacity(0.09))
                                            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5) }
                                            .frame(width: 28, height: 18)
                                    }
                                    .buttonStyle(.plain)
                                    .help(preset.title).accessibilityLabel(preset.title)
                                }
                            }
                        }
                    }
                    .padding(5)
                    .background { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1) }
                }
                SettingsRow("位置微调") {
                    HStack(spacing: 6) {
                        positionNudge("arrow.left", label: "向左移动", dx: -1, dy: 0)
                        positionNudge("arrow.up", label: "向上移动", dx: 0, dy: 1)
                        positionNudge("arrow.down", label: "向下移动", dx: 0, dy: -1)
                        positionNudge("arrow.right", label: "向右移动", dx: 1, dy: 0)
                    }
                }.help("点按移动 1 点。按住 0.4 秒后开始连续移动，逐渐加速，5 秒后保持每秒 150 点。松开即停。预设位置下的微调会随歌词变化保留。")
            }
            SettingsGroup("悬浮窗口") {
                SettingsToggle("悬停控制", isOn: $hoverControls)
                    .help("将指针移到桌面悬浮歌词上时显示播放控制。")
                SettingsToggle("固定位置", isOn: $fixedPosition)
            }
            SettingsGroup("界面与触觉") {
                SettingsRow("界面色彩") {
                    Picker("界面色彩", selection: $interfaceAppearance) {
                    ForEach(InterfaceAppearance.allCases) { Text($0.title).tag($0) }
                }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                SettingsToggle("窗口切换震动反馈", isOn: $hapticsEnabled)
                .help("控制窗口切换时进入和退出触发区域的触觉反馈。")
            }
                        marker(.spectrum)
            SettingsGroup("底部频谱") {
                SettingsToggle("显示频谱", isOn: $model.spectrumEnabled)
                    .help("控制状态栏和独立播放器底部的频谱。关闭后仍可使用歌词随鼓点闪动。")
                if model.resourceSaving && model.spectrumEnabled {
                    Text("省资源模式已暂停频谱。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Group {
                    SettingsRow("频谱样式") {
                    Picker("频谱样式", selection: $spectrumStyle) {
                        ForEach(SpectrumStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .labelsHidden()
                }
                    SettingsRow("频谱高度") {
                        NumericSlider(value: $spectrumHeight, range: SpectrumHeight.range, step: 0.01, scale: 100, suffix: "%", label: "频谱高度", aligned: true)
                    }
                    SettingsRow("波峰尖锐度") {
                        NumericSlider(value: $spectrumSharpness, range: 0...1, step: 0.01, scale: 100, suffix: "%", label: "波峰尖锐度", aligned: true)
                    }
                    SettingsRow("辉光模糊度") {
                        NumericSlider(value: $spectrumBlur, range: 0...1, step: 0.01, scale: 100, suffix: "%", label: "辉光模糊度", aligned: true)
                    }
                }
                .disabled(!model.spectrumEnabled)
            }
                        marker(.performance)
            SettingsGroup("性能") {
                SettingsToggle("省资源模式", isOn: $model.resourceSaving)
                if model.resourceSaving {
                    Text("歌词动画最高 15 帧/秒，换句时直接切换。暂停文字漂浮、鼓点闪动、歌词辉光、投影和频谱。长歌名静态显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                SettingsRow("目标帧率") {
                    NumericSlider(value: $targetFPS, range: AnimationFrameRate.range, step: 5, suffix: "帧", label: "目标帧率", aligned: true)
                }
                .onChange(of: targetFPS, initial: true) { _, rate in BeatFlash.shared.setTargetFPS(rate) }
                .help("设置歌词、频谱和播放器持续动画的目标帧率。省资源模式下，歌词最高 15 帧/秒。实际帧率受系统和显示器影响。")
            }
            SettingsGroup("设置管理") {
                Button("恢复默认设置") { confirmingReset = true }
                    .buttonStyle(SettingsActionStyle())
                    .confirmationDialog("恢复默认设置？", isPresented: $confirmingReset, titleVisibility: .visible) {
                        Button("继续") {
                            DispatchQueue.main.async { confirmingResetAgain = true }
                        }
                        Button("取消", role: .cancel) { }
                    } message: {
                        Text("将恢复外观、歌词、频谱、性能和窗口设置，并清除已保存的歌曲延迟。")
                    }
            }
                        marker(.about)
            SettingsGroup("关于") {
                SettingsRow("版本号") { Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—") }
                ProjectLink(accent: settingsTint)
            }

                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 14)
                    .padding(.vertical, 20)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: PreferencesOffsets.self,
                                value: .init(bottom: geometry.frame(in: .named("preferencesScroll")).maxY))
                        }
                    }
                }
                .coordinateSpace(name: "preferencesScroll")
                .onPreferenceChange(PreferencesOffsets.self) { offsets in
                    guard !navigatingFromSidebar else { return }
                    let height = viewport.size.height
                    if offsets.bottom <= height + 2 {
                        // Both final sections fit at the same scroll position.
                        category = .about
                    } else if let last = PreferencesCategory.allCases.last(where: { item in
                        let limit = item == .performance ? height * 0.35 : 32
                        return (offsets.headings[item] ?? .infinity) <= limit
                    }) {
                        category = last
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .tracking {
                        navigatingFromSidebar = false
                    }
                }
                }
            }
        }
        .environment(\.settingsAccent, settingsTint)
        .tint(settingsTint)
        .focusEffectDisabled()
        .onAppear {
            if UserDefaults.standard.object(forKey: "interaction.hapticsEnabled") == nil {
                hapticsEnabled = HapticFeedback.enabled
            }
            refreshFonts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshFonts()
        }
        .alert("确认恢复默认设置？", isPresented: $confirmingResetAgain) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) { restoreDefaults() }
        } message: {
            Text("已保存的歌曲延迟将被清除，歌词手动匹配记录会保留。")
        }

    }

    private func marker(_ item: PreferencesCategory) -> some View {
        Color.clear.frame(height: 0)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: PreferencesOffsets.self,
                        value: .init(headings: [item: geometry.frame(in: .named("preferencesScroll")).minY]))
                }
            }
            .id(item)
    }

    private func positionNudge(_ symbol: String, label: String, dx: CGFloat, dy: CGFloat) -> some View {
        PositionNudgeButton(symbol: symbol, label: label, dx: dx, dy: dy)
    }

    private func restoreDefaults() {
        UserDefaults.standard.set(145.0, forKey: "menu.lyricsHeight")
        UserDefaults.standard.set(Double(LyricsPanelSizing.minimumLyricsHeight), forKey: "player.lyricsHeight")
        interfaceAppearance = .system
        hapticsEnabled = true
        model.spectrumEnabled = true
        spectrumStyle = .aurora
        spectrumHeight = SpectrumHeight.defaultValue
        spectrumSharpness = 0.7
        spectrumBlur = 0.25
        targetFPS = AnimationFrameRate.defaultValue
        model.resourceSaving = false
        model.settings.floatingLyrics.reset()
        readabilityStrength = 0.5
        projectionStrength = 0.45
        beatFlash = false
        beatBrightness = 0.5
        blackOutline = false
        characterFloat = true
        floatAmplitude = 6.0
        artworkColorEnabled = true
        customColorEnabled = false
        colorRed = 1.0; colorGreen = 1.0; colorBlue = 1.0
        fixedPosition = false
        hoverControls = true
        model.player.restoreDefaultOffsets()
        UserDefaults.standard.removeObject(forKey: DesktopFloatingLyricsFramePersistence.key)
        if let window = NSApp.windows.first(where: { $0.title == "悬浮歌词" }) {
            let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            if let screen {
                var frame = window.frame
                frame.origin = NSPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2)
                window.setFrame(frame, display: true)
                DesktopFloatingLyricsFramePersistence.save(frame, window: window)
            }
        }
    }

    private var artworkColorBinding: Binding<Bool> {
        Binding(get: { artworkColorEnabled }, set: { enabled in
            if enabled { customColorEnabled = false }
            artworkColorEnabled = enabled
        })
    }

    private var customColorBinding: Binding<Bool> {
        Binding(get: { customColorEnabled }, set: { enabled in
            if enabled { artworkColorEnabled = false }
            customColorEnabled = enabled
        })
    }

    private var lyricColor: Binding<Color> {
        Binding(get: { Color(red: colorRed, green: colorGreen, blue: colorBlue) }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            colorRed = Double(rgb.redComponent)
            colorGreen = Double(rgb.greenComponent)
            colorBlue = Double(rgb.blueComponent)
        })
    }

    private func refreshFonts() {
        // Opening the window can also activate the app. Avoid enumerating and
        // sorting the same system font list twice for that single interaction.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFontRefresh >= 0.5 else { return }
        lastFontRefresh = now
        let families = LyricsFontFamily.installedFamilies()
        if installedFonts != families { installedFonts = families }
        let selected = model.settings.floatingLyrics.fontFamily
        if !selected.isEmpty && !families.contains(selected) {
            model.settings.floatingLyrics.fontFamily = ""
        }
    }
}

private struct LyricsSearchView: View {
    @Bindable var model: DesktopAppModel
    @State private var query = ""
    @State private var results = [TrackCandidate]()
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var applyingID: String?
    @State private var message = ""
    @State private var searched = false
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let song = model.player.currentSong {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前播放").font(.caption).foregroundStyle(.secondary)
                    Text(song.name).font(.headline).lineLimit(2)
                    Text([song.artist, song.albumName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if !model.lyrics.manualMatchSummary.isEmpty {
                        Text(model.lyrics.manualMatchSummary)
                            .font(.caption).foregroundStyle(.tint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("请先在支持的播放器中播放一首歌")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                TextField("输入中文歌名、歌手等关键词", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($queryFocused)
                    .onSubmit { startSearch() }
                    .disabled(model.player.currentSong == nil || searching)
                Button(searching ? "搜索中…" : "搜索") {
                    startSearch()
                }
                .disabled(model.player.currentSong == nil || searching
                          || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }

            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }

            Group {
                if searching && results.isEmpty {
                    ProgressView("正在搜索…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    Text(searched ? "没有找到相关歌曲，换个关键词试试" : "Apple Music 歌名对不上时，可在这里搜中文名并手动选择")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, 8)
                } else {
                    List(results) { candidate in
                        Button {
                            apply(candidate)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(candidate.name).font(.body.weight(.medium)).lineLimit(2)
                                    Text(candidate.artistText)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    if !candidate.album.isEmpty {
                                        Text(candidate.album)
                                            .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(candidate.durationText)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if applyingID == candidate.id {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text("使用").font(.caption).foregroundStyle(.tint)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                        .disabled(applyingID != nil)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                if !model.lyrics.manualMatchSummary.isEmpty {
                    Button("清除手动匹配") {
                        model.clearLyricsMatch()
                        message = "已清除手动匹配，将重新自动匹配"
                    }
                    .disabled(applyingID != nil)
                }
                Spacer()
                Text("来源：网易云搜索")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .onAppear {
            syncQueryFromSong(force: query.isEmpty)
            queryFocused = true
            if model.player.currentSong != nil,
               !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !searched {
                startSearch()
            }
        }
        .onDisappear {
            searchTask?.cancel()
            searching = false
        }
        .onChange(of: model.player.currentSong?.id) { _, _ in
            searchTask?.cancel()
            searching = false
            syncQueryFromSong(force: true)
            results = []
            searched = false
            message = ""
            applyingID = nil
        }
    }

    private func syncQueryFromSong(force: Bool) {
        guard force || query.isEmpty, let song = model.player.currentSong else { return }
        query = [song.name, song.artist].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func startSearch() {
        searchTask?.cancel()
        searchTask = Task { await runSearch() }
    }

    @MainActor
    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.player.currentSong != nil, !trimmed.isEmpty else { return }
        searching = true
        message = ""
        defer { if !Task.isCancelled { searching = false } }
        do {
            let matches = try await model.searchLyrics(query: trimmed)
            guard !Task.isCancelled else { return }
            results = matches
            searched = true
            message = results.isEmpty ? "" : "找到 \(results.count) 首，点选即可匹配到当前播放"
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            searched = true
            message = error.localizedDescription
        }
    }

    private func apply(_ candidate: TrackCandidate) {
        applyingID = candidate.id
        message = "正在应用《\(candidate.name)》…"
        let songID = model.player.currentSong?.id
        model.applyLyricsMatch(candidate)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard model.player.currentSong?.id == songID, applyingID == candidate.id else { return }
            applyingID = nil
            message = "已匹配《\(candidate.name)》，下次播放会自动使用"
        }
    }
}


private struct PositionNudgeButton: View {
    let symbol: String
    let label: String
    let dx: CGFloat
    let dy: CGFloat
    @State private var pressedAt: TimeInterval?
    @State private var didRepeat = false

    var body: some View {
        Button {
            if !didRepeat { move(1) }
            didRepeat = false
        } label: {
            Image(systemName: symbol).frame(width: 20)
        }
        .buttonStyle(TrackingStyle(pressedAt: $pressedAt))
        .buttonRepeatBehavior(.disabled)
        .task(id: pressedAt) {
            guard let start = pressedAt else { return }
            didRepeat = false
            var motion = PositionNudgeMotion()
            while !Task.isCancelled && pressedAt == start {
                do {
                    try await Task.sleep(for: .seconds(1.0 / 60))
                } catch { return }
                guard !Task.isCancelled, pressedAt == start else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let distance = motion.advance(to: elapsed)
                if distance > 0 {
                    didRepeat = true
                    move(distance)
                }
            }
        }
        .help(label)
        .accessibilityLabel(label)
        .onDisappear { pressedAt = nil }
    }

    private func move(_ distance: CGFloat) {
        FloatingLyricsWindowController.shared.nudgePosition(dx: dx * distance, dy: dy * distance)
    }

    private struct TrackingStyle: ButtonStyle {
        @Binding var pressedAt: TimeInterval?

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .opacity(configuration.isPressed ? 0.6 : 1)
                .onChange(of: configuration.isPressed) { _, pressed in
                    pressedAt = pressed ? ProcessInfo.processInfo.systemUptime : nil
                }
        }
    }
}

struct PositionNudgeMotion {
    private static let knots: [(time: TimeInterval, speed: Double)] = [
        (0.4, 12), (1, 24), (2, 60), (3, 100), (5, 150)
    ]
    private var lastTime = 0.4
    private var remainder = 0.0
    private var started = false

    static func speed(at time: TimeInterval) -> Double {
        guard time >= knots[0].time else { return 0 }
        for (a, b) in zip(knots, knots.dropFirst()) where time < b.time {
            let fraction = (time - a.time) / (b.time - a.time)
            return a.speed + (b.speed - a.speed) * fraction
        }
        return knots.last!.speed
    }

    mutating func advance(to time: TimeInterval) -> CGFloat {
        guard time >= lastTime else { return 0 }
        // Integrate velocity using elapsed time, limiting catch-up after a stalled UI frame.
        let start = max(lastTime, time - 0.05)
        remainder += (Self.speed(at: start) + Self.speed(at: time)) * (time - start) / 2
        lastTime = time
        let whole = remainder.rounded(.down)
        remainder -= whole
        let first = started ? 0.0 : 1.0
        started = true
        return CGFloat(whole + first)
    }
}


// Original Bézier contours from 图标1228-4.svg.
struct FlowflowQuotes: Shape {
    private static let outline: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x:749.18,y:159.54))
        path.addCurve(to: CGPoint(x:753.82,y:173.2), control1: CGPoint(x:759.12,y:159.54), control2: CGPoint(x:762.43,y:167.05))
        path.addCurve(to: CGPoint(x:641.2,y:339.84), control1: CGPoint(x:690.22,y:216.22), control2: CGPoint(x:642.52,y:285.89))
        path.addCurve(to: CGPoint(x:710.1,y:326.86), control1: CGPoint(x:663.72,y:330.96), control2: CGPoint(x:687.57,y:326.18))
        path.addCurve(to: CGPoint(x:862.47,y:472.34), control1: CGPoint(x:796.88,y:327.55), control2: CGPoint(x:862.47,y:386.28))
        path.addCurve(to: CGPoint(x:696.19,y:626.69), control1: CGPoint(x:862.47,y:565.9), control2: CGPoint(x:789.59,y:626.69))
        path.addCurve(to: CGPoint(x:509.37,y:425.21), control1: CGPoint(x:587.54,y:626.69), control2: CGPoint(x:509.37,y:545.41))
        path.addCurve(to: CGPoint(x:749.18,y:159.54), control1: CGPoint(x:509.37,y:289.3), control2: CGPoint(x:625.3,y:169.1))
        path.closeSubpath()
        path.move(to: CGPoint(x:396.08,y:393.11))
        path.addCurve(to: CGPoint(x:400.72,y:406.77), control1: CGPoint(x:406.02,y:393.11), control2: CGPoint(x:409.33,y:400.63))
        path.addCurve(to: CGPoint(x:288.1,y:573.42), control1: CGPoint(x:337.12,y:449.8), control2: CGPoint(x:289.42,y:519.46))
        path.addCurve(to: CGPoint(x:357.0,y:560.44), control1: CGPoint(x:310.62,y:564.54), control2: CGPoint(x:334.47,y:559.76))
        path.addCurve(to: CGPoint(x:509.37,y:705.91), control1: CGPoint(x:443.78,y:561.12), control2: CGPoint(x:509.37,y:619.86))
        path.addCurve(to: CGPoint(x:343.08,y:860.26), control1: CGPoint(x:509.37,y:799.48), control2: CGPoint(x:436.49,y:860.26))
        path.addCurve(to: CGPoint(x:156.27,y:658.79), control1: CGPoint(x:234.44,y:860.26), control2: CGPoint(x:156.27,y:778.99))
        path.addCurve(to: CGPoint(x:396.08,y:393.11), control1: CGPoint(x:156.27,y:522.88), control2: CGPoint(x:272.2,y:402.67))
        path.closeSubpath()
        return path
    }()

    func path(in rect: CGRect) -> Path {
        let bounds = Self.outline.boundingBoxOfPath
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        return Path(Self.outline).applying(transform)
    }
}
