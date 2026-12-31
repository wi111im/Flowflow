import SwiftUI
import AppKit

func playbackControlSymbolWeight(_ symbol: String) -> Font.Weight {
    symbol == "plus" || symbol == "minus" ? .bold : .semibold
}

struct DesktopFloatingLyricsWindow: View {
    @Environment(DesktopAppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.panelMotion) private var motion
    @Environment(\.panelContentVisible) private var contentVisible
    @Environment(\.playerLyricColor) private var playerLyricColor
    @State private var screenOrder: LyricScreenOrder?
    @AppStorage("floatingLyrics.beatFlash") private var beatFlash = false
    @AppStorage("floatingLyrics.beatBrightness") private var beatBrightness = 0.5
    @AppStorage("floatingLyrics.hoverControls") private var hoverControls = true
    @State private var hovering = false
    @AppStorage("floatingLyrics.readabilityStrength") private var readabilityStrength = 0.5
    @AppStorage("floatingLyrics.projectionStrength") private var projectionStrength = 0.45
    @AppStorage("floatingLyrics.blackOutline") private var blackOutline = false
    @AppStorage("floatingLyrics.characterFloat") private var characterFloat = true
    @AppStorage("animation.targetFPS") private var targetFPS = AnimationFrameRate.defaultValue
    @AppStorage("floatingLyrics.floatAmplitude") private var floatAmplitude = 6.0
    @AppStorage("floatingLyrics.artworkColorEnabled") private var artworkColorEnabled = true
    @AppStorage("floatingLyrics.customColorEnabled") private var customColorEnabled = false
    @AppStorage("floatingLyrics.colorRed") private var colorRed = 1.0
    @AppStorage("floatingLyrics.colorGreen") private var colorGreen = 1.0
    @AppStorage("floatingLyrics.colorBlue") private var colorBlue = 1.0
    var screenMotion: ScreenCharacterMotion? = nil
    var menuPreview = false
    let previewHeight: CGFloat
    let lyricsOnly: Bool
    init(screenMotion: ScreenCharacterMotion? = nil, menuPreview: Bool = false, previewHeight: CGFloat = 145, lyricsOnly: Bool = false) {
        self.lyricsOnly = lyricsOnly
        self.previewHeight = previewHeight
        self.screenMotion = screenMotion
        self.menuPreview = menuPreview
    }
    @State private var preparedRows = PreparedLyricRows()
    @State private var dotsVisible = false
    @State private var dotsFadingOut = false
    @State private var playbackProgress: TimeInterval = 0
    @State private var floatMotion = false
    @State private var floatClockRunning = false
    @State private var panelWidth: CGFloat = 0
    private var layoutWidth: CGFloat {
        let inset = menuPreview ? CGFloat(26) : glowSafeInset(length: panelWidth, minimum: 14, fraction: 0.18)
        return max(0, panelWidth - 2 * inset)
    }

    private var alignmentDelta: CGFloat {
        guard !reduceMotion, let origin = preferences.alignmentOrigin else { return 0 }
        return origin.fraction - preferences.textAlignment.fraction
    }

    private var usesScreenMotion: Bool { screenMotion?.active == true }
    private var movementProgress: Double {
        usesScreenMotion ? (screenMotion?.progress ?? 1) : preferences.alignmentProgress
    }

    private var currentIndex: Int? {
        let timeline = model.lyrics.timeline
        return timeline.index(for: timeline.position(at: playbackProgress).highlightedLyricID)
    }

    private var currentLine: LyricLine? {
        model.lyrics.heldLine ?? currentIndex.map { model.lyrics.lyrics[$0] }
    }

    private var showsSongInformation: Bool {
        guard !lyricsOnly, model.player.currentSong != nil else { return false }
        if model.lyrics.isPureMusic || model.lyrics.hasNoLyrics { return true }
        return model.lyrics.onlyInstrumentalLines
    }

    private var showsInstrumentalDots: Bool {
        if model.lyrics.heldLine != nil { return false }
        if model.lyrics.isPureMusic { return true }
        guard let line = currentLine else { return true }
        return LyricGapPolicy.showsDots(for: line, index: currentIndex, in: model.lyrics.lyrics, at: playbackProgress)
    }

    private var fontScale: CGFloat {
        CGFloat(model.settings.floatingLyrics.fontScale)
    }

    // Size the menu preview for the actual lines instead of clipping them to
    // a fixed-height box. A conservative width leaves room for font metrics.
    private var preferences: FloatingLyricsPreferences {
        model.settings.floatingLyrics
    }

    private var frameAlignment: Alignment {
        preferences.textAlignment.frameAlignment
    }

    private var sourceTextColor: Color {
        model.lyricColor(artworkEnabled: artworkColorEnabled, customEnabled: customColorEnabled,
                         customColor: Color(red: colorRed, green: colorGreen, blue: colorBlue))
    }

    private var sourceRGB: (Double, Double, Double) {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)!
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance { resolved = NSColor(sourceTextColor).usingColorSpace(.sRGB) }
        guard let resolved else { return colorScheme == .dark ? (1, 1, 1) : (0, 0, 0) }
        return (resolved.redComponent, resolved.greenComponent, resolved.blueComponent)
    }
    private var primaryTextColor: Color {
        playerLyricColor ?? ArtworkLyricColor.adaptiveTextColor(sourceTextColor, dark: colorScheme == .dark)
    }
    private var lyricGlowColor: Color {
        let rgb = ArtworkLyricColor.makeVisible(sourceRGB)
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private var textShadowColor: Color {
        switch preferences.textEffect {
        case .none:
            .clear
        case .shadow:
            .black.opacity(0.62)
        case .glow:
            model.resourceSaving ? .clear : lyricGlowColor.opacity(min(1, 0.48 * preferences.glowIntensity))
        }
    }

    private var isPresenting: Bool {
        menuPreview ? contentVisible : FloatingLyricsWindowController.shared.isShowingLyrics
    }

    private var animatesLineChanges: Bool {
        !reduceMotion && !model.resourceSaving && screenMotion?.visibilityTransition != true
    }

    private var usesGlow: Bool {
        !model.resourceSaving && preferences.textEffect == .glow
    }

    private var textShadowRadius: CGFloat {
        switch preferences.textEffect {
        case .none: 0
        case .shadow: 3
        case .glow: usesGlow ? CGFloat(preferences.glowRadius) : 0
        }
    }

    // A tighter inner halo keeps brighter glow visible without blurring the glyphs.
    private var glowCoreColor: Color {
        usesGlow
            ? lyricGlowColor.opacity(min(1, 0.30 * preferences.glowIntensity))
            : .clear
    }

    private var textShadowOffset: CGFloat {
        preferences.textEffect == .shadow ? 1 : 0
    }

    private var projectionColor: Color {
        Color(nsColor: NSColor(primaryTextColor).blended(withFraction: 0.82, of: .black) ?? .black)
    }
    private var projectionOpacity: Double { model.resourceSaving ? 0 : min(1, max(0, projectionStrength)) }

    var body: some View {
        Group {
            if menuPreview {
                ZStack(alignment: .top) {
                    let dots = showsInstrumentalDots && !showsSongInformation
                    // Held and single-line lyrics use the same anchor as the normal playback rows.
                    if let currentLine, !showsSongInformation {
                        positionedMenuRows {
                            lyricRows(backgroundOnly: false)
                        }
                        .coordinateSpace(name: "menuPlayback")
                        .animation(lyricMovement, value: currentLine.id)
                        .opacity(dotsVisible ? 0 : 1)
                        .allowsHitTesting(!dots)
                    } else if let line = songInformationLine {
                        positionedMenuRows {
                            StableLyricRowsLayout(activeIDs: [line.id], spacing: 0) {
                                lyricRow(line: line, isFocused: true, forceTranslation: true, menuSize: 26)
                                    .layoutValue(key: LyricRowIDKey.self, value: line.id)
                                    .layoutValue(key: LyricRowFocusKey.self, value: true)
                            }
                        }
                        .transition(lyricsSwapTransition)
                    }
                    if dots || dotsVisible || currentLine != nil {
                        waitingDotsView
                            .modifier(BeatBrightness(playing: model.player.isPlaying, resourceSaving: model.resourceSaving))
                            .frame(width: MenuLyricLayout.textWidth, height: 32, alignment: frameAlignment)
                            .padding(.top, MenuLyricLayout.topInset)
                            .opacity(dotsVisible ? 1 : 0)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: 360, height: previewHeight, alignment: .top)
                .onChange(of: showsInstrumentalDots && !showsSongInformation, initial: true) { old, value in
                    let animate = !reduceMotion && old != value
                    dotsFadingOut = animate && !value
                    withAnimation(animate ? .easeInOut(duration: 0.46) : nil) {
                        dotsVisible = value
                    } completion: {
                        if !value { dotsFadingOut = false }
                    }
                }
            } else if isPresenting || screenMotion?.active == true {
                floatingBody
                    .modifier(LyricVisibility(progress: screenMotion?.visibilityTransition == true
                        ? (screenMotion?.progress ?? 1) : 1))
            }
        }
        .background {
            if isPresenting && screenMotion?.visibilityTransition != true {
                LyricLayoutClock(playbackProgress: $playbackProgress)
            }
        }
        .onChange(of: model.player.currentSong?.id) { _, _ in
            if menuPreview { playbackProgress = model.player.estimatedProgress() }
        }
        .onChange(of: isPresenting, initial: true) { _, visible in
            if !visible { hovering = false }
            else if !menuPreview { playbackProgress = model.player.estimatedProgress() }
        }
        .task(id: preparationKey) {
            guard menuPreview, let index = currentIndex else { return }
            let lines = model.lyrics.lyrics
            for line in lines.dropFirst(index + 1).prefix(4) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                _ = prepare(line, preserveShared: !preferences.showsNextLine && animatesLineChanges)
                if preferences.showsTranslation, let translation = line.translation {
                    _ = preparedTranslation(translation, time: line.time)
                }
            }
        }
        .task(id: model.player.isPlaying) {
            if model.player.isPlaying {
                floatClockRunning = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7)) { floatMotion = true }
            } else {
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7)) { floatMotion = false }
                try? await Task.sleep(for: .seconds(0.7))
                guard !Task.isCancelled else { return }
                floatClockRunning = false
            }
        }
    }

    private func positionedMenuRows<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: MenuLyricLayout.textWidth)
            .padding(.top, previewHeight < 90 ? 4 : MenuLyricLayout.topInset)
            .frame(height: previewHeight, alignment: .top)
    }

    private var floatingBody: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(.rect)
                .accessibilityHidden(true)

            lyricsContent
                .opacity(hoverControls && hovering ? 0 : 1)
                .allowsHitTesting(false)

            if screenMotion?.active != true {
                DesktopFloatingLyricsInteraction()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if hoverControls {
                    GeometryReader { geometry in
                        HStack(spacing: 16) {
                            hoverActionButton("minus", label: "歌词延后 0.1 秒") { model.player.adjustOffset(by: -0.1) }
                            hoverPlaybackButton("backward.end.fill", label: "上一首", command: 5)
                            hoverPlaybackButton(model.playbackControlIsPlaying ? "pause.fill" : "play.fill", label: model.playbackControlIsPlaying ? "暂停" : "播放", command: 2)
                            hoverPlaybackButton("forward.end.fill", label: "下一首", command: 4)
                            hoverActionButton("plus", label: "歌词提前 0.1 秒") { model.player.adjustOffset(by: 0.1) }
                        }
                        .buttonStyle(.plain)
                        .background { softDarkBackdrop.opacity(hovering ? 1 : 0) }
                        .frame(maxWidth: .infinity, alignment: frameAlignment)
                        .padding(.horizontal, glowSafeInset(length: geometry.size.width, minimum: 14, fraction: 0.18))
                        .padding(.top, glowSafeInset(length: geometry.size.height, minimum: 32, fraction: 0.22))
                        .padding(.bottom, glowSafeInset(length: geometry.size.height, minimum: 18, fraction: 0.22))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: hoverControls && hovering)
        .frame(minWidth: 300, minHeight: 112)
        .contentShape(.rect)
        .task(id: "\(currentLine?.text ?? "")|\(currentLine?.translation ?? "")|\(preferences.fontFamily)|\(fontScale)|\(preferences.showsTranslation)|\(preferences.showsNextLine)|\(model.player.currentSong?.id ?? "")|\(showsSongInformation)|\(showsInstrumentalDots)") {
            let font = NSFont(name: preferences.fontFamily, size: 26 * fontScale)
                ?? NSFont.systemFont(ofSize: 26 * fontScale, weight: .bold)
            var strings = visibleLyricRows.map { $0.line.text }
            if showsSongInformation, let song = model.player.currentSong { strings += [song.name, song.artist] }
            if preferences.showsTranslation, let translation = currentLine?.translation { strings.append(translation) }
            let widest = strings.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            // Reserve space for the glow and font-metric differences across scripts.
            let margin = max(64, CGFloat(FloatingLyricsPreferences.glowRadiusRange.upperBound) * max(1, fontScale) * 5 + 16)
            FloatingLyricsWindowController.shared.ensureLyricsWidth(widest * 1.15 + margin, alignment: preferences.textAlignment)
            if showsInstrumentalDots && !showsSongInformation {
                FloatingLyricsWindowController.shared.cancelScheduledPresetReposition()
            } else {
                FloatingLyricsWindowController.shared.schedulePresetReposition()
            }
        }
        .task(id: "\(artworkColorEnabled)|\(model.player.currentSong?.id ?? "")") {
            // Keep the last successful color while the next cover loads.
            guard artworkColorEnabled, let song = model.player.currentSong,
                  !SongColorOverride.isGoldenHour(song) else { return }
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
                guard !Task.isCancelled else { return }
                if let rgb = await ArtworkLyricColor.load(for: song) {
                    guard !Task.isCancelled, artworkColorEnabled, model.player.currentSong?.id == song.id else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
                        model.artworkColor = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
                    }
                    return
                }
            }
        }
        .background {
            if screenMotion?.active != true && isPresenting {
                DesktopFloatingLyricsWindowConfiguration(hovering: $hovering, controlsEnabled: hoverControls)
                    .allowsHitTesting(false)
            }
        }
    }

    private func hoverPlaybackButton(_ symbol: String, label: String, command: Int) -> some View {
        hoverActionButton(symbol, label: label) { model.sendPlaybackCommand(command) }
    }

    private func hoverActionButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        HoverPlaybackButton(symbol: symbol, label: label, color: primaryTextColor, glowColor: lyricGlowColor,
            opacity: preferences.textOpacity, controlsVisible: hovering, glowIntensity: usesGlow ? preferences.glowIntensity : 0,
            glowRadius: CGFloat(preferences.glowRadius) * fontScale, fontScale: fontScale,
            projectionColor: projectionColor, projectionOpacity: projectionOpacity,
            shadowOpacity: preferences.textEffect == .shadow ? 0.62 : readabilityShadow,
            reduceMotion: reduceMotion, action: action)
    }

    private var lyricsContent: some View {
        GeometryReader { geometry in
            let font = NSFont(name: preferences.fontFamily, size: 26 * fontScale)
                ?? NSFont.systemFont(ofSize: 26 * fontScale, weight: .bold)
            let strings = visibleLyricRows.map { $0.line.text }
                + (preferences.showsTranslation ? [currentLine?.translation].compactMap { $0 } : [])
                + (showsSongInformation ? [model.player.currentSong?.name, model.player.currentSong?.artist].compactMap { $0 } : [])
            let textWidth = (strings.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) * 1.15
            let horizontalInset = menuPreview ? CGFloat(26) : glowSafeInset(length: geometry.size.width, minimum: 14, fraction: 0.18)
            let contentWidth = showsInstrumentalDots && !showsSongInformation
                ? max(WaitingDotsLayout.width(diameter: max(12, 18 * fontScale)), textWidth) : max(1, textWidth)
            let size = geometry.size
            let width = min(contentWidth, DesktopFloatingLyricsWindowMetrics.availableTextWidth(windowWidth: size.width, inset: horizontalInset))
            let left = horizontalInset + (size.width - 2 * horizontalInset - width) * preferences.textAlignment.fraction
            let order = screenMotion?.visibilityTransition == true
                ? LyricScreenOrder(screenCenter: screenMotion?.screenCenter ?? size.width / 2, left: left,
                                   width: width, alignment: preferences.textAlignment.fraction)
                : nil
            ZStack {
                if !menuPreview {
                    placedLyrics(lyricShadows(alignment: preferences.textAlignment), width: width, inset: horizontalInset,
                                 height: size.height, alignment: frameAlignment)
                }
                placedLyrics(lyricForeground, width: width, inset: horizontalInset, height: size.height, alignment: frameAlignment)
            }
            .environment(\.lyricScreenOrder, order)
            .onChange(of: order, initial: true) { _, value in screenOrder = value }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
        .animation(reduceMotion || menuPreview ? nil : .easeInOut(duration: 0.5), value: primaryTextColor)
        .animation(lyricMovement, value: currentLine?.id)
        .animation(animatesLineChanges ? .easeInOut(duration: 0.46) : nil, value: showsInstrumentalDots)
        .animation(animatesLineChanges ? .easeInOut(duration: 0.34) : nil, value: showsSongInformation)
    }

    private func placedLyrics<Content: View>(_ content: Content, width: CGFloat, inset: CGFloat, height: CGFloat,
                                             alignment: Alignment) -> some View {
        content
            .frame(width: width)
            .padding(.horizontal, inset)
            .padding(.vertical, menuPreview ? 8 : glowSafeInset(length: height, minimum: 25, fraction: 0.22))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    private var songInformationLine: LyricLine? {
        guard showsSongInformation, let song = model.player.currentSong else { return nil }
        return LyricLine(time: 0, text: song.name,
                         translation: song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : song.artist)
    }

    private func lyricShadows(alignment: FloatingLyricsTextAlignment) -> some View {
        ZStack {
            if let line = songInformationLine {
                lyricRow(line: line, isFocused: true, forceTranslation: true, backgroundOnly: true, alignment: alignment)
                    .transition(lyricsSwapTransition)
            } else if showsInstrumentalDots {
                let diameter = max(12, 18 * fontScale)
                Color.clear.frame(width: WaitingDotsLayout.width(diameter: diameter), height: diameter + 8)
                    .background { if !usesScreenMotion && alignmentDelta == 0 { softDarkBackdrop } }
                    .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
                    .transition(dotsTransition)
            } else {
                ZStack {
                    lyricRows(backgroundOnly: true, alignment: alignment)
                    if projectionOpacity > 0 {
                        lyricRows(backgroundOnly: false, projectionOnly: true, alignment: alignment)
                    }
                }
                .transition(lyricsSwapTransition)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var lyricForeground: some View {
        ZStack {
            // Empty, loading, unavailable and instrumental states share the dots.
            // Connection/error details remain in settings and the menu, never the overlay.
            if let line = songInformationLine {
                ZStack {
                    if !menuPreview && usesGlow && preferences.glowIntensity > 0 {
                        lyricRow(line: line, isFocused: true, forceTranslation: true, glowOnly: true)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    lyricRow(line: line, isFocused: true, forceTranslation: true)
                }
                    .transition(lyricsSwapTransition)
            } else if showsInstrumentalDots {
                waitingDotsView
                    .modifier(BeatBrightness(playing: model.player.isPlaying, resourceSaving: model.resourceSaving))
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
                    .transition(dotsTransition)
            } else {
                ZStack {
                    if !menuPreview && usesGlow && preferences.glowIntensity > 0 {
                        lyricRows(backgroundOnly: false, glowOnly: true)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    lyricRows(backgroundOnly: false)
                }
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .transition(lyricsSwapTransition)
            }
        }
    }

    private var lyricMovement: Animation? {
        guard animatesLineChanges else { return nil }
        return preferences.showsNextLine ? .timingCurve(0.65, 0, 0.34, 1.22, duration: 0.48) : .easeOut(duration: 0.20)
    }

    private var allowsWrappedLyrics: Bool { menuPreview && previewHeight >= 90 }
    private var wrapAnimation: Animation? {
        animatesLineChanges ? .easeInOut(duration: 0.26) : nil
    }

    private var wrapTransition: AnyTransition {
        guard animatesLineChanges else { return .identity }
        return .modifier(active: LyricWrapFade(visibility: 0), identity: LyricWrapFade(visibility: 1))
    }

    private var menuPlaybackRows: [FloatingLyricRow] {
        guard model.lyrics.heldLine == nil, let index = currentIndex else {
            return visibleLyricRows
        }
        let count = preferences.showsNextLine ? 12 : 1
        let start = index
        let end = min(model.lyrics.lyrics.count, index + count)
        return (start..<end).map { position in
            FloatingLyricRow(line: model.lyrics.lyrics[position], isFocused: position == index, distance: position - index)
        }
    }

    private func lyricRows(backgroundOnly: Bool, glowOnly: Bool = false, projectionOnly: Bool = false,
                           alignment: FloatingLyricsTextAlignment? = nil) -> some View {
        let alignment = alignment ?? preferences.textAlignment
        let rows = menuPreview ? menuPlaybackRows : visibleLyricRows
        let spacing = CGFloat(preferences.lineSpacing) + (menuPreview ? MenuLyricLayout.topInset : 0)
        let rowIDs = rows.map(\.id)
        return StableLyricRowsLayout(activeIDs: rowIDs, spacing: spacing) {
            ForEach(rows) { row in
                lyricRow(line: row.line, isFocused: row.isFocused, backgroundOnly: backgroundOnly, glowOnly: glowOnly,
                         projectionOnly: projectionOnly, alignment: alignment,
                         menuSize: menuPreview ? MenuLyricLayout.size(distance: row.distance) : nil)
                    .modifier(MenuPlaybackEffects(enabled: menuPreview, height: previewHeight,
                                                  active: row.isFocused, playing: model.player.isPlaying,
                                                  distance: row.distance,
                                                  dots: showsInstrumentalDots))
                    .layoutValue(key: LyricRowIDKey.self, value: row.id)
                    .layoutValue(key: LyricRowFocusKey.self, value: row.isFocused)
                    .transition(!preferences.showsNextLine && animatesLineChanges && prepare(row.line, preserveShared: true).hasShared
                                ? .asymmetric(insertion: .identity, removal: .opacity) : lyricRowTransition)
                    .zIndex(row.isFocused ? 1 : 0)
            }
        }
        .animation(wrapAnimation, value: allowsWrappedLyrics)
        .animation(animatesLineChanges ? .easeInOut(duration: 0.42) : nil, value: rowIDs)
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
    }

    private func glowSafeInset(length: CGFloat, minimum: CGFloat, fraction: CGFloat) -> CGFloat {
        guard preferences.textEffect == .glow else { return minimum }
        // Reserve a stable maximum glow margin so changing its radius cannot
        // move the lyrics or alter their window width.
        let radius = CGFloat(FloatingLyricsPreferences.glowRadiusRange.upperBound) * max(1, fontScale)
        return max(minimum, min(radius * 2.5 + 4, max(minimum, length * fraction)))
    }

    private var dotsTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .opacity
    }

    private var lyricsSwapTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .opacity
    }

    private var visibleLyricRows: [FloatingLyricRow] {
        if let held = model.lyrics.heldLine { return [FloatingLyricRow(line: held, isFocused: true)] }
        guard let index = currentIndex else { return [] }
        var rows = [FloatingLyricRow(line: model.lyrics.lyrics[index], isFocused: true)]
        if preferences.showsNextLine, model.lyrics.lyrics.indices.contains(index + 1) {
            let next = model.lyrics.lyrics[index + 1]
            if next.text != "..." && !LyricsQuality.isInstrumentalText(next.text) {
                rows.append(FloatingLyricRow(line: next, isFocused: false))
            }
        }
        return rows
    }

    private var lyricRowTransition: AnyTransition {
        guard animatesLineChanges else { return .identity }
        guard preferences.showsNextLine else { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 18).combined(with: .opacity),
            removal: .offset(y: -56 * fontScale).combined(with: .opacity)
                .animation(.easeOut(duration: 0.20))
        )
    }

    private var safeReadability: Double { min(1, max(0, readabilityStrength)) }
    private var readabilityShadow: Double { max(0, safeReadability - 0.5) * 0.6 }
    private var readabilityOutline: Double { 0.08 + max(0, safeReadability - 0.5) * 0.24 }

    private var softDarkBackdrop: some View {
        let spread = max(8, CGFloat(preferences.glowRadius) * fontScale)
        let fade = max(8, spread * 1.5)
        let textColor = NSColor(primaryTextColor).usingColorSpace(.deviceRGB)
        let isBrightGreen = textColor.map {
            $0.hueComponent >= 0.22 && $0.hueComponent <= 0.48
                && $0.saturationComponent >= 0.35 && $0.brightnessComponent >= 0.65
        } ?? false
        let isWhite = textColor.map { $0.saturationComponent < 0.12 && $0.brightnessComponent > 0.85 } ?? false
        let backdropColor: NSColor = if isBrightGreen, let textColor {
            NSColor(calibratedHue: textColor.hueComponent, saturation: 0.75, brightness: 0.12, alpha: 1)
        } else if isWhite {
            .black
        } else {
            NSColor(primaryTextColor).blended(withFraction: 0.78, of: .black) ?? .black
        }
        return Capsule()
            .fill(Color(nsColor: backdropColor)
                .opacity(safeReadability * (isBrightGreen || isWhite ? 0.90 : 0.60)))
            .padding(.horizontal, -spread)
            .padding(fade * 2)
            .blur(radius: fade)
            .padding(-fade * 2)
            .background {
                LyricSystemBlur()
                    .padding(.horizontal, -spread * 2)
                    .padding(.vertical, -max(12, spread))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func lyricRow(line: LyricLine, isFocused: Bool, forceTranslation: Bool = false, backgroundOnly: Bool = false,
                          glowOnly: Bool = false, projectionOnly: Bool = false,
                          alignment: FloatingLyricsTextAlignment? = nil, menuSize: CGFloat? = nil) -> some View {
        // Build attributed text once per row update, outside the display clock.
        let preserveShared = isFocused && !preferences.showsNextLine && animatesLineChanges
        let prepared = prepare(line, preserveShared: preserveShared)
        let preparedText = prepared.text
        let lineLimit = allowsWrappedLyrics && isFocused ? 2 : 1
        let useBeat = !model.resourceSaving && beatFlash && !reduceMotion && isFocused && model.player.isPlaying && !backgroundOnly && !projectionOnly && !glowOnly
        let beatActive = useBeat && BeatFlash.shared.hasPulse
        let floats = floatClockRunning && !model.resourceSaving && characterFloat && !reduceMotion && (menuSize ?? 26) >= 17
        // Keep the same time source until the last visible frame of an external exit.
        let animates = (isPresenting || usesScreenMotion) && motion?.stopped != true
            && (floats || (model.player.isPlaying && isFocused && prepared.timed) || beatActive)
        let scale: CGFloat = menuSize.map { $0 / 26 } ?? (isFocused ? 1 : 17.0 / 26.0)
        let alignment = alignment ?? preferences.textAlignment
        let anchor = UnitPoint(x: alignment == .leading ? 0 : alignment == .trailing ? 1 : 0.5, y: 0)
        return VStack(alignment: .leading, spacing: preferences.lineSpacing) {
            if preferences.showsNextLine && !forceTranslation {
                translationRow(line: line, isFocused: isFocused, forceTranslation: forceTranslation, animates: animates,
                               backgroundOnly: backgroundOnly, glowOnly: glowOnly, projectionOnly: projectionOnly, alignment: alignment)
                    .opacity(projectionOnly ? 0 : 1)
            }
            ScaledLyricLayout(scale: scale) {
            TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS, saving: model.resourceSaving),
                                    paused: !animates || backgroundOnly || (projectionOnly && !isFocused))) { context in
                preparedText
                    // Shape and wrap once at the final size; animate its transform.
                    .font(LyricsFontFamily.font(preferences.fontFamily, size: 26 * fontScale,
                                               weight: preferences.fontWeight.swiftUIWeight))
                    .foregroundStyle(primaryTextColor.opacity(preferences.textOpacity))
                    .textRenderer(FloatingCharacterRenderer(
                        time: model.lyrics.heldLine?.id == line.id ? model.lyrics.heldTime : model.player.estimatedProgress(),
                        amplitude: !model.resourceSaving && characterFloat && !reduceMotion && floatMotion ? CGFloat(min(6, max(0, floatAmplitude))) * fontScale : 0,
                        motionTime: (motion?.time(context.date) ?? context.date).timeIntervalSinceReferenceDate,
                        screenProgress: movementProgress,
                        screenOrder: screenMotion?.visibilityTransition == true ? screenOrder : nil,
                        screenOffset: usesScreenMotion ? (screenMotion?.offset ?? .zero) : .zero,
                        screenAnimating: usesScreenMotion || alignmentDelta != 0,
                        alignmentDelta: usesScreenMotion ? 0 : alignmentDelta,
                        layoutWidth: menuPreview ? MenuLyricLayout.textWidth : layoutWidth,
                        rowScale: scale,
                        entering: !usesScreenMotion || screenMotion?.entering == true,
                        rightFirst: usesScreenMotion ? screenMotion?.rightFirst == true : alignmentDelta < 0,
                        centerFirst: usesScreenMotion && screenMotion?.centerFirst == true,
                        glowColor: lyricGlowColor,
                        glowRadius: CGFloat(preferences.glowRadius) * fontScale,
                        glowIntensity: usesGlow ? preferences.glowIntensity : 0,
                        dimCompletedLyrics: preferences.dimCompletedLyrics,
                        outlineWidth: blackOutline ? max(0.5, 0.7 * fontScale) : 0,
                        outlineOpacity: readabilityOutline,
                        readabilityShadow: readabilityShadow,
                        projectionColor: projectionColor, projectionOpacity: projectionOpacity,
                        projectionOnly: projectionOnly,
                        glowOnly: glowOnly,
                        drawsGlow: glowOnly,
                        drawingPadding: 0,
                        focus: isFocused ? 1 : 0,
                        beatStrength: beatActive ? BeatFlash.shared.strength(at: context.date) * beatBrightness * 2 : 0))
                    .animation(reduceMotion || screenMotion?.active == true ? nil : .easeInOut(duration: 0.7), value: floatMotion)
                    .animation(reduceMotion || screenMotion?.active == true ? nil : .easeInOut(duration: 0.7), value: characterFloat)
                    .lineLimit(lineLimit)
                    .truncationMode(.tail)
                    // Keep long lines within the available row instead of letting
                    // their intrinsic width escape the selected alignment edge.
                    .minimumScaleFactor(menuPreview ? 1 : 0.000001)
                    .fixedSize(horizontal: false, vertical: menuPreview)
                    .multilineTextAlignment(alignment.textAlignment)
                    .shadow(color: menuPreview && isFocused && usesGlow ? textShadowColor : .clear,
                            radius: CGFloat(preferences.glowRadius) * fontScale)
                    .shadow(color: menuPreview && isFocused && usesGlow ? glowCoreColor : .clear,
                            radius: CGFloat(preferences.glowRadius) * fontScale * 0.28)
                    .shadow(color: !glowOnly && !projectionOnly && preferences.textEffect == .shadow ? textShadowColor : .clear,
                            radius: textShadowRadius, y: textShadowOffset)
                    .opacity(backgroundOnly ? 0 : 1)
                    .background { if backgroundOnly && !usesScreenMotion && alignmentDelta == 0 { softDarkBackdrop } }
                    .background {
                        if !backgroundOnly && !glowOnly && !projectionOnly {
                            lyricsInkRegion(line.text, size: (isFocused ? 26 : 17) * fontScale,
                                            weight: preferences.fontWeight.swiftUIWeight, lines: 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
                    // Keep the outgoing glyph layout alive through the line break.
                    .id(lineLimit)
                    .transition(wrapTransition)
            }
            .animation(wrapAnimation, value: lineLimit)
            .scaleEffect(scale, anchor: anchor)
            .animation(animatesLineChanges ? .easeInOut(duration: 0.42) : nil, value: scale)

            }
            if !(preferences.showsNextLine && !forceTranslation) {
                translationRow(line: line, isFocused: isFocused, forceTranslation: forceTranslation, animates: animates,
                               backgroundOnly: backgroundOnly, glowOnly: glowOnly, projectionOnly: projectionOnly, alignment: alignment)
                    .opacity(projectionOnly ? 0 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
    }

    private var waitingDotsView: some View {
        let diameter = max(12, 18 * fontScale)
        let width = menuPreview ? MenuLyricLayout.textWidth : layoutWidth
        return FloatingLyricsWaitingDots(
            diameter: max(12, 18 * fontScale), color: primaryTextColor.opacity(preferences.textOpacity),
            outline: blackOutline, outlineOpacity: readabilityOutline, readabilityShadow: readabilityShadow,
            moving: (!menuPreview || dotsVisible || dotsFadingOut) && (isPresenting || usesScreenMotion)
                && model.player.isPlaying && !model.resourceSaving && !reduceMotion,
            interval: AnimationFrameRate.interval(targetFPS), screenMotion: menuPreview ? nil : screenMotion,
            alignmentOffset: alignmentDelta * max(0, width - WaitingDotsLayout.width(diameter: diameter)),
            alignmentProgress: preferences.alignmentProgress)
        .shadow(color: textShadowColor, radius: usesGlow ? CGFloat(preferences.glowRadius) * fontScale : textShadowRadius, y: textShadowOffset)
        .shadow(color: glowCoreColor, radius: CGFloat(preferences.glowRadius) * fontScale * 0.28)
    }

    @ViewBuilder
    private func translationRow(line: LyricLine, isFocused: Bool, forceTranslation: Bool, animates: Bool,
                                backgroundOnly: Bool, glowOnly: Bool, projectionOnly: Bool,
                                alignment: FloatingLyricsTextAlignment) -> some View {
            if isFocused, (preferences.showsTranslation || forceTranslation), let translation = line.translation,
               !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let preparedTranslation = self.preparedTranslation(translation, time: line.time)
                TimelineView(.animation(minimumInterval: AnimationFrameRate.interval(targetFPS, saving: model.resourceSaving), paused: !animates || backgroundOnly)) { context in
                preparedTranslation
                    .font(LyricsFontFamily.font(preferences.fontFamily, size: 14 * fontScale, weight: .medium))
                    .foregroundStyle(primaryTextColor.opacity(preferences.textOpacity * FloatingLyricsTone.unplayedOpacity))
                    .textRenderer(FloatingCharacterRenderer(time: model.lyrics.heldLine?.id == line.id ? model.lyrics.heldTime : model.player.estimatedProgress(),
                        amplitude: !model.resourceSaving && characterFloat && !reduceMotion && floatMotion ? CGFloat(min(6, max(0, floatAmplitude))) * fontScale : 0,
                        motionTime: (motion?.time(context.date) ?? context.date).timeIntervalSinceReferenceDate,
                        screenProgress: movementProgress,
                        screenOrder: screenMotion?.visibilityTransition == true ? screenOrder : nil,
                        screenOffset: usesScreenMotion ? (screenMotion?.offset ?? .zero) : .zero,
                        screenAnimating: usesScreenMotion || alignmentDelta != 0,
                        alignmentDelta: usesScreenMotion ? 0 : alignmentDelta,
                        layoutWidth: menuPreview ? MenuLyricLayout.textWidth : layoutWidth,
                        entering: !usesScreenMotion || screenMotion?.entering == true,
                        rightFirst: usesScreenMotion ? screenMotion?.rightFirst == true : alignmentDelta < 0,
                        centerFirst: usesScreenMotion && screenMotion?.centerFirst == true,
                        glowColor: lyricGlowColor, glowRadius: CGFloat(preferences.glowRadius) * fontScale,
                        glowIntensity: usesGlow ? preferences.glowIntensity : 0,
                        dimCompletedLyrics: false, outlineWidth: blackOutline ? max(0.5, 0.5 * fontScale) : 0,
                        outlineOpacity: readabilityOutline, readabilityShadow: readabilityShadow,
                        projectionColor: projectionColor, projectionOpacity: projectionOpacity,
                        projectionOnly: projectionOnly,
                        glowOnly: glowOnly, drawsGlow: glowOnly,
                        drawingPadding: 0))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Keep long lines within the available row instead of letting
                    // their intrinsic width escape the selected alignment edge.
                    .minimumScaleFactor(menuPreview ? 1 : 0.000001)
                    .fixedSize(horizontal: false, vertical: menuPreview)
                    .multilineTextAlignment(alignment.textAlignment)
                    .shadow(color: menuPreview && isFocused && usesGlow ? textShadowColor : .clear,
                            radius: CGFloat(preferences.glowRadius) * fontScale)
                    .shadow(color: menuPreview && isFocused && usesGlow ? glowCoreColor : .clear,
                            radius: CGFloat(preferences.glowRadius) * fontScale * 0.28)
                    .shadow(color: !glowOnly && !projectionOnly && preferences.textEffect == .shadow ? textShadowColor : .clear,
                            radius: textShadowRadius, y: textShadowOffset)
                    .opacity(backgroundOnly ? 0 : 1)
                    .background { if backgroundOnly && !usesScreenMotion && alignmentDelta == 0 { softDarkBackdrop } }
                    .background {
                        if !backgroundOnly && !glowOnly && !projectionOnly {
                            lyricsInkRegion(translation, size: 14 * fontScale, weight: .medium, lines: 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
                    .transition(.opacity.animation(.easeIn(duration: 0.12).delay(0.03)))
                }
            } else if isFocused && !forceTranslation && preferences.showsTranslation && model.lyrics.hasTranslations {
                // Keep the same row height when only some lines have translations.
                Text("字")
                    .font(LyricsFontFamily.font(preferences.fontFamily, size: 14 * fontScale, weight: .medium))
                    .lineLimit(1)
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
                    .overlay(alignment: alignment.frameAlignment) {
                        if !backgroundOnly && !glowOnly && !projectionOnly {
                            DesktopFloatingLyricsLayoutAnchor().frame(width: 1)
                        }
                    }
                    .accessibilityHidden(true)
            }
    }

    private struct PreparationKey: Equatable {
        let current: String?
        let lines: [LyricLine]
        let songDuration: Double?
        let estimate: Bool
        let japanese: Bool
        let shared: Bool
        let translation: Bool
    }

    private var preparationKey: PreparationKey {
        PreparationKey(current: currentLine?.id, lines: model.lyrics.lyrics,
                       songDuration: model.player.currentSong?.duration,
                       estimate: preferences.estimateWordTiming, japanese: model.lyrics.hasJapaneseText,
                       shared: !preferences.showsNextLine && animatesLineChanges, translation: preferences.showsTranslation)
    }

    private final class PreparedLyricRows {
        struct Key: Hashable {
            let line: LyricLine
            let shared: Bool
            let estimate: Bool
            let japanese: Bool
            let duration: Double?
            let next: Double?
            let previous: LyricLine?
            let previousEnd: Double?
        }
        var rows: [Key: (text: Text, timed: Bool, hasShared: Bool)] = [:]
        var translations: [String: Text] = [:]
    }

    private func prepare(_ line: LyricLine, preserveShared: Bool) -> (text: Text, timed: Bool, hasShared: Bool) {
        let lines = model.lyrics.lyrics
        let index = model.lyrics.timeline.index(for: line.id)
        let next = index.flatMap { lines.dropFirst($0 + 1).first { $0.time > line.time }?.time }
        let previous = index.flatMap { $0 > 0 && preserveShared ? lines[$0 - 1] : nil }
        let previousEnd = previous.flatMap { prior in
            let priorIndex = model.lyrics.timeline.index(for: prior.id)
            return priorIndex.flatMap { lines.dropFirst($0 + 1).first { $0.time > prior.time }?.time }
        }
        let key = PreparedLyricRows.Key(line: line, shared: preserveShared,
            estimate: preferences.estimateWordTiming, japanese: model.lyrics.hasJapaneseText,
            duration: model.player.currentSong?.duration, next: next, previous: previous, previousEnd: previousEnd)
        if let cached = preparedRows.rows[key] { return cached }
        let units = highlightUnits(for: line, index: index, nextEnd: next)
        let untimed = units.isEmpty ? LyricHighlightUnits.untimedMotionUnits(line.text, japanese: key.japanese) : []
        var retained = Set<Int>()
        if let previous {
            let priorUnits = highlightUnits(for: previous, index: index, nextEnd: previousEnd)
            let priorParts = priorUnits.isEmpty
                ? LyricHighlightUnits.untimedMotionUnits(previous.text, japanese: key.japanese)
                : priorUnits.map(\.text)
            retained = LyricSharedText.match(priorParts, units.isEmpty ? untimed : units.map(\.text))
        }
        let result = (text: timedText(for: line, units: units, untimed: untimed, retained: retained),
                      timed: !units.isEmpty, hasShared: !retained.isEmpty)
        if preparedRows.rows.count >= 24 { preparedRows.rows.removeAll(keepingCapacity: true) }
        preparedRows.rows[key] = result
        return result
    }

    private func preparedTranslation(_ value: String, time: TimeInterval) -> Text {
        let key = "\(time)-\(value)"
        if let cached = preparedRows.translations[key] { return cached }
        let text = motionText(value, time: time)
        if preparedRows.translations.count >= 24 { preparedRows.translations.removeAll(keepingCapacity: true) }
        preparedRows.translations[key] = text
        return text
    }

    private func joinedText(_ pieces: [Text]) -> Text {
        func join(_ range: Range<Int>) -> Text {
            if range.count == 1 { return pieces[range.lowerBound] }
            let middle = range.lowerBound + range.count / 2
            return join(range.lowerBound..<middle) + join(middle..<range.upperBound)
        }
        return pieces.isEmpty ? Text("") : join(pieces.indices)
    }

    private func motionText(_ value: String, time: TimeInterval) -> Text {
        joinedText(LyricHighlightUnits.untimedMotionUnits(value).enumerated().map { pair in
            lyricUnitText(pair.element, timing: LyricCharacterTiming(start: time, end: time, phaseIndex: pair.offset))
        })
    }

    private func lyricUnitText(_ value: String, timing: LyricCharacterTiming) -> Text {
        // Give each letter its own drawing run, while sharing the word's highlight timing.
        guard value.range(of: #"\A\p{Latin}\p{M}*(?:['’-]?\p{Latin}\p{M}*)+\z"#, options: .regularExpression) != nil else {
            return Text(value).customAttribute(timing)
        }
        let phaseStep = 1.0 / Double(value.count)
        return joinedText(value.enumerated().map { pair in
            Text(String(pair.element)).customAttribute(timing)
                .customAttribute(LyricLetterFloat(phaseOffset: Double(pair.offset) * phaseStep))
        })
    }

    private func highlightUnits(for line: LyricLine, index: Int?, nextEnd: Double?) -> [LyricHighlightUnit] {
        guard index != nil else {
            return line.syllables.isEmpty ? [] : LyricHighlightUnits.make(for: line, japanese: model.lyrics.hasJapaneseText)
        }
        let durationEnd = line.duration.flatMap { $0.isFinite && $0 > 0 ? line.time + $0 : nil }
        let songEnd = model.player.currentSong.flatMap { $0.duration.isFinite && $0.duration > line.time ? $0.duration : nil }
        let fallbackEnd = [durationEnd, nextEnd, songEnd].compactMap { $0 }.min()
        return LyricHighlightUnits.make(for: line, japanese: model.lyrics.hasJapaneseText, fallbackEnd: fallbackEnd,
                                        estimate: preferences.estimateWordTiming)
    }

    private func timedText(for line: LyricLine, units: [LyricHighlightUnit],
                           untimed: [String], retained: Set<Int>) -> Text {
        guard !units.isEmpty else {
            // Keep line-level timing, but give each character or word a separate
            // animation phase so untimed lines do not move as one block.
            return joinedText(untimed.enumerated().map { pair in
                lyricUnitText(pair.element, timing: LyricCharacterTiming(
                    start: line.time, end: line.time, phaseIndex: pair.offset))
                    .customAttribute(LyricChangeFade(start: line.time, fades: !retained.isEmpty && !retained.contains(pair.offset)))
            })
        }
        return joinedText(units.enumerated().map { pair in
            let unit = pair.element
            return lyricUnitText(unit.text, timing: LyricCharacterTiming(
                start: unit.start, end: unit.end, phaseIndex: pair.offset))
                .customAttribute(LyricChangeFade(start: line.time, fades: !retained.isEmpty && !retained.contains(pair.offset)))
        })
    }

    private func lyricsInkRegion(_ text: String, size: CGFloat,
                                 weight: Font.Weight, lines: Int) -> some View {
        DesktopFloatingLyricsInkHitRegion()
    }


}

private extension FloatingLyricsTextAlignment {
    var fraction: CGFloat { self == .leading ? 0 : self == .center ? 0.5 : 1 }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}


// Observe transport samples in a lightweight view, so the surrounding rows,
// shadows and scroll layout are rebuilt only when their visible state changes.
private struct LyricLayoutClock: View {
    @Environment(DesktopAppModel.self) private var model
    @Environment(\.panelMotion) private var motion
    @Binding var playbackProgress: TimeInterval
    @State private var schedule = LayoutSchedule()

    private final class LayoutSchedule {
        var nextBoundary: TimeInterval?
        var lastSample: TimeInterval = -.infinity
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: motion?.stopped == true ? nil : model.player.progress, initial: true) { _, _ in
                update(force: !model.player.isPlaying)
            }
            .onChange(of: model.player.isPlaying) { _, _ in update(force: true) }
            .onChange(of: model.player.currentSong?.id) { _, _ in update(force: true) }
            .onChange(of: model.lyrics.lyrics) { _, _ in update(force: true) }
            .onChange(of: model.lyrics.heldLine) { _, _ in update(force: true) }
            .onChange(of: model.lyrics.isPureMusic) { _, _ in update(force: true) }
    }

    private func update(force: Bool) {
        let now = model.player.estimatedProgress()
        let movedBack = now < schedule.lastSample
        schedule.lastSample = now
        if !force, !movedBack, let nextBoundary = schedule.nextBoundary, now < nextBoundary { return }
        let lines = model.lyrics.lyrics
        let timeline = model.lyrics.timeline
        let position = timeline.position(at: now)
        let index = timeline.index(for: position.highlightedLyricID)
        if force || movedBack || LyricGapPolicy.layoutChanged(from: playbackProgress, to: now, in: lines, timeline: timeline, index: index) {
            playbackProgress = now
        }
        var boundary = position.nextTransitionTime ?? .infinity
        if let index {
            let line = lines[index]
            if let end = LyricGapPolicy.endTime(for: line) {
                let cutoff = index + 1 < lines.count ? end + 5 : end + 0.25
                if cutoff >= now { boundary = min(boundary, cutoff) }
            }
        }
        schedule.nextBoundary = boundary
    }
}

enum LyricGapPolicy {
    static func shouldShowDots(end: TimeInterval, next: TimeInterval, now: TimeInterval) -> Bool {
        next - end > 5 && now - end > 5 && now < next
    }

    static func showsDots(for line: LyricLine, index: Int?, in lines: [LyricLine], at time: TimeInterval) -> Bool {
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "..." || LyricsQuality.isInstrumentalText(text) || text == L10n.string("ui.lyrics.instrumental")
            || text == "纯音乐，请欣赏" || text == "纯音乐，请欣赏！" {
            return true
        }
        // Preserve the original authored/inferred gap rules.
        guard let end = endTime(for: line), time >= end + 0.25 else { return false }
        if let index, lines.indices.contains(index + 1) {
            return shouldShowDots(end: end, next: lines[index + 1].time, now: time)
        }
        return true
    }

    static func endTime(for line: LyricLine) -> TimeInterval? {
        var end = line.duration.flatMap { $0 > 0 ? line.time + $0 : nil } ?? -.infinity
        for syllable in line.syllables where syllable.endTime.isFinite {
            end = max(end, syllable.endTime)
        }
        return end.isFinite ? end : nil
    }

    static func layoutChanged(from previous: TimeInterval, to current: TimeInterval, in lines: [LyricLine]) -> Bool {
        let timeline = LyricPlaybackTimeline(lines)
        let index = timeline.index(for: timeline.position(at: current).highlightedLyricID)
        return layoutChanged(from: previous, to: current, in: lines, timeline: timeline, index: index)
    }

    static func layoutChanged(from previous: TimeInterval, to current: TimeInterval, in lines: [LyricLine],
                              timeline: LyricPlaybackTimeline, index: Int?) -> Bool {
        let previousIndex = timeline.index(for: timeline.position(at: previous).highlightedLyricID)
        if previousIndex != index { return true }
        guard let index else { return false }
        let line = lines[index]
        return showsDots(for: line, index: index, in: lines, at: previous)
            != showsDots(for: line, index: index, in: lines, at: current)
    }
}

enum SongColorOverride {
    static func isGoldenHour(_ song: Song?) -> Bool {
        guard let song else { return false }
        let title = song.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return title == "golden hour" && artist == "jvke"
    }
}

enum FloatingLyricsTone {
    static let unplayedOpacity = 0.38
    static func projectionStrength(sung: Double, focus: Double) -> Double {
        min(1, max(0, sung)) * min(1, max(0, focus))
    }

    static func bloomGain(intensity: Double) -> Double {
        min(1, max(0, (intensity - 3) / 3))
    }

    static func completedGlowMultiplier(currentStrength: Double) -> Double {
        1 - 0.7 * sqrt(min(1, max(0, currentStrength)))
    }

    static func dimmingStrength(for timing: LyricCharacterTiming, among timings: [LyricCharacterTiming], at time: TimeInterval) -> Double {
        let completed = timing.completedDimming(at: time)
        guard completed > 0 else { return 0 }
        let later = timings.reduce(0.0) { maximum, candidate in
            guard candidate.start >= timing.end - 0.001,
                  candidate.start > timing.start,
                  candidate.end - candidate.start > 0.4 else { return maximum }
            return max(maximum, candidate.retainedDimmingStrength(at: time))
        }
        return completed * (0.35 + 0.65 * later)
    }

    static func completedOpacityMultiplier(currentStrength: Double) -> Double {
        0.4 + 0.6 * completedGlowMultiplier(currentStrength: currentStrength)
    }

    static func glowOpacity(sung: Double, sustained: Double, intensity: Double, focus: Double, core: Bool) -> Double {
        // Cap the residual glow separately so strong user settings cannot make
        // completed and currently sustained words equally opaque.
        let residual = min(core ? 0.48 : 0.58, max(0, intensity) * (core ? 0.16 : 0.22))
        let extra = min(0.14, max(0, intensity - 3) * (0.14 / 3))
        let base = (residual + extra) * sung
        let active = min(1, max(0, intensity) * (core ? 0.48 : 0.65)) * sustained
        return min(1, max(0, (base + active) * focus))
    }
}

private struct FloatingLyricRow: Identifiable {
    let line: LyricLine
    let isFocused: Bool
    var distance = 0
    var id: LyricLine.ID { line.id }
}

private struct LyricRowIDKey: LayoutValueKey {
    static let defaultValue = ""
}
private struct LyricRowFocusKey: LayoutValueKey {
    static let defaultValue = true
}

/// Retiring rows keep animating, but never add height to the active lyric stack.
private struct StableLyricRowsLayout: Layout {
    let activeIDs: [String]
    let spacing: CGFloat

    private func measurements(_ subviews: Subviews, proposal: ProposedViewSize) -> [(String, CGSize)] {
        activeIDs.compactMap { id in
            guard let view = subviews.first(where: { $0[LyricRowIDKey.self] == id }) else { return nil }
            return (id, view.sizeThatFits(proposal))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = measurements(subviews, proposal: proposal)
        let contentHeight = rows.reduce(0) { $0 + $1.1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? rows.map { $0.1.width }.max() ?? 0,
                      height: contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rowProposal = ProposedViewSize(width: bounds.width, height: nil)
        let rows = measurements(subviews, proposal: rowProposal)
        var positions: [String: CGFloat] = [:]
        var y = bounds.minY
        for (id, size) in rows { positions[id] = y; y += size.height + spacing }
        for view in subviews {
            let priorPosition = view[LyricRowFocusKey.self] ? bounds.minY : bounds.minY + (rows.first?.1.height ?? 0) + spacing
            view.place(at: CGPoint(x: bounds.minX, y: positions[view[LyricRowIDKey.self]] ?? priorPosition),
                       anchor: .topLeading, proposal: rowProposal)
        }
    }
}

private struct LyricWrapFade: AnimatableModifier {
    var visibility: Double

    var animatableData: Double {
        get { visibility }
        set { visibility = newValue }
    }

    func body(content: Content) -> some View {
        let amount = min(1, max(0, visibility))
        content
            .opacity(amount * amount)
            .blur(radius: 4 * (1 - amount))
    }
}

/// The glyph layout stays at its final size while the compositor scales it.
/// Only the occupied row height changes, keeping the next row's scroll continuous.
private struct ScaledLyricLayout: Layout {
    var scale: CGFloat
    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let size = text.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        text.place(at: bounds.origin, anchor: .topLeading,
                   proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}

private struct HoverPlaybackButton: View {
    let symbol: String
    let label: String
    let color: Color
    let glowColor: Color
    let opacity: Double
    let controlsVisible: Bool
    let glowIntensity: Double
    let glowRadius: CGFloat
    let fontScale: CGFloat
    let projectionColor: Color
    let projectionOpacity: Double
    let shadowOpacity: Double
    let reduceMotion: Bool
    let action: () -> Void
    @State private var isHovered = false
    @State private var dragStartMouse: NSPoint?
    @State private var dragStartFrame: NSRect?
    @State private var didDrag = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: max(20, 24 * fontScale), weight: playbackControlSymbolWeight(symbol)))
                .foregroundStyle((dragStartMouse != nil && !didDrag ? glowColor : color).opacity(controlsVisible ? opacity * (isHovered || dragStartMouse != nil ? 1 : FloatingLyricsTone.unplayedOpacity) : 0))
                .scaleEffect(dragStartMouse != nil && !didDrag ? 0.68 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.62), value: dragStartMouse != nil && !didDrag)
                .shadow(color: projectionColor.opacity(controlsVisible ? projectionOpacity * opacity : 0), radius: 2.5 * fontScale, y: 1.5 * fontScale)
                .shadow(color: .black.opacity(controlsVisible ? shadowOpacity * opacity : 0), radius: 2 * fontScale, y: 0.5 * fontScale)
                .shadow(color: glowColor.opacity(isHovered ? min(1, glowIntensity * 0.22) * opacity : 0), radius: glowRadius)
                .shadow(color: glowColor.opacity(isHovered ? min(1, glowIntensity * 0.16) * opacity : 0), radius: glowRadius * 0.28)
                .frame(width: max(20, 24 * fontScale), height: max(20, 24 * fontScale))
                .contentShape(Rectangle())
                .background { DesktopHoverControlRegion() }
        }
        .allowsHitTesting(controlsVisible)
        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                guard let window = NSApp.windows.first(where: { $0.title == "悬浮歌词" }) else { return }
                if dragStartMouse == nil {
                    dragStartMouse = NSEvent.mouseLocation
                    dragStartFrame = window.frame
                    didDrag = false
                }
                if hypot(value.translation.width, value.translation.height) >= 4 { didDrag = true }
                guard didDrag, !UserDefaults.standard.bool(forKey: "floatingLyrics.fixedPosition"),
                      let start = dragStartMouse, var frame = dragStartFrame else { return }
                DesktopFloatingLyricsFramePersistence.isUserAdjusting = true
                let mouse = NSEvent.mouseLocation
                frame.origin.x += mouse.x - start.x
                frame.origin.y += mouse.y - start.y
                window.setFrame(frame, display: true)
            }
            .onEnded { _ in
                if didDrag {
                    if DesktopFloatingLyricsFramePersistence.isUserAdjusting,
                       let window = NSApp.windows.first(where: { $0.title == "悬浮歌词" }) {
                        DesktopFloatingLyricsFramePersistence.save(window.frame, window: window)
                    }
                } else { action() }
                DesktopFloatingLyricsFramePersistence.isUserAdjusting = false
                dragStartMouse = nil; dragStartFrame = nil; didDrag = false
            })
        .help(label).accessibilityLabel(label)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isHovered)
    }
}

enum WaitingDotsLayout {
    static func width(diameter: CGFloat) -> CGFloat { diameter * 4.3 }
}

private struct FloatingLyricsWaitingDots: View {
    let diameter: CGFloat
    let color: Color
    let outline: Bool
    let outlineOpacity: Double
    let readabilityShadow: Double
    @Environment(\.panelMotion) private var motion
    @Environment(\.lyricScreenOrder) private var screenOrder
    let moving: Bool
    let interval: TimeInterval
    var screenMotion: ScreenCharacterMotion? = nil
    let alignmentOffset: CGFloat
    let alignmentProgress: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: !moving || motion?.stopped == true)) { context in
        let distances = screenOrder?.distances(for: [diameter / 2, diameter * 2.15, diameter * 3.8])
        HStack(spacing: diameter * 0.65) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(color)
                    .overlay { Circle().strokeBorder(outline ? Color.black.opacity(outlineOpacity) : .clear, lineWidth: 0.7) }
                    .shadow(color: .black.opacity(readabilityShadow), radius: 2, y: 0.5)
                    .frame(width: diameter, height: diameter)
                    .offset(y: moving ? sin((motion?.time(context.date) ?? context.date).timeIntervalSinceReferenceDate * 2 * .pi / 1.8 - Double(index) * 0.85) * min(4, diameter * 0.22) : 0)
                    .modifier(WaitingDotScreenMotion(progress: screenMotion?.active == true ? (screenMotion?.progress ?? 1) : alignmentProgress,
                        offset: screenMotion?.active == true ? (screenMotion?.offset ?? .zero) : CGSize(width: alignmentOffset, height: 0),
                        active: screenMotion?.active == true || alignmentOffset != 0,
                        entering: screenMotion?.active != true || screenMotion?.entering == true,
                        rightFirst: screenMotion?.active == true ? screenMotion?.rightFirst == true : alignmentOffset < 0,
                        centerFirst: screenMotion?.active == true && screenMotion?.centerFirst == true,
                        distance: distances?[index],
                        index: index))
            }
        }
        }
        .frame(height: diameter + 8)
        .background { DesktopFloatingLyricsInkHitRegion() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("纯音乐或等待歌词")
        .accessibilityIdentifier("floatingLyrics.waitingDots")
    }
}

extension EnvironmentValues {
    @Entry var lyricScreenOrder: LyricScreenOrder? = nil
}

private struct LyricVisibility: AnimatableModifier {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(CharacterScreenTransition.opacity(at: progress))
    }
}

private struct WaitingDotScreenMotion: AnimatableModifier {
    var progress: Double
    let offset: CGSize
    let active: Bool
    let entering: Bool
    let rightFirst: Bool
    let centerFirst: Bool
    let distance: Double?
    let index: Int
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let travel = distance.map {
            CharacterScreenTransition.travelProgress(progress, distanceFromEdge: $0, entering: entering)
        } ?? (active ? CharacterScreenTransition.travelProgress(progress, index: index, total: 3,
            rightFirst: rightFirst, centerFirst: centerFirst, entering: entering) : 1)
        content.offset(x: offset.width * (1 - travel), y: offset.height * (1 - travel))
    }
}

/// Transform glyph slices without splitting Text, preserving shaping and wrapping.
private struct LyricChangeFade: TextAttribute {
    let start: TimeInterval
    let fades: Bool
}

enum LyricSharedText {
    static func match(_ old: [String], _ new: [String]) -> Set<Int> {
        guard !old.isEmpty, !new.isEmpty, old.count <= 300, new.count <= 300 else { return [] }
        var lengths = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                lengths[i][j] = old[i] == new[j] ? 1 + lengths[i + 1][j + 1] : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var i = 0, j = 0, result = Set<Int>()
        while i < old.count && j < new.count {
            if old[i] == new[j] { result.insert(j); i += 1; j += 1 }
            else if lengths[i + 1][j] >= lengths[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        let meaningful = result.reduce(0) { $0 + new[$1].trimmingCharacters(in: .whitespacesAndNewlines).count }
        return meaningful >= 2 ? result : []
    }
}

private struct LyricLetterFloat: TextAttribute {
    let phaseOffset: Double
}

struct LyricCharacterTiming: TextAttribute, Hashable {
    let start: TimeInterval
    let end: TimeInterval
    var phaseIndex: Int = 0
    func progress(at time: TimeInterval) -> Double {
        guard end > start else { return time >= start ? 1 : 0 }
        // Use the full authored singing duration, including sustained notes.
        let fadeDuration = end - start
        let fraction = min(1, max(0, (time - start) / fadeDuration))
        return fraction * fraction * (3 - 2 * fraction)
    }

    // Longer held notes leave a longer, bounded glow tail.
    private var glowReleaseDuration: TimeInterval {
        0.25 + min(0.95, max(0, end - start - 0.4) * 0.2)
    }

    // Only very long notes receive an extra white lift. Ordinary notes keep
    // their existing color and glow, without gradually washing toward white.
    func sustainedBrightness(at time: TimeInterval) -> Double {
        let duration = end - start
        guard duration.isFinite, duration > 1, time >= start, time < end + glowReleaseDuration else { return 0 }
        let ramp = min(1, max(0, duration - 1))
        let durationWeight = ramp * ramp * (3 - 2 * ramp)
        let elapsed = max(0, min(time, end) - start - 1)
        let release = min(1, max(0, (time - end) / glowReleaseDuration))
        return 0.45 * durationWeight * (1 - exp(-elapsed / 1.5)) * (1 - release * release * (3 - 2 * release))
    }

    func completedDimming(at time: TimeInterval) -> Double {
        guard end > start else { return 0 }
        let fraction = min(1, max(0, (time - end - 0.5) / 0.8))
        return fraction * fraction * (3 - 2 * fraction)
    }

    // Retain the strongest dimming reached in this lyric until the line changes.
    func retainedDimmingStrength(at time: TimeInterval) -> Double {
        guard end > start, time >= start else { return 0 }
        let durationWeight = min(1, max(0, (end - start - 0.4) / 3.6))
        return (0.10 + 0.90 * durationWeight) * progress(at: min(time, end))
    }

    func glowStrength(at time: TimeInterval) -> Double {
        guard end > start, time >= start, time < end + glowReleaseDuration else { return 0 }
        // Cap the duration contribution at four seconds, keeping long notes legible.
        let durationWeight = min(1, max(0, (end - start - 0.4) / 3.6))
        let peak = 0.10 + 0.90 * durationWeight
        let release = min(1, max(0, (time - end) / glowReleaseDuration))
        let fadeOut = 1 - release * release * (3 - 2 * release)
        return peak * progress(at: min(time, end)) * fadeOut
    }
}

private struct FloatingCharacterRenderer: TextRenderer {
    let time: TimeInterval
    var amplitude: CGFloat
    var motionTime: TimeInterval? = nil
    var screenProgress: Double = 1
    var screenOrder: LyricScreenOrder?
    var screenOffset: CGSize = .zero
    var screenAnimating = false
    var alignmentDelta: CGFloat = 0
    var layoutWidth: CGFloat = 0
    var rowScale: CGFloat = 1
    var entering = true
    var rightFirst = false
    var centerFirst = false
    var glowColor: Color = .white
    var glowRadius: CGFloat = 8
    var glowIntensity: Double = 1
    var dimCompletedLyrics = true
    var outlineWidth: CGFloat = 0
    var outlineOpacity: Double = 0.08
    var readabilityShadow: Double = 0
    var projectionColor: Color = .black
    var projectionOpacity: Double = 0
    var projectionOnly = false
    var glowOnly = false
    var drawsGlow = true
    var drawingPadding: CGFloat = 0
    var focus: Double = 1
    var beatStrength: Double = 0

    var animatableData: AnimatablePair<AnimatablePair<Double, CGFloat>, Double> {
        get { AnimatablePair(AnimatablePair(focus, amplitude), screenProgress) }
        set { focus = newValue.first.first; amplitude = newValue.first.second; screenProgress = newValue.second }
    }

    var displayPadding: EdgeInsets {
        let vertical = screenAnimating ? screenOffset.height / rowScale : 0
        return EdgeInsets(top: drawingPadding + max(0, -vertical), leading: drawingPadding,
                          bottom: drawingPadding + max(0, vertical), trailing: drawingPadding)
    }

    private enum Pass { case text, outline, halo, core, brightness, projection, beat }

    private struct RunAppearance {
        let offset: CGFloat
        let changeOpacity: Double
        let textOpacity: Double
        let sung: Double
        let sustained: Double
        let dimming: Double
        let projection: Double
        let brightness: Double
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if projectionOnly && (projectionOpacity <= 0 || focus <= 0) { return }
        var strengthByTiming = [LyricCharacterTiming: Double]()
        if dimCompletedLyrics {
            var sustained = [LyricCharacterTiming]()
            var completed = [LyricCharacterTiming]()
            var previous: LyricCharacterTiming?
            for line in layout {
                for run in line {
                    guard let timing = run[LyricCharacterTiming.self], timing != previous,
                          timing.start <= time, timing.end > timing.start else { continue }
                    previous = timing
                    if timing.end - timing.start > 0.4 { sustained.append(timing) }
                    if time > timing.end + 0.5 { completed.append(timing) }
                }
            }
            for timing in completed {
                strengthByTiming[timing] = FloatingLyricsTone.dimmingStrength(for: timing, among: sustained, at: time)
            }
        }
        // Every effect uses the same per-run position and singing state.
        // Evaluate them once instead of repeating them for every drawing pass.
        var appearances = [RunAppearance]()
        appearances.reserveCapacity(layout.reduce(0) { $0 + $1.count })
        let floatPhase = (motionTime ?? time) * 2 * Double.pi / 7.2
        var totalGlyphs = 0
        for line in layout {
            for run in line {
                let timing = run[LyricCharacterTiming.self]
                let offset: CGFloat
                if amplitude == 0 {
                    offset = 0
                } else {
                    let floatIndex = Double(timing?.phaseIndex ?? totalGlyphs) + (run[LyricLetterFloat.self]?.phaseOffset ?? 0)
                    let phase = floatPhase - floatIndex * 0.55
                    offset = amplitude * sin(phase)
                }
                let sung = timing?.progress(at: time) ?? 1
                let brightness = FloatingLyricsTone.unplayedOpacity + (1 - FloatingLyricsTone.unplayedOpacity) * sung
                let changeOpacity: Double
                if let change = run[LyricChangeFade.self], change.fades {
                    changeOpacity = min(1, max(0, (time - change.start) / 0.2))
                } else {
                    changeOpacity = 1
                }
                appearances.append(RunAppearance(
                    offset: offset, changeOpacity: changeOpacity,
                    textOpacity: FloatingLyricsTone.unplayedOpacity * (1 - focus) + brightness * focus,
                    sung: sung, sustained: drawsGlow ? timing?.glowStrength(at: time) ?? 0 : 0,
                    dimming: strengthByTiming.isEmpty ? 0 : timing.flatMap { strengthByTiming[$0] } ?? 0,
                    projection: projectionOnly ? FloatingLyricsTone.projectionStrength(sung: timing == nil ? 0 : sung, focus: focus) : 0,
                    brightness: glowOnly || projectionOnly ? 0 : ((timing?.sustainedBrightness(at: time) ?? 0)
                        + beatStrength * sung * 0.44) * focus))
                totalGlyphs += run.count
            }
        }
        // Every pass draws the same glyphs, including those skipped by an opacity filter.
        let progress: [Double]?
        if !screenAnimating {
            progress = nil
        } else if let screenOrder {
            progress = wordDistances(in: layout, order: screenOrder).map {
                CharacterScreenTransition.travelProgress(screenProgress, distanceFromEdge: $0, entering: entering)
            }
        } else {
            progress = (0..<totalGlyphs).map { index in
                CharacterScreenTransition.travelProgress(screenProgress, index: index, total: totalGlyphs,
                    rightFirst: rightFirst, centerFirst: centerFirst, entering: entering)
            }
        }
        if projectionOnly {
            if projectionOpacity > 0 {
                var projection = context
                projection.addFilter(.shadow(color: projectionColor.opacity(projectionOpacity), radius: 2.5, y: 1.5, options: .shadowOnly))
                projection.drawLayer { layer in
                    drawRuns(layout: layout, in: &layer, pass: .projection, appearances: appearances, progress: progress)
                }
            }
            return
        }
        if !glowOnly && readabilityShadow > 0 {
            var shadow = context
            shadow.addFilter(.shadow(color: .black.opacity(readabilityShadow), radius: 2, y: 0.5, options: .shadowOnly))
            shadow.drawLayer { layer in
                drawRuns(layout: layout, in: &layer, pass: .text, appearances: appearances, progress: progress)
            }
        }
        if !glowOnly && outlineWidth > 0 && outlineOpacity > 0 {
            var outline = context
            outline.opacity *= outlineOpacity
            outline.drawLayer { group in
                for (x, y) in [(-1.0, -1.0), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)] {
                    var edge = group
                    edge.addFilter(.shadow(color: .black, radius: 0, x: CGFloat(x) * outlineWidth, y: CGFloat(y) * outlineWidth, options: .shadowOnly))
                    edge.drawLayer { layer in
                        drawRuns(layout: layout, in: &layer, pass: .outline, appearances: appearances, progress: progress)
                    }
                }
            }
        }
        if drawsGlow && glowIntensity > 0 {
            // Composite the whole row's varying-alpha mask before applying blur.
            // Two filters per row replace two filters per Chinese character.
            var halo = context
            halo.addFilter(.shadow(color: glowColor, radius: glowRadius, options: .shadowOnly))
            halo.drawLayer { layer in
                drawRuns(layout: layout, in: &layer, pass: .halo, appearances: appearances, progress: progress)
            }
            var core = context
            core.addFilter(.shadow(color: glowColor, radius: glowRadius * 0.28, options: .shadowOnly))
            core.drawLayer { layer in
                drawRuns(layout: layout, in: &layer, pass: .core, appearances: appearances, progress: progress)
            }
            // Additional light is introduced only in the upper half of the
            // slider, preserving the original subtle range at lower settings.
            let gain = FloatingLyricsTone.bloomGain(intensity: glowIntensity)
            if gain > 0 {
                var bloom = context
                bloom.blendMode = .plusLighter
                bloom.addFilter(.shadow(color: glowColor.opacity(gain), radius: glowRadius * 1.25, options: .shadowOnly))
                bloom.drawLayer { layer in
                    drawRuns(layout: layout, in: &layer, pass: .halo, appearances: appearances, progress: progress)
                }
                var brightCore = context
                brightCore.blendMode = .plusLighter
                brightCore.addFilter(.shadow(color: Color.white.opacity(gain * 0.8), radius: max(1, glowRadius * 0.18), options: .shadowOnly))
                brightCore.drawLayer { layer in
                    drawRuns(layout: layout, in: &layer, pass: .core, appearances: appearances, progress: progress)
                }
            }
        }
        if !glowOnly {
            drawRuns(layout: layout, in: &context, pass: .text, appearances: appearances, progress: progress)
        }
        if !glowOnly && beatStrength > 0 && focus > 0.005 {
            var flash = context
            flash.addFilter(.shadow(color: .white.opacity(min(1, beatStrength * 0.44)), radius: 7, options: .shadowOnly))
            flash.drawLayer { layer in
                drawRuns(layout: layout, in: &layer, pass: .beat, appearances: appearances, progress: progress)
            }
        }
        if !glowOnly && focus > 0.005 && appearances.contains(where: { $0.brightness > 0.001 }) {
            var highlight = context
            highlight.blendMode = .screen
            highlight.addFilter(.shadow(color: .white, radius: 0, options: .shadowOnly))
            highlight.drawLayer { layer in
                drawRuns(layout: layout, in: &layer, pass: .brightness, appearances: appearances, progress: progress)
            }
        }
    }

    private func wordDistances(in layout: Text.Layout, order: LyricScreenOrder) -> [Double] {
        var centers: [CGFloat] = []
        var wordIndex: [Int] = []
        var lastPhase: Int?
        var wordBounds = CGRect.null
        for line in layout {
            for run in line {
                let phase = run[LyricCharacterTiming.self]?.phaseIndex
                let rect = run.typographicBounds.rect
                if phase != nil && phase == lastPhase && !centers.isEmpty {
                    wordBounds = wordBounds.union(rect)
                    centers[centers.count - 1] = wordBounds.midX
                } else {
                    wordBounds = rect
                    centers.append(rect.midX)
                }
                lastPhase = phase
                wordIndex.append(contentsOf: repeatElement(centers.count - 1, count: run.count))
            }
        }
        let anchor = order.width * order.alignment
        let distances = order.distances(for: centers.map { anchor + ($0 - anchor) * rowScale })
        return wordIndex.map { distances[$0] }
    }

    private func drawRuns(layout: Text.Layout, in context: inout GraphicsContext, pass: Pass, appearances: [RunAppearance], progress: [Double]?) {
        var index = 0
        var runIndex = 0
        for line in layout {
            let freeWidth = max(0, layoutWidth - line.typographicBounds.width * rowScale)
            let horizontalOffset = screenOffset.width + alignmentDelta * freeWidth / max(0.1, rowScale)
            for run in line {
                let appearance = appearances[runIndex]
                runIndex += 1
                var runContext = context
                runContext.opacity *= appearance.changeOpacity
                runContext.translateBy(x: 0, y: appearance.offset)
                runContext.opacity *= appearance.textOpacity
                let currentStrength = appearance.dimming
                if pass == .projection {
                    let amount = appearance.projection
                    if amount <= 0.001 { index += run.count; continue }
                    runContext.opacity *= amount
                }
                if (pass == .text || pass == .outline || pass == .projection) && currentStrength > 0 {
                    runContext.opacity *= FloatingLyricsTone.completedOpacityMultiplier(currentStrength: currentStrength)
                }
                if pass == .beat {
                    if appearance.sung <= 0.001 { index += run.count; continue }
                    runContext.opacity *= appearance.sung
                }
                if pass == .brightness {
                    let amount = appearance.brightness
                    if amount <= 0.001 { index += run.count; continue }
                    runContext.opacity *= amount
                }
                if pass == .halo || pass == .core {
                    var alpha = FloatingLyricsTone.glowOpacity(sung: appearance.sung, sustained: appearance.sustained,
                        intensity: glowIntensity, focus: max(0.35, focus), core: pass == .core)
                    if currentStrength > 0 {
                        alpha *= FloatingLyricsTone.completedGlowMultiplier(currentStrength: currentStrength)
                    }
                    if alpha <= 0.005 { index += run.count; continue }
                    runContext.opacity *= alpha
                }
                guard let progress else {
                    runContext.draw(run, options: .disablesSubpixelQuantization)
                    index += run.count
                    continue
                }
                for slice in run {
                    var glyph = runContext
                    let eased = progress[index]
                    glyph.translateBy(x: horizontalOffset * (1 - eased), y: screenOffset.height * (1 - eased) / rowScale)
                    glyph.draw(slice, options: .disablesSubpixelQuantization)
                    index += 1
                }
            }
        }
    }
}

// The system composites the desktop behind the window; the alpha mask fades
// the material out around the lyric rather than introducing a rectangular panel.
private struct LyricSystemBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> LyricBlurView {
        let view = LyricBlurView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: LyricBlurView, context: Context) { }
}

private final class LyricBlurView: NSVisualEffectView {
    private var maskSize: CGSize = .zero

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != maskSize else { return }
        maskSize = size
        maskImage = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext,
                  let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                    colors: [NSColor.white.withAlphaComponent(0.21).cgColor,
                             NSColor.white.withAlphaComponent(0.185).cgColor,
                             NSColor.white.withAlphaComponent(0.12).cgColor,
                             NSColor.white.withAlphaComponent(0.045).cgColor,
                             NSColor.white.withAlphaComponent(0.0075).cgColor,
                             NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                    locations: [0, 0.25, 0.5, 0.75, 0.9, 1]) else { return false }
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.scaleBy(x: rect.width / 2, y: rect.height / 2)
            ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                   endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
            return true
        }
    }
}

extension DesktopAppModel {
    func lyricColor(artworkEnabled: Bool, customEnabled: Bool, customColor: Color) -> Color {
        if SongColorOverride.isGoldenHour(player.currentSong) {
            return Color(red: 1, green: 161.0 / 255, blue: 60.0 / 255)
        }
        let fallback: Color = settings.floatingLyrics.backgroundStyle.usesLightForeground ? .white : .primary
        if artworkEnabled { return artworkColor ?? fallback }
        return customEnabled ? customColor : fallback
    }
}

private enum MenuLyricLayout {
    static let topInset: CGFloat = 12
    static let textWidth: CGFloat = 308

    static func size(distance: Int) -> CGFloat {
        distance <= 0 ? 26 : max(12, 18 - CGFloat(distance))
    }
}

private struct MenuPlaybackEffects: ViewModifier {
    let enabled: Bool
    let height: CGFloat
    let active: Bool
    let playing: Bool
    let distance: Int
    let dots: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(appeared || reduceMotion ? 1 : 0)
                .onChange(of: dots, initial: true) { _, value in
                    let delay = value ? 0 : Double(min(abs(distance), 6)) * 0.065
                    withAnimation(.easeOut(duration: 0.34).delay(delay)) { appeared = !value }
                }
                .modifier(PlaybackLineVisibility(height: height, active: active, playing: playing, rowIndex: distance))
        } else {
            content
        }
    }
}

private struct PlaybackLineVisibility: ViewModifier {
    let height: CGFloat
    let active: Bool
    let playing: Bool
    let rowIndex: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounds = CGRect.zero
    @State private var revealed = false

    func body(content: Content) -> some View {
        let inset = MenuLyricLayout.topInset
        let distance = min(1, abs(bounds.midY - inset) / max(1, height - inset))
        let fade = playing && !active ? distance * distance : 0
        // Fade each row across the bottom edge instead of dropping the entire stack.
        let clearance = min(bounds.maxY, height - bounds.minY)
        let range = max(24, bounds.height + 10)
        let fraction = min(1, max(0, clearance / range))
        let edgeOpacity = active ? 1 : Double(fraction * fraction * (3 - 2 * fraction))
        let visible = active || (bounds.height > 0 && edgeOpacity > 0)
        content
            .blur(radius: 3.5 * fade)
            .opacity(active || reduceMotion || revealed ? edgeOpacity * (1 - 0.88 * Double(fade)) : 0)
            .task(id: visible && !active && !reduceMotion) {
                guard visible, !active, !reduceMotion else {
                    revealed = false
                    return
                }
                // A rapid resize can expose several rows in one layout pass.
                let delay = Double(max(0, rowIndex - 1)) * 0.055
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.14)) { revealed = true }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("menuPlayback")) } action: { bounds = $0 }
    }
}
