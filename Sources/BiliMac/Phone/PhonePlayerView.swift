#if os(iOS)
import AVKit
import SwiftUI

// MARK: - Phone Inline 16:9 Player (Portrait Video Detail)

/// Minimalist, low-occlusion inline player built exclusively for iPhone portrait detail pages.
/// Never blocks subtitles, never clips buttons, uses native dark iOS sheets for menus.
struct PhoneInlinePlayer: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @StateObject private var ui = PlayerChrome()

    let onBack: () -> Void
    let onMinimize: () -> Void
    let onFullscreen: () -> Void
    let onOpenDownload: (() -> Void)?
    var suppressChrome: Bool = false

    @State private var activeSheet: PhonePlayerSheet?

    var body: some View {
        let externalActive = controller.isExternalPlaybackActive || extDisplay.isExternalDirectActive
        let show = ui.visible && !externalActive && !suppressChrome

        GeometryReader { g in
            ZStack {
                Color.black
                PlayerPicture(controller: controller, mode: .normal, aspectFill: suppressChrome)
                    .frame(width: g.size.width, height: g.size.height)

                if !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku && !suppressChrome {
                    DanmakuOverlay(controller: controller, topInset: 4, bottomInset: 24)
                        .frame(width: g.size.width, height: g.size.height)
                }

                TouchPlayerGestureLayer(
                    controller: controller,
                    ui: ui,
                    allowVerticalDrag: false,
                    topSafeInset: 8,
                    horizontalSafeInset: 8
                ) {
                    ui.toggleVisible()
                }
                .frame(width: g.size.width, height: g.size.height)

                if externalActive {
                    Color.black
                    ExternalPlaybackOverlay(qualityText: controller.badge)
                }

                // Subtle top & bottom gradient scrims
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 46)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 74)
                }
                .opacity(show ? 1 : 0)
                .allowsHitTesting(false)

                InteractiveOverlay(controller: controller)
                PhaseOverlay(controller: controller)
                PreviewOverlay(controller: controller, topInset: 6)
                FlashView(controller: controller)

                if settings.showStats {
                    StatsPanel(controller: controller)
                        .scaleEffect(0.82, anchor: .topLeading)
                        .padding(.leading, 10)
                        .padding(.top, 42)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                }

                // Top bar (hit-shielded so taps on the bar never hide chrome)
                HStack(spacing: 4) {
                    inlineIconButton("chevron.left") { onBack() }
                    inlineIconButton("chevron.down") { onMinimize() }
                    Spacer()
                    inlineIconButton("ellipsis") {
                        ui.activity()
                        activeSheet = .more
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .background {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.activity() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .opacity(show ? 1 : 0)
                .allowsHitTesting(show)

                // Slim low-occlusion bottom bar (hit-shielded + generous 40pt touch targets)
                VStack(spacing: 2) {
                    PhonePlayerScrubber(controller: controller, compact: true) {
                        ui.activity()
                    }
                    .padding(.horizontal, 12)
                    .topPullExcluded()

                    HStack(spacing: 4) {
                        PhonePlayPauseIcon(clock: controller.clock, size: 17, hitSize: 40) {
                            Haptics.impact(.light)
                            ui.activity()
                            controller.togglePlay()
                        }
                        PhoneTimeReadout(clock: controller.clock, fontSize: 11.5)
                        Spacer(minLength: 4)

                        Button {
                            ui.activity()
                            activeSheet = .quality
                        } label: {
                            Text(shortQuality(controller.video?.id ?? controller.clipQuality ?? 0))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.pink)
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(.black.opacity(0.45), in: Capsule())
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)

                        Button {
                            Haptics.selection()
                            ui.activity()
                            settings.danmakuOn.toggle()
                        } label: {
                            Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(settings.danmakuOn ? Theme.pink : .white.opacity(0.88))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)

                        Button {
                            Haptics.impact(.light)
                            ui.activity()
                            onFullscreen()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                }
                .background {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.activity() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .opacity(show ? 1 : 0)
                .allowsHitTesting(show)

                // Resting hairline progress when chrome is hidden
                if !show && !suppressChrome {
                    PhoneRestingProgress(clock: controller.clock)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
        }
        .background(Color.black)
        .clipped()
        .environment(\.colorScheme, .dark)
        .onAppear {
            ui.clock = controller.clock
            ui.activity()
        }
        .sheet(item: $activeSheet) { sheet in
            PhonePlayerModalRouter(
                sheet: sheet,
                controller: controller,
                onDismiss: { activeSheet = nil },
                onDownload: onOpenDownload
            )
            .phoneSheetStyle(forceDark: true)
        }
    }

    private func inlineIconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.32), in: Circle())
                .frame(width: 42, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

// MARK: - Phone Landscape Fullscreen Player

/// Dedicated landscape fullscreen HUD for iPhone 17.
/// Strictly honors Dynamic Island & rounded-corner safe areas on all 4 edges.
struct PhoneFullscreenPlayer: View {
    @ObservedObject var controller: PlayerController
    let card: VideoCard?
    let detail: VideoDetail?
    @ObservedObject var actions: VideoActions
    let safeInsets: EdgeInsets
    let isFeatured: Bool
    let onExit: () -> Void
    let onMinimize: (() -> Void)?
    let onNext: () -> Void
    let onOwnerTap: (Int) -> Void

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @StateObject private var ui = PlayerChrome()

    @State private var screenLocked = false
    @State private var showLockHint = false
    @State private var aspectFill = false
    @State private var zoomHint: String?
    @State private var activeSheet: PhonePlayerSheet?

    private var titleText: String {
        if let t = card?.title, !t.isEmpty { return t }
        return detail?.title ?? ""
    }

    private var ownerName: String {
        if let o = card?.owner, !o.isEmpty { return o }
        return detail?.ownerName ?? ""
    }

    private var ownerFace: URL? {
        detail?.ownerFace ?? card?.ownerFace
    }

    private var ownerMid: Int? {
        let m = card?.ownerMid ?? detail?.ownerMid
        return (m ?? 0) > 0 ? m : nil
    }

    var body: some View {
        let externalActive = controller.isExternalPlaybackActive || extDisplay.isExternalDirectActive
        let show = ui.visible && !screenLocked && !externalActive
        let leadPad = max(safeInsets.leading, 20)
        let trailPad = max(safeInsets.trailing, 20)
        let topPad = max(safeInsets.top, 12)
        let botPad = max(safeInsets.bottom, 16)

        GeometryReader { g in
            ZStack {
                Color.black
                PlayerPicture(controller: controller, mode: .appFull, aspectFill: aspectFill)
                    .frame(width: g.size.width, height: g.size.height)

                if !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku {
                    DanmakuOverlay(controller: controller, topInset: topPad + 10, bottomInset: botPad + 28)
                        .frame(width: g.size.width, height: g.size.height)
                }

                if screenLocked {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.2)) { showLockHint.toggle() }
                        }
                } else {
                    TouchPlayerGestureLayer(
                        controller: controller,
                        ui: ui,
                        allowVerticalDrag: true,
                        topSafeInset: topPad,
                        horizontalSafeInset: max(leadPad, trailPad)
                    ) {
                        ui.toggleVisible()
                    }
                    .frame(width: g.size.width, height: g.size.height)
                    .simultaneousGesture(
                        MagnificationGesture().onEnded { scale in
                            let wantFill = scale > 1.08 ? true : (scale < 0.92 ? false : aspectFill)
                            if wantFill != aspectFill {
                                Haptics.impact(.light)
                                withAnimation(Motion.snappy) { aspectFill = wantFill }
                                showZoomBanner(wantFill ? L("铺满全屏") : L("原始比例"))
                            }
                        }
                    )
                }

                if externalActive {
                    Color.black
                    ExternalPlaybackOverlay(qualityText: controller.badge)
                }

                // Scrims
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.68), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: topPad + 64)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                        .frame(height: botPad + 102)
                }
                .opacity(show ? 1 : 0)
                .allowsHitTesting(false)

                InteractiveOverlay(controller: controller)
                PhaseOverlay(controller: controller)
                PreviewOverlay(controller: controller, topInset: topPad + 8)
                FlashView(controller: controller)

                if let zoomHint {
                    Text(zoomHint)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.72), in: Capsule())
                        .allowsHitTesting(false)
                }

                if settings.showStats && !screenLocked {
                    StatsPanel(controller: controller)
                        .padding(.leading, leadPad)
                        .padding(.top, topPad + 44)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                }

                // Screen lock button (safely inset from Dynamic Island)
                if show || (screenLocked && showLockHint) {
                    Button {
                        Haptics.impact(.light)
                        withAnimation(Motion.snappy) {
                            screenLocked.toggle()
                            showLockHint = screenLocked
                        }
                    } label: {
                        Image(systemName: screenLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(screenLocked ? Theme.pink : .white)
                            .frame(width: 40, height: 40)
                            .background(.black.opacity(0.52), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                    }
                    .buttonStyle(.pressable)
                    .padding(.leading, leadPad)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }

                // Top Bar (hit-shielded so taps on the top bar never accidentally dismiss chrome)
                HStack(spacing: 8) {
                    fsIconButton("chevron.backward") { onExit() }

                    if let face = ownerFace {
                        Button {
                            if let mid = ownerMid { onOwnerTap(mid) }
                        } label: {
                            Avatar(url: face, size: 28)
                                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.75))
                                .frame(minWidth: 36, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        if !ownerName.isEmpty {
                            Button {
                                if let mid = ownerMid { onOwnerTap(mid) }
                            } label: {
                                Text(ownerName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineLimit(1)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if !ownerName.isEmpty && !titleText.isEmpty {
                            Text("·")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        Text(titleText)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if settings.infoOverlay != .off {
                        InfoStrip(controller: controller, active: show)
                            .frame(maxWidth: 260, alignment: .trailing)
                            .clipped()
                            .allowsHitTesting(false)
                    }

                    if let onMinimize {
                        fsIconButton("chevron.down") { onMinimize() }
                    }
                    fsIconButton("ellipsis") {
                        ui.activity()
                        activeSheet = .more
                    }
                }
                .padding(.leading, max(12, leadPad - 6))
                .padding(.trailing, max(12, trailPad - 6))
                .padding(.top, max(4, topPad - 4))
                .padding(.bottom, 6)
                .background {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.activity() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .opacity(show ? 1 : 0)
                .allowsHitTesting(show)

                // Bottom Bar (hit-shielded across full bottom strip + 44×44pt targets on every control)
                VStack(spacing: 2) {
                    HStack(spacing: 10) {
                        PhoneTimeReadout(clock: controller.clock, fontSize: 12, showTotal: false)
                        PhonePlayerScrubber(controller: controller, compact: false) {
                            ui.activity()
                        }
                        Text(formatTime(controller.clock.duration))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .fixedSize()
                    }
                    .padding(.horizontal, 6)

                    HStack(spacing: 4) {
                        PhonePlayPauseIcon(clock: controller.clock, size: 19, hitSize: 44) {
                            Haptics.impact(.light)
                            ui.activity()
                            controller.togglePlay()
                        }

                        fsIconButton("forward.end.fill") {
                            ui.activity()
                            onNext()
                        }

                        Button {
                            Haptics.selection()
                            ui.activity()
                            settings.danmakuOn.toggle()
                        } label: {
                            Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(settings.danmakuOn ? Theme.pink : .white.opacity(0.85))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)

                        Button {
                            ui.activity()
                            activeSheet = .danmakuSettings
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)

                        Button {
                            ui.activity()
                            activeSheet = .composeDanmaku
                        } label: {
                            Text(L("发条弹幕…"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.78))
                                .padding(.horizontal, 13)
                                .frame(height: 32)
                                .background(.white.opacity(0.15), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)

                        Spacer(minLength: 8)

                        // Quality pill
                        fsTextPill(shortQuality(controller.video?.id ?? controller.clipQuality ?? 0), accent: true) {
                            ui.activity()
                            activeSheet = .quality
                        }

                        // Speed pill
                        fsTextPill(controller.rate == 1 ? L("倍速") : String(format: "%gx", controller.rate), accent: controller.rate != 1) {
                            ui.activity()
                            activeSheet = .speed
                        }

                        // Aspect Fill toggle
                        fsIconButton(aspectFill ? "arrow.down.right.and.arrow.up.left" : "aspectratio") {
                            ui.activity()
                            withAnimation(Motion.snappy) { aspectFill.toggle() }
                            showZoomBanner(aspectFill ? L("铺满全屏") : L("原始比例"))
                        }

                        // Exit fullscreen
                        fsIconButton("arrow.down.right.and.arrow.up.left.square") {
                            onExit()
                        }
                    }
                }
                .padding(.leading, max(12, leadPad - 6))
                .padding(.trailing, max(12, trailPad - 6))
                .padding(.top, 4)
                .padding(.bottom, botPad)
                .background {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.activity() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .opacity(show ? 1 : 0)
                .allowsHitTesting(show)

                if !show {
                    PhoneRestingProgress(clock: controller.clock)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .onAppear {
            ui.clock = controller.clock
            ui.activity()
        }
        .sheet(item: $activeSheet) { sheet in
            PhonePlayerModalRouter(
                sheet: sheet,
                controller: controller,
                onDismiss: { activeSheet = nil },
                onDownload: nil
            )
            .phoneSheetStyle(forceDark: true)
        }
    }

    private func fsIconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func fsTextPill(_ title: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(accent ? Theme.pink : .white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.black.opacity(0.42), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .fixedSize()
    }

    private func showZoomBanner(_ text: String) {
        withAnimation(Motion.snappy) { zoomHint = text }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if zoomHint == text { withAnimation(.easeOut(duration: 0.25)) { zoomHint = nil } }
        }
    }
}

// MARK: - Player Shared Sub-Controls

private struct PhonePlayPauseIcon: View {
    @ObservedObject var clock: PlaybackClock
    let size: CGFloat
    var hitSize: CGFloat = 44
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

private struct PhoneTimeReadout: View {
    @ObservedObject var clock: PlaybackClock
    let fontSize: CGFloat
    var showTotal = true
    var body: some View {
        if showTotal {
            Text("\(formatTime(clock.time)) / \(formatTime(clock.duration))")
                .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize()
        } else {
            Text(formatTime(clock.time))
                .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize()
        }
    }
}

private struct PhoneRestingProgress: View {
    @ObservedObject var clock: PlaybackClock
    var body: some View {
        let frac = clock.duration > 0 ? min(max(clock.time / clock.duration, 0), 1) : 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.18))
                Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
            }
        }
        .frame(height: 2)
    }
}

private struct PhonePlayerScrubber: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject var clock: PlaybackClock
    @ObservedObject private var settings = AppSettings.shared
    let compact: Bool
    let onInteract: () -> Void

    init(controller: PlayerController, compact: Bool, onInteract: @escaping () -> Void) {
        self.controller = controller
        self.clock = controller.clock
        self.compact = compact
        self.onInteract = onInteract
    }

    var body: some View {
        Scrubber(
            time: clock.time,
            duration: clock.duration,
            buffered: clock.buffered,
            style: .player,
            heat: controller.heat,
            heatMode: settings.heatMode,
            compactInline: compact,
            preview: { t in controller.previewImage(at: t) },
            onHoverStart: {
                controller.loadShotsIfNeeded()
                onInteract()
            },
            limit: controller.preview?.clip.length,
            onSeek: { t in
                onInteract()
                controller.seek(to: t)
            }
        )
    }
}

// MARK: - Player Native Sheets (Quality, Speed, Danmaku, Compose, Overflow)

enum PhonePlayerSheet: String, Identifiable {
    case quality, speed, danmakuSettings, composeDanmaku, more
    var id: String { rawValue }
}

private struct PhonePlayerModalRouter: View {
    let sheet: PhonePlayerSheet
    @ObservedObject var controller: PlayerController
    let onDismiss: () -> Void
    let onDownload: (() -> Void)?

    var body: some View {
        switch sheet {
        case .quality:
            PhoneQualitySheet(controller: controller, onDismiss: onDismiss)
        case .speed:
            PhoneSpeedSheet(controller: controller, onDismiss: onDismiss)
        case .danmakuSettings:
            NavigationStack {
                ScrollView {
                    DanmakuPanel()
                        .padding(12)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("弹幕设置"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("完成"), action: onDismiss)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .composeDanmaku:
            PhoneDanmakuComposeSheet(controller: controller, onDismiss: onDismiss)
        case .more:
            PhonePlayerMoreSheet(controller: controller, onDownload: onDownload, onDismiss: onDismiss)
        }
    }
}

private struct PhoneQualitySheet: View {
    @ObservedObject var controller: PlayerController
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let info = controller.info, !info.options.isEmpty {
                    ForEach(info.options, id: \.qn) { opt in
                        let selected = controller.video?.id == opt.qn
                        let tracks = info.videos.filter { $0.id == opt.qn }
                        let usable = opt.available && !tracks.isEmpty
                        Button {
                            guard usable else { return }
                            Haptics.selection()
                            controller.setQuality(opt.qn)
                            onDismiss()
                        } label: {
                            HStack {
                                Text(opt.label)
                                    .font(.system(size: 15, weight: selected ? .bold : .regular))
                                    .foregroundStyle(selected ? Theme.pink : (usable ? Theme.text : Theme.text3))
                                if let t = tracks.first {
                                    Text("\(t.width)×\(t.height)")
                                        .font(Theme.mono)
                                        .foregroundStyle(Theme.text3)
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.pink)
                                } else if !usable {
                                    Text(opt.qn > 80 ? L("大会员") : L("需登录"))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Theme.text3)
                                }
                            }
                        }
                        .disabled(!usable)
                        .listRowBackground(Theme.raised)
                    }
                } else {
                    Text(L("暂无可切换清晰度")).foregroundStyle(Theme.text3)
                        .listRowBackground(Theme.raised)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("选择画质"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("完成"), action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

private struct PhoneSpeedSheet: View {
    @ObservedObject var controller: PlayerController
    let onDismiss: () -> Void
    private let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    var body: some View {
        NavigationStack {
            List {
                ForEach(speeds, id: \.self) { sp in
                    let selected = abs(controller.rate - sp) < 0.01
                    Button {
                        Haptics.selection()
                        controller.setRate(sp)
                        onDismiss()
                    } label: {
                        HStack {
                            Text(sp == 1.0 ? L("1.0x（正常）") : String(format: "%gx", sp))
                                .font(.system(size: 15, weight: selected ? .bold : .regular))
                                .foregroundStyle(selected ? Theme.pink : Theme.text)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.pink)
                            }
                        }
                    }
                    .listRowBackground(Theme.raised)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("播放倍速"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("完成"), action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

private struct PhoneDanmakuComposeSheet: View {
    @ObservedObject var controller: PlayerController
    let onDismiss: () -> Void
    @State private var draft = ""
    @State private var mode = 1
    @State private var color: UInt32 = 0xFFFFFF
    @State private var sending = false
    @FocusState private var focused: Bool

    private let palette: [UInt32] = [0xFFFFFF, 0xFB7299, 0xFFE14D, 0x6CD3FF, 0x7CFF8A, 0xFF6B6B, 0xC69CFF]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    TextField(L("发一条友善的弹幕见证当下…"), text: $draft)
                        .font(.system(size: 15))
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .focused($focused)
                        .submitLabel(.send)
                        .onSubmit { send() }

                    Button {
                        send()
                    } label: {
                        Text(L("发送"))
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .background(draft.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.text3 : Theme.pink,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || sending)
                }

                HStack(spacing: 10) {
                    Text(L("位置")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text2)
                    PhoneFilterChip(title: L("滚动"), selected: mode == 1) { mode = 1 }
                    PhoneFilterChip(title: L("顶部"), selected: mode == 5) { mode = 5 }
                    PhoneFilterChip(title: L("底部"), selected: mode == 4) { mode = 4 }
                }

                HStack(spacing: 12) {
                    Text(L("颜色")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text2)
                    ForEach(palette, id: \.self) { hex in
                        Button { color = hex } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(color == hex ? Theme.pink : .white.opacity(0.25), lineWidth: color == hex ? 2.5 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("发送弹幕"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消"), action: onDismiss)
                }
            }
        }
        .onAppear { focused = true }
        .presentationDetents([.height(250)])
        .presentationDragIndicator(.visible)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        guard AppModel.shared.account.loggedIn else {
            onDismiss()
            AppModel.shared.showLogin = true
            return
        }
        sending = true
        Task {
            do {
                try await controller.sendDanmaku(text, mode: mode, color: color)
                AppModel.shared.notify(L("弹幕已发送"))
                onDismiss()
            } catch {
                AppModel.shared.notify(error.localizedDescription)
                sending = false
            }
        }
    }
}

private struct PhonePlayerMoreSheet: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject private var settings = AppSettings.shared
    let onDownload: (() -> Void)?
    let onDismiss: () -> Void
    private let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationStack {
            List {
                Section(L("倍速")) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(speeds, id: \.self) { sp in
                                PhoneFilterChip(
                                    title: String(format: "%gx", sp),
                                    selected: abs(controller.rate - sp) < 0.01
                                ) {
                                    controller.setRate(sp)
                                }
                            }
                        }
                    }
                    .listRowBackground(Theme.raised)
                }

                Section(L("画面与声音")) {
                    Toggle(L("画质增强（超分辨率）"), isOn: $settings.superResolution)
                        .listRowBackground(Theme.raised)
                    Toggle(L("响度均衡"), isOn: $settings.audioLoudness)
                        .listRowBackground(Theme.raised)
                    Toggle(L("人声增强"), isOn: $settings.audioVoice)
                        .listRowBackground(Theme.raised)
                    Toggle(L("统计信息浮层"), isOn: $settings.showStats)
                        .listRowBackground(Theme.raised)
                    Toggle(L("防挡人物弹幕"), isOn: $settings.danmakuAvoidPeople)
                        .listRowBackground(Theme.raised)
                }

                Section(L("操作")) {
                    if let onDownload {
                        Button {
                            onDismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { onDownload() }
                        } label: {
                            Label(L("离线缓存视频"), systemImage: "arrow.down.circle")
                        }
                        .listRowBackground(Theme.raised)
                    }
                    if let card = AppModel.shared.nowCard {
                        Button {
                            AppModel.shared.copyLink(card)
                            onDismiss()
                        } label: {
                            Label(L("复制视频链接"), systemImage: "link")
                        }
                        .listRowBackground(Theme.raised)

                        Button {
                            Platform.openURL(card.url)
                            onDismiss()
                        } label: {
                            Label(L("在浏览器中打开"), systemImage: "safari")
                        }
                        .listRowBackground(Theme.raised)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("播放选项"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("完成"), action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
