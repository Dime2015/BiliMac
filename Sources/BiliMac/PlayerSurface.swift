import Combine
import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit

final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Only draws; clicks belong to the SwiftUI controls over the picture (see SuperResLayerView).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct VideoLayer: NSViewRepresentable {
    let player: AVPlayer
    /// How far HDR may go above the interface's white (nil = system decides).
    var dynamicRange: HDRBrightness? = nil
    var enablesPiP: Bool = false
    func makeNSView(context: Context) -> PlayerLayerNSView {
        let v = PlayerLayerNSView()
        v.playerLayer.player = player
        apply(v)
        return v
    }
    func updateNSView(_ v: PlayerLayerNSView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
        apply(v)
    }
    private func apply(_ v: PlayerLayerNSView) {
        guard #available(macOS 26.0, *), let r = dynamicRange else { return }
        let want: CALayer.DynamicRange
        switch r {
        case .full, .auto: want = .high
        case .soft: want = .constrainedHigh
        case .sdr: want = .standard
        }
        if v.playerLayer.preferredDynamicRange != want { v.playerLayer.preferredDynamicRange = want }
    }
    static func dismantleNSView(_ v: PlayerLayerNSView, coordinator: ()) { v.playerLayer.player = nil }
}
#elseif os(iOS)
import AVKit
import UIKit

struct VideoLayer: View {
    let player: AVPlayer
    var dynamicRange: HDRBrightness? = nil
    var enablesPiP: Bool = false
    var aspectFill: Bool = false

    var body: some View {
        if enablesPiP {
            AVKitVideoLayer(player: player, dynamicRange: dynamicRange, aspectFill: aspectFill)
        } else {
            RawPlayerLayerView(player: player, dynamicRange: dynamicRange, enablesPiP: false, aspectFill: aspectFill)
        }
    }
}

private struct AVKitVideoLayer: UIViewControllerRepresentable {
    let player: AVPlayer
    var dynamicRange: HDRBrightness? = nil
    var aspectFill: Bool = false

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.showsPlaybackControls = false
        vc.videoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
        vc.updatesNowPlayingInfoCenter = false
        vc.allowsVideoFrameAnalysis = false
        vc.view.backgroundColor = .black
        vc.view.isUserInteractionEnabled = false
        vc.player = player
        applyDynamicRange(vc)
        PiPManager.shared.attach(playerViewController: vc)
        ExternalDisplayManager.shared.register(playerViewController: vc, player: player)
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if !ExternalDisplayManager.shared.isDetached(playerViewController: vc), vc.player !== player {
            vc.player = player
        }
        let wantGravity: AVLayerVideoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        if vc.videoGravity != wantGravity { vc.videoGravity = wantGravity }
        vc.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
        applyDynamicRange(vc)
        PiPManager.shared.attach(playerViewController: vc)
        ExternalDisplayManager.shared.register(playerViewController: vc, player: player)
    }

    private func applyDynamicRange(_ vc: AVPlayerViewController) {
        guard #available(iOS 26.0, *), let r = dynamicRange else { return }
        let want: AVDisplayDynamicRange
        switch r {
        case .full, .auto: want = .high
        case .soft: want = .constrainedHigh
        case .sdr: want = .standard
        }
        if vc.preferredDisplayDynamicRange != want {
            vc.preferredDisplayDynamicRange = want
        }
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: ()) {
        ExternalDisplayManager.shared.unregister(playerViewController: vc)
        PiPManager.shared.detachIfCurrent(vc)
        let playingExternally = (vc.player?.isExternalPlaybackActive == true) || ExternalDisplayManager.shared.isExternalDirectActive
        if !PiPManager.shared.isStartingOrActive && !playingExternally {
            vc.player = nil
        }
    }
}

private struct RawPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var dynamicRange: HDRBrightness? = nil
    var enablesPiP: Bool = false
    var aspectFill: Bool = false
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.bind(player: player, enablesPiP: enablesPiP)
        apply(v)
        return v
    }
    func updateUIView(_ v: PlayerLayerUIView, context: Context) {
        v.bind(player: player, enablesPiP: enablesPiP)
        apply(v)
    }
    private func apply(_ v: PlayerLayerUIView) {
        let wantGravity: AVLayerVideoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        if v.playerLayer.videoGravity != wantGravity { v.playerLayer.videoGravity = wantGravity }
        guard #available(iOS 26.0, *), let r = dynamicRange else { return }
        let want: CALayer.DynamicRange
        switch r {
        case .full, .auto: want = .high
        case .soft: want = .constrainedHigh
        case .sdr: want = .standard
        }
        if v.playerLayer.preferredDynamicRange != want { v.playerLayer.preferredDynamicRange = want }
    }
    static func dismantleUIView(_ v: PlayerLayerUIView, coordinator: ()) {
        ExternalDisplayManager.shared.unregister(view: v)
        v.playerLayer.player = nil
    }
}
#endif

/// Decides when the player's chrome (controls, info strip, scrims, overlays) is shown.
/// Shown while the pointer moves, while paused or buffering, while the pointer rests on the controls,
/// or while one of its menus is open; fades out together after 2.5 s of stillness during playback.
@MainActor
final class PlayerChrome: ObservableObject {
    @Published private(set) var visible = true
    var hoveringControls = false { didSet { if hoveringControls { show() } else { schedule() } } }
    var hoveringSurface = false
    private var lastActivity = Date()
    private var holdUntil = Date.distantPast
    private var task: Task<Void, Never>?
    private var playingSub: AnyCancellable?
    /// Play/pause changes count as activity (pausing shows the chrome, resuming starts the idle timer).
    weak var clock: PlaybackClock? {
        didSet {
            guard clock !== oldValue else { return }
            playingSub = clock?.$playing.dropFirst().removeDuplicates().sink { [weak self] _ in
                Task { @MainActor in self?.activity() }
            }
        }
    }

    func activity() {
        lastActivity = Date()
        show()
        schedule()
    }

    /// Keep the chrome up for at least `secs` (a new video's intro).
    func hold(_ secs: Double) {
        holdUntil = Date().addingTimeInterval(secs)
        show()
        schedule(after: secs)
    }

    func pointerLeft() {
        hoveringSurface = false
        lastActivity = .distantPast
        schedule(after: 0.5)
    }

    private func show() {
        task?.cancel()
        if !visible {
            withAnimation(Platform.isIOS ? .easeOut(duration: 0.16) : Motion.pop) { visible = true }
        }
    }

    private func schedule(after secs: Double = 2.5) {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(secs))
            guard !Task.isCancelled else { return }
            self?.evaluate()
        }
    }

    func toggleVisible() {
        if visible {
            task?.cancel()
            holdUntil = .distantPast
            withAnimation(.easeOut(duration: Platform.isIOS ? 0.22 : 0.25)) { visible = false }
        } else {
            activity()
        }
    }

    private func evaluate() {
        if Env.pinChrome { return }
        let held = holdUntil.timeIntervalSinceNow
        if held > 0 { schedule(after: held + 0.05); return }
        let mustShow = !(clock?.playing ?? false) || (clock?.waiting ?? false) || hoveringControls || FloatingCenter.shared.isOpen
        if mustShow { schedule(); return }
        guard Date().timeIntervalSince(lastActivity) >= 2.4 else { schedule(after: 0.5); return }
        withAnimation(.easeOut(duration: Platform.isIOS ? 0.26 : 0.4)) { visible = false }
        #if os(macOS)
        if hoveringSurface { NSCursor.setHiddenUntilMouseMoves(true) }
        #endif
    }
}

/// Video + danmaku + chrome. `overlay` gets whether the chrome is showing, so page-specific
/// layers (精选's title and actions) fade in step and always sit *under* the controls.
struct PlayerSurface<Overlay: View>: View {
    enum Chrome { case full, none }
    @ObservedObject var controller: PlayerController
    var chrome: Chrome = .full
    var mode: PlayerMode = .normal
    var onAppFull: (() -> Void)? = nil
    var onScreenFull: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil
    /// Room kept clear at the top (精选's title row, traffic lights), bottom (fullscreen home indicator), and right (精选's up-next column).
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    /// Optional custom backdrop behind letterboxed video (e.g., ambient blurred cover in portrait 精选).
    var backdrop: AnyView? = nil
    /// Title / channel shown at the top-left of the player (outside layout).
    var header: PlayerHeader? = nil
    /// Controls at the far top-left (the video page's back button): in the top bar, or over the picture.
    var topLeading: AnyView? = nil
    /// Controls at the far top-right (fullscreen minimize / close): in the top bar, or over the picture.
    var topTrailing: AnyView? = nil
    /// Room for the window's traffic lights at the top-left (or landscape Dynamic Island).
    var headerLeadingInset: CGFloat = 0
    /// Room for the right-side safe area (landscape Dynamic Island / rounded corners).
    var headerTrailingInset: CGFloat = 0
    /// Size the picture area to 16:9 (inline player) instead of filling the space given.
    var fitVideo = false
    /// Extra controls in the bottom bar (精选's like / coin / … buttons).
    var barAccessory: AnyView? = nil
    /// Outside layout: the header opens into a card over the picture's top-left (avatar, follow,
    /// counts, full title) while the chrome is up, and folds back into the black bar otherwise.
    var expandingHeader = false
    /// Seconds the chrome (and the header card) stays up when this surface appears.
    var introHold: Double = 0
    /// Top-right panel that comes and goes with the chrome, like the header card (精选's 接下来).
    var cornerAccessory: AnyView? = nil
    /// Pointer over the corner panel (it also keeps the chrome up).
    var onCornerHover: ((Bool) -> Void)? = nil
    /// Disabled on vertical-feed pages (精选) so vertical swipes can switch videos instead.
    var allowVerticalControlGestures: Bool = true
    var onChromeVisibleChange: ((Bool) -> Void)? = nil
    @ViewBuilder var overlay: (Bool) -> Overlay
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var phoneAspectFill = false
    @State private var screenLocked = false
    @State private var lockHintVisible = false
    @State private var zoomHintText: String?
    #endif
    @StateObject private var ui = PlayerChrome()
    @Namespace private var headerNS
    @State private var headerCardHeight: CGFloat = 0
    @State private var cornerHovered = false
    @State private var topLeadingWidth: CGFloat = 0
    @State private var topTrailingWidth: CGFloat = 0
    @State private var infoStripWidth: CGFloat = 0
    @State private var overlayStripWidths: [CGFloat] = []

    var body: some View {
        Group {
            // Full screen always uses the overlay layout: the bars fade out while you watch and come back on
            // a pointer move, a pause or a menu (the outside layout keeps them up, which isn't immersive).
            #if os(iOS)
            if !Platform.isPhone && chrome == .full && settings.chromeLayout == .outside && mode == .normal { outsideBody } else { overlayBody }
            #else
            if chrome == .full && settings.chromeLayout == .outside && mode != .screenFull { outsideBody } else { overlayBody }
            #endif
        }
        // The player is always dark, whatever the app's appearance.
        .environment(\.colorScheme, .dark)
    }

    #if os(iOS)
    private func showZoomHint(_ text: String) {
        withAnimation(Motion.snappy) { zoomHintText = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if zoomHintText == text {
                withAnimation(.easeOut(duration: 0.25)) { zoomHintText = nil }
            }
        }
    }
    #endif

    /// The pointer over the picture means it is not on the corner panel any more (the panel's own "exited" can
    /// go missing while it resizes under the pointer).
    private func cornerHover(_ inside: Bool) {
        guard cornerHovered != inside else { return }
        cornerHovered = inside
        ui.hoveringControls = inside
        onCornerHover?(inside)
    }

    /// The corner panel shares the chrome's visibility; hovering it keeps the chrome (and itself) up.
    @ViewBuilder private func corner(visible: Bool, top: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            if visible, let cornerAccessory {
                cornerAccessory
                    .background(PointerTracker { cornerHover($0) })
                    .padding(.top, top)
                    .padding(.trailing, 14)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)).combined(with: .offset(x: 8)),
                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))))
            }
        }
        .animation(visible ? .spring(response: 0.42, dampingFraction: 0.86) : .easeInOut(duration: 0.4), value: visible)
    }

    // MARK: Outside layout — nothing covers the picture, so nothing needs to hide.

    private var cardOpen: Bool { expandingHeader && header != nil && ui.visible }

    @ViewBuilder private func handshakingBadge(topInset: CGFloat) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(Theme.pink)
            Text(L("正在切换至外接显示器…"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .padding(.top, topInset + 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var outsideBody: some View {
        VStack(spacing: 0) {
            PlayerTopBar(controller: controller, leading: topLeading, header: cardOpen ? nil : header, leadingInset: headerLeadingInset,
                         showStrip: settings.infoOverlay != .off, trailing: topTrailing, ns: expandingHeader ? headerNS : nil)
            ZStack {
                Color.black
                #if os(iOS)
                let externalActive = controller.isExternalPlaybackActive || extDisplay.isExternalDirectActive
                let handshakingExternal = !externalActive && extDisplay.isHandshakingExternal
                PlayerPicture(controller: controller, mode: mode)
                if !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku {
                    DanmakuOverlay(controller: controller)
                }
                TouchPlayerGestureLayer(controller: controller, ui: ui, allowVerticalDrag: allowVerticalControlGestures) {
                    if expandingHeader || cornerAccessory != nil { ui.toggleVisible() }
                    else { controller.togglePlay() }
                }
                if externalActive {
                    Color.black
                    ExternalPlaybackOverlay(qualityText: controller.badge)
                } else if handshakingExternal {
                    handshakingBadge(topInset: 0)
                }
                #else
                PlayerPicture(controller: controller, mode: mode)
                DanmakuOverlay(controller: controller)
                PictureClickLayer(onDoubleClick: onDoubleClick ?? onAppFull) { controller.togglePlay() }
                #endif
                PhaseOverlay(controller: controller)
                PreviewOverlay(controller: controller)
                FlashView(controller: controller)
                if settings.showStats {
                    // Updates every second: in an overlay, like `InfoStrip`.
                    Color.clear
                        .overlay(alignment: .topLeading) {
                            StatsPanel(controller: controller)
                                .padding(12)
                                // Clear the expanded title card (精选) when it is showing over the picture.
                                .padding(.top, cardOpen ? headerCardHeight + 14 : 0)
                        }
                        .transition(.opacity)
                }
                overlay(true)
                InteractiveOverlay(controller: controller)
            }
            .modifier(PictureSizing(fit: fitVideo))
            .clipped()
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    ui.hoveringSurface = true
                    ui.activity()
                    cornerHover(false)
                case .ended: ui.pointerLeft()
                }
            }
            ControlsBar(controller: controller, mode: mode, onAppFull: onAppFull, onScreenFull: onScreenFull,
                        accessory: barAccessory, solid: true)
        }
        .background(Color.black)
        // Legibility scrim, then the card on top of it.
        .overlay(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 170)
                .padding(.top, 38)
                .opacity(cardOpen ? 1 : 0)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            if cardOpen, let header {
                PlayerHeaderCard(header: header, ns: headerNS)
                    .onHover { ui.hoveringControls = $0 }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerCardHeight = $0 }
                    .padding(.leading, 18).padding(.top, 38 + 14)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) { corner(visible: ui.visible, top: 38 + 14) }
        .animation(cardOpen ? .spring(response: 0.45, dampingFraction: 0.86) : .easeInOut(duration: 0.45), value: cardOpen)
        .onChange(of: mode) { _, newMode in
            #if os(iOS)
            if newMode == .normal {
                screenLocked = false
                phoneAspectFill = false
            }
            #endif
        }
        .onAppear {
            ui.clock = controller.clock
            ui.activity()
            if introHold > 0 { ui.hold(introHold) }
            onChromeVisibleChange?(ui.visible)
        }
        .onChange(of: ui.visible) { _, v in
            onChromeVisibleChange?(v)
        }
        .animation(Motion.page, value: settings.showStats)
    }

    // MARK: Overlay layout — chrome over the picture, fading out while you watch.

    private struct TopChromePlacement {
        let letterbox: CGFloat
        let fitsInLetterbox: Bool
        let barY: CGFloat
        let contentClearTop: CGFloat
    }

    private func topLetterboxHeight(in size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 0 }
        let src = controller.pictureSourceSize
        let pSize = (src.width > 0 && src.height > 0)
            ? src
            : (controller.player.currentItem?.presentationSize ?? .zero)
        let aspect = (pSize.width > 0 && pSize.height > 0) ? (pSize.width / pSize.height) : (16.0 / 9.0)
        let containerAspect = size.width / size.height
        guard aspect > containerAspect + 0.01 else { return 0 }
        return max(0, (size.height - size.width / aspect) * 0.5)
    }

    private func topChromePlacement(in size: CGSize) -> TopChromePlacement {
        let isPhoneInline = Platform.isPhone && mode == .normal
        let barHeight: CGFloat = isPhoneInline ? 34 : (Platform.isIOS ? 38 : 32)
        let letterbox = (mode != .normal) ? topLetterboxHeight(in: size) : 0
        let fitsInLetterbox = letterbox >= barHeight + 8 && topInset <= letterbox
        let minTop: CGFloat = isPhoneInline ? 4 : (Platform.isIOS ? max(10, topInset) : 6)
        let maxTop = max(topInset, Platform.isIOS ? 24 : 20)
        let barY: CGFloat
        if isPhoneInline {
            barY = topInset + 4
        } else if fitsInLetterbox {
            barY = max(topInset, min(maxTop, max(minTop, floor((letterbox - barHeight) * 0.5))))
        } else if letterbox > 0 {
            barY = max(topInset + 8, letterbox + 8)
        } else {
            barY = topInset + (Platform.isPhone ? 4 : 8)
        }
        let clearTop = max(barY + barHeight + (isPhoneInline ? 4 : 8), letterbox + 8)
        return TopChromePlacement(letterbox: letterbox, fitsInLetterbox: fitsInLetterbox, barY: barY, contentClearTop: clearTop)
    }

    @ViewBuilder private var overlayBody: some View {
        #if os(iOS)
        let locked = Platform.isPhone && mode != .normal && screenLocked
        let show = chrome == .full && ui.visible && !locked
        #else
        let show = chrome == .full && ui.visible
        #endif
        let stripShown = chrome == .full && (settings.infoOverlay == .always || (settings.infoOverlay == .auto && show))
        #if os(iOS)
        GeometryReader { g in
            let isPhoneInline = Platform.isPhone && mode == .normal
            let externalActive = controller.isExternalPlaybackActive || extDisplay.isExternalDirectActive
            let handshakingExternal = !externalActive && extDisplay.isHandshakingExternal
            let placement = topChromePlacement(in: g.size)
            let dmTop: CGFloat = {
                guard chrome == .full else { return 0 }
                if Platform.isPhone {
                    return show ? placement.contentClearTop : (mode != .normal ? max(topInset, 8) : 6)
                }
                return placement.contentClearTop
            }()
            let dmBottom: CGFloat = {
                guard chrome == .full else { return 0 }
                if Platform.isPhone {
                    return show ? (56 + bottomInset) : (mode != .normal ? max(bottomInset, 10) : 6)
                }
                return 64 + bottomInset
            }()
            ZStack {
                if let backdrop, !externalActive {
                    backdrop
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                } else {
                    Color.black
                }
                PlayerPicture(controller: controller, mode: mode, aspectFill: Platform.isPhone && mode != .normal && phoneAspectFill)
                    .frame(width: g.size.width, height: g.size.height)
                if !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku {
                    DanmakuOverlay(controller: controller, topInset: dmTop, bottomInset: dmBottom)
                        .frame(width: g.size.width, height: g.size.height)
                }
                if locked {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.2)) { lockHintVisible.toggle() }
                        }
                } else {
                    TouchPlayerGestureLayer(
                        controller: controller,
                        ui: ui,
                        allowVerticalDrag: allowVerticalControlGestures,
                        topSafeInset: max(topInset, 12),
                        horizontalSafeInset: max(headerLeadingInset, headerTrailingInset)
                    ) {
                        ui.toggleVisible()
                    }
                    .frame(width: g.size.width, height: g.size.height)
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onEnded { scale in
                                guard Platform.isPhone, mode != .normal else { return }
                                let wantFill = scale > 1.08 ? true : (scale < 0.92 ? false : phoneAspectFill)
                                if wantFill != phoneAspectFill {
                                    Haptics.impact(.light)
                                    withAnimation(Motion.snappy) { phoneAspectFill = wantFill }
                                    showZoomHint(wantFill ? L("铺满全屏") : L("原始比例"))
                                }
                            }
                    )
                }
                if externalActive {
                    Color.black
                    ExternalPlaybackOverlay(qualityText: controller.badge)
                        .frame(width: g.size.width, height: g.size.height)
                } else if handshakingExternal {
                    handshakingBadge(topInset: placement.barY)
                        .frame(width: g.size.width, height: g.size.height)
                }

                // Scrims live under every piece of chrome, never above it. Suppress top scrim when controls fit cleanly inside the black letterbox.
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: (isPhoneInline ? 56 : 112) + placement.barY)
                        .opacity((stripShown || show) && !placement.fitsInLetterbox ? 1 : 0)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                        .frame(height: (isPhoneInline ? 96 : 200) + bottomInset)
                        .opacity(show ? 1 : 0)
                }
                .frame(width: g.size.width, height: g.size.height)
                .allowsHitTesting(false)

                overlay(show)
                    .frame(width: g.size.width, height: g.size.height)
                corner(visible: show, top: placement.contentClearTop)
                    .frame(width: g.size.width, height: g.size.height, alignment: .topTrailing)
                InteractiveOverlay(controller: controller)
                    .frame(width: g.size.width, height: g.size.height)
                PhaseOverlay(controller: controller)
                    .frame(width: g.size.width, height: g.size.height)
                PreviewOverlay(controller: controller, topInset: chrome == .full ? placement.contentClearTop : 0)
                    .frame(width: g.size.width, height: g.size.height)
                FlashView(controller: controller)
                    .frame(width: g.size.width, height: g.size.height)

                if let zoomHintText {
                    Text(zoomHintText)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.7), in: Capsule())
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                if Platform.isPhone && mode != .normal && (show || (locked && lockHintVisible)) {
                    HStack {
                        Button {
                            Haptics.impact(.light)
                            withAnimation(Motion.snappy) {
                                screenLocked.toggle()
                                lockHintVisible = screenLocked
                            }
                        } label: {
                            Image(systemName: screenLocked ? "lock.fill" : "lock.open")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(screenLocked ? Theme.pink : .white)
                                .frame(width: 40, height: 40)
                                .background(.black.opacity(0.55), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                                .touchHitTarget(44)
                        }
                        .buttonStyle(.pressable)
                        .padding(.leading, max(16, headerLeadingInset + 8))
                        Spacer()
                    }
                    .frame(width: g.size.width, height: g.size.height)
                    .transition(.opacity)
                }

                if chrome == .full {
                    if settings.showStats && !locked {
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                StatsPanel(controller: controller)
                                    .padding(.leading, max(16, headerLeadingInset + 8))
                                    .padding(.top, isPhoneInline ? 8 : placement.contentClearTop)
                                    .scaleEffect(isPhoneInline ? 0.85 : 1, anchor: .topLeading)
                            }
                            .frame(width: g.size.width, height: g.size.height)
                            .transition(.opacity)
                    }

                    // Unified fixed-anchor top bar: seated cleanly inside black letterbox when available, or clearly inside video bounds.
                    HStack(alignment: .center, spacing: 8) {
                        if let topLeading {
                            topLeading
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(3)
                                .opacity(show ? 1 : 0)
                                .allowsHitTesting(show)
                        }
                        if let header {
                            PlayerHeaderView(header: header)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .clipped()
                                .opacity(show ? 1 : 0)
                                .allowsHitTesting(show && (header.onTap != nil || header.onOwnerTap != nil))
                        } else {
                            Spacer(minLength: 8)
                        }
                        if settings.infoOverlay != .off && !isPhoneInline {
                            FirstFit(widths: overlayStripWidths, height: 26) { Color.clear }
                                .frame(maxWidth: header != nil ? min(g.size.width * 0.36, 320) : min(g.size.width * 0.65, 520), alignment: .trailing)
                                .layoutPriority(2)
                                .overlay(alignment: .trailing) {
                                    InfoStrip(controller: controller, active: stripShown) { overlayStripWidths = $0 }
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .clipped()
                                }
                                .opacity(stripShown ? 1 : 0)
                                .allowsHitTesting(false)
                        }
                        if let topTrailing {
                            topTrailing
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(3)
                                .opacity(show ? 1 : 0)
                                .allowsHitTesting(show)
                        }
                    }
                    .padding(.leading, (isPhoneInline ? 6 : 12) + headerLeadingInset)
                    .padding(.trailing, (isPhoneInline ? 6 : 12) + headerTrailingInset)
                    .padding(.top, placement.barY)
                    .frame(width: g.size.width, height: g.size.height, alignment: .top)

                    ControlsBar(controller: controller, mode: mode, onAppFull: onAppFull, onScreenFull: onScreenFull,
                                accessory: barAccessory, solid: false, bottomInset: bottomInset, visible: show,
                                phoneAspectFill: $phoneAspectFill)
                        .padding(.leading, headerLeadingInset)
                        .padding(.trailing, trailingInset + headerTrailingInset)
                        .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(show)

                    Color.clear
                        .frame(height: 2)
                        .overlay {
                            if !show { MiniProgress(clock: controller.clock) }
                        }
                        .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .clipped()
        .onChange(of: mode) { _, newMode in
            #if os(iOS)
            if newMode == .normal {
                screenLocked = false
                phoneAspectFill = false
            }
            #endif
        }
        .onAppear {
            ui.clock = controller.clock
            ui.activity()
            if introHold > 0 { ui.hold(introHold) }
            onChromeVisibleChange?(ui.visible)
        }
        .onChange(of: ui.visible) { _, v in
            onChromeVisibleChange?(v)
        }
        .animation(Motion.page, value: settings.showStats)
        #else
        GeometryReader { g in
            let placement = topChromePlacement(in: g.size)
            ZStack {
                Color.black
                PlayerPicture(controller: controller, mode: mode)
                // Danmaku fly between the title / info strip and the controls, not under them.
                DanmakuOverlay(controller: controller, topInset: chrome == .full ? placement.contentClearTop : 0, bottomInset: chrome == .full ? 64 : 0)
                PictureClickLayer(onDoubleClick: onDoubleClick ?? onAppFull) {
                    controller.togglePlay()
                    ui.activity()
                }

                // Scrims live under every piece of chrome, never above it.
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 112 + placement.barY)
                        .opacity((stripShown || show) && !placement.fitsInLetterbox ? 1 : 0)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 220)
                        .opacity(show ? 1 : 0)
                }
                .allowsHitTesting(false)

                overlay(show)
                corner(visible: show, top: placement.contentClearTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                InteractiveOverlay(controller: controller)
                PhaseOverlay(controller: controller)
                PreviewOverlay(controller: controller, topInset: chrome == .full ? placement.contentClearTop : 0)
                FlashView(controller: controller)
                if chrome == .full, let topLeading {
                    topLeading
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { topLeadingWidth = $0 }
                        .padding(.leading, 10 + headerLeadingInset)
                        .padding(.top, placement.barY)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(show)
                }
                if chrome == .full, let topTrailing {
                    topTrailing
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { topTrailingWidth = $0 }
                        .padding(.trailing, 10)
                        .padding(.top, placement.barY)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(show)
                }
                if chrome == .full, let header {
                    PlayerHeaderView(header: header)
                        .padding(.leading, topLeading != nil ? (10 + headerLeadingInset + topLeadingWidth + 6) : (16 + headerLeadingInset))
                        .padding(.trailing, max(16, (topTrailing != nil && show ? topTrailingWidth + 20 : 16) + (stripShown ? infoStripWidth + 14 : 0)))
                        .padding(.top, placement.barY + 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(show && (header.onTap != nil || header.onOwnerTap != nil))
                }

                if chrome == .full {
                    if settings.showStats {
                        // Updates every second: in an overlay, like `InfoStrip`.
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                StatsPanel(controller: controller)
                                    .padding(.leading, 16)
                                    .padding(.top, placement.contentClearTop)
                            }
                            .transition(.opacity)
                    }
                    // The strip changes every second: in an overlay its ticks can't re-lay out the player, or anything
                    // laid out beside it (精选's comments, the video page) — see `InfoStrip`.
                    let trailingPad: CGFloat = (topTrailing != nil && show) ? (10 + topTrailingWidth + 8) : 16
                    let leadingReserve: CGFloat = (topLeading != nil && show)
                        ? (10 + headerLeadingInset + topLeadingWidth + (header != nil ? 170 : 12))
                        : (header != nil && show ? min(g.size.width * 0.38, 220) : 16)
                    let avail = g.size.width - leadingReserve - trailingPad
                    Group {
                        if avail >= 64 {
                            InfoStrip(controller: controller, active: stripShown)
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { infoStripWidth = $0 }
                                .frame(maxWidth: avail, alignment: .trailing)
                                .clipped()
                                .padding(.top, placement.barY + 4)
                                .padding(.trailing, trailingPad)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        } else {
                            Color.clear.frame(width: 0, height: 0).onAppear { infoStripWidth = 0 }
                        }
                    }
                    .opacity(stripShown ? 1 : 0)
                    .allowsHitTesting(false)
                    ControlsBar(controller: controller, mode: mode, onAppFull: onAppFull, onScreenFull: onScreenFull,
                                accessory: barAccessory, solid: false, visible: show)
                        .onHover { ui.hoveringControls = $0 }
                        .padding(.trailing, trailingInset)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .opacity(show ? 1 : 0)
                        .offset(y: show ? 0 : 10)
                        .allowsHitTesting(show)
                    // While the chrome rests, a hairline keeps progress visible.
                    Color.clear
                        .frame(height: 2)
                        .overlay {
                            if !show { MiniProgress(clock: controller.clock) }
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .clipped()
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                ui.hoveringSurface = true
                ui.activity()
                cornerHover(false)
            case .ended: ui.pointerLeft()
            }
        }
        .onChange(of: mode) { _, newMode in
            #if os(iOS)
            if newMode == .normal {
                screenLocked = false
                phoneAspectFill = false
            }
            #endif
        }
        .onAppear {
            ui.clock = controller.clock
            ui.activity()
            if introHold > 0 { ui.hold(introHold) }
            onChromeVisibleChange?(ui.visible)
        }
        .onChange(of: ui.visible) { _, v in
            onChromeVisibleChange?(v)
        }
        .animation(Motion.page, value: settings.showStats)
        #endif
    }
}

extension PlayerSurface where Overlay == EmptyView {
    init(controller: PlayerController, chrome: Chrome = .full, mode: PlayerMode = .normal,
         onAppFull: (() -> Void)? = nil, onScreenFull: (() -> Void)? = nil,
         onDoubleClick: (() -> Void)? = nil, topInset: CGFloat = 0, bottomInset: CGFloat = 0, trailingInset: CGFloat = 0,
         backdrop: AnyView? = nil, header: PlayerHeader? = nil, topLeading: AnyView? = nil, topTrailing: AnyView? = nil,
         headerLeadingInset: CGFloat = 0, headerTrailingInset: CGFloat = 0, fitVideo: Bool = false,
         allowVerticalControlGestures: Bool = true,
         onChromeVisibleChange: ((Bool) -> Void)? = nil) {
        self.init(controller: controller, chrome: chrome, mode: mode, onAppFull: onAppFull, onScreenFull: onScreenFull,
                  onDoubleClick: onDoubleClick, topInset: topInset, bottomInset: bottomInset, trailingInset: trailingInset,
                  backdrop: backdrop, header: header, topLeading: topLeading, topTrailing: topTrailing,
                  headerLeadingInset: headerLeadingInset, headerTrailingInset: headerTrailingInset, fitVideo: fitVideo,
                  allowVerticalControlGestures: allowVerticalControlGestures,
                  onChromeVisibleChange: onChromeVisibleChange) { _ in EmptyView() }
    }
}

struct PlayerHeader {
    let title: String
    let owner: String
    var face: URL? = nil
    var onTap: (() -> Void)? = nil
    // For the expanded card.
    var fans: Int? = nil
    var likes: Int? = nil
    /// nil = no follow button.
    var following: Bool? = nil
    var onFollow: (() -> Void)? = nil
    var onOwnerTap: (() -> Void)? = nil
    var desc: String? = nil
}

private extension View {
    @ViewBuilder func matched(_ id: String, _ ns: Namespace.ID?) -> some View {
        if let ns { matchedGeometryEffect(id: id, in: ns) } else { self }
    }
}

/// Hugs its child's intrinsic width up to `maxWidth` without stretching narrow children.
private struct CappedWidth: Layout {
    let maxWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let cap = min(proposal.width ?? maxWidth, maxWidth)
        let sz = s.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
        return CGSize(width: min(sz.width, cap), height: sz.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Avatar · channel · title — top-left, away from burned-in subtitles.
struct PlayerHeaderView: View {
    let header: PlayerHeader
    var ns: Namespace.ID? = nil

    private var counts: String? {
        let parts = [header.fans.map { Lf("%@ 粉丝", formatCount($0)) }, header.likes.map { Lf("%@ 点赞", formatCount($0)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            if let face = header.face {
                let avatar = Avatar(url: face, size: counts == nil ? 24 : 26)
                    .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                    .matched("face", ns)
                if let onOwnerTap = header.onOwnerTap {
                    Button(action: onOwnerTap) { avatar }
                        .buttonStyle(.plain)
                        .help(L("查看 UP 主主页"))
                } else {
                    avatar
                }
            }
            if !header.owner.isEmpty {
                let ownerCol = VStack(alignment: .leading, spacing: 0) {
                    let ownerText = Text(header.owner)
                        .font(.system(size: Platform.isIOS ? 13 : 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                    if let onOwnerTap = header.onOwnerTap {
                        #if os(iOS)
                        Button(action: onOwnerTap) { ownerText }
                            .buttonStyle(.plain)
                            .help(L("查看 UP 主主页"))
                            .matched("owner", ns)
                        #else
                        Button(action: onOwnerTap) { ownerText.fixedSize() }
                            .buttonStyle(.plain)
                            .help(L("查看 UP 主主页"))
                            .matched("owner", ns)
                        #endif
                    } else {
                        #if os(iOS)
                        ownerText.matched("owner", ns)
                        #else
                        ownerText.fixedSize().matched("owner", ns)
                        #endif
                    }
                    if let counts {
                        let countsText = Text(counts)
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        #if os(iOS)
                        countsText
                        #else
                        countsText.fixedSize()
                        #endif
                    }
                }
                #if os(iOS)
                CappedWidth(maxWidth: 150) { ownerCol }
                if !header.title.isEmpty {
                    Text("·")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                #else
                ownerCol
                #endif
            }
            let titleText = Text(header.title)
                .font(.system(size: Platform.isIOS ? 14 : 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .matched("title", ns)
            if let onTap = header.onTap {
                Button(action: onTap) { titleText }
                    .buttonStyle(.plain)
                    #if os(iOS)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    #endif
                    .help(L("打开视频页"))
            } else {
                titleText
                    #if os(iOS)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    #endif
            }
        }
        .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
    }
}

/// The strip above the picture: who/what on the left, technical readout on the right.
struct PlayerTopBar: View {
    @ObservedObject var controller: PlayerController
    var leading: AnyView? = nil
    let header: PlayerHeader?
    let leadingInset: CGFloat
    let showStrip: Bool
    var trailing: AnyView? = nil
    var ns: Namespace.ID? = nil
    /// Widths of the strip's forms, as it reports them.
    @State private var stripWidths: [CGFloat] = []
    var body: some View {
        HStack(spacing: 12) {
            if let leading {
                leading
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
            }
            if let header { PlayerHeaderView(header: header, ns: ns) }
            Spacer(minLength: 8)
            // The strip changes every second, so it's drawn over an empty room (a tick can't re-lay out the bar).
            // The room is the fullest form that fits, as a ViewThatFits would pick, and is offered space before the
            // title, so the title truncates rather than run under the strip.
            FirstFit(widths: showStrip ? stripWidths : [], height: 26) { Color.clear }
                .layoutPriority(1)
                .overlay(alignment: .trailing) {
                    if showStrip {
                        InfoStrip(controller: controller, plain: true, active: showStrip) { stripWidths = $0 }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .clipped()
                    }
                }
            if let trailing {
                trailing
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
            }
        }
        .padding(.leading, (leading == nil ? 14 : 6) + leadingInset)
        .padding(.trailing, trailing == nil ? 14 : 6)
        .frame(height: 38)
        .background(Color.black)
    }
}

private struct MiniProgress: View {
    @ObservedObject var clock: PlaybackClock
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(Theme.pink)
                .frame(width: clock.duration > 0 ? g.size.width * min(1, clock.time / clock.duration) : 0)
        }
        .frame(height: 2)
    }
}

struct PhaseOverlay: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject var clock: PlaybackClock
    init(controller: PlayerController) { self.controller = controller; clock = controller.clock }

    var body: some View {
        switch controller.phase {
        case .failed(let msg):
            VStack(spacing: 12) {
                Image(systemName: controller.notice == nil ? "exclamationmark.triangle" : "lock").font(.system(size: 26))
                Text(msg).multilineTextAlignment(.center).frame(maxWidth: 420).font(.system(size: 13.5))
                if let n = controller.notice {
                    // Trying again won't change a region licence or DRM; the official page is the way to watch.
                    if let u = n.url { PillButton(title: n.action, filled: true, tint: .white) { Platform.openURL(u) } }
                } else {
                    PillButton(title: L("重试"), filled: true, tint: .white) { controller.retry() }
                }
            }
            .padding(24)
        case .loading:
            ProgressView().controlSize(.large).tint(.white)
        default:
            if clock.waiting { ProgressView().tint(.white) }
        }
    }
}

/// 试看: a label at the top while the clip plays, and a curtain with the way to the full video when it ends.
struct PreviewOverlay: View {
    @ObservedObject var controller: PlayerController
    var topInset: CGFloat = 0

    var body: some View {
        if let p = controller.preview {
            if p.ended {
                ZStack {
                    Color.black.opacity(0.72)
                    VStack(spacing: 12) {
                        Image(systemName: "lock.fill").font(.system(size: 26))
                        Text(L("试看结束")).font(.system(size: 17, weight: .bold))
                        Text(p.notice.message).multilineTextAlignment(.center).frame(maxWidth: 420)
                            .font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.8))
                        HStack(spacing: 10) {
                            if let u = p.notice.url {
                                PillButton(title: p.notice.action, filled: true, tint: .white) { Platform.openURL(u) }
                            }
                            PillButton(title: L("重新试看"), tint: .white) { controller.replayPreview() }
                        }
                        .padding(.top, 4)
                    }
                    .foregroundStyle(.white)
                    .padding(24)
                }
                .transition(.opacity)
            } else {
                Text(Lf("试看 %@ · %@", formatTime(p.clip.length), p.notice.message))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(.top, topInset + 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Controls

/// Click on the picture: play / pause; double-click: full screen. A layer of its own, under every control over the
/// picture. Never put these gestures on a view that contains buttons: on macOS a container's double-click gesture
/// takes the clicks meant for the buttons inside it (in full screen the bar's 弹幕, 统计信息, … buttons paused or
/// resumed the video instead of doing their job).
struct PictureClickLayer: View {
    var onDoubleClick: (() -> Void)?
    var onClick: (() -> Void)?
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).onEnded { onDoubleClick?() }.exclusively(before: TapGesture().onEnded { onClick?() }))
    }
}

#if os(iOS)
struct TouchPlayerGestureLayer: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject var ui: PlayerChrome
    var allowVerticalDrag: Bool = true
    var topSafeInset: CGFloat = 12
    var horizontalSafeInset: CGFloat = 0
    let onSingleTap: () -> Void

    @State private var hudText: String?
    @State private var hudIcon: String?
    @State private var longPressActive = false
    @State private var sideSeekDir = 0
    @State private var sideSeekSeconds = 0

    var body: some View {
        ZStack {
            TouchPlayerGestureBridge(
                controller: controller,
                ui: ui,
                allowVerticalDrag: allowVerticalDrag,
                onSingleTap: onSingleTap,
                onHudChange: { icon, text in
                    hudIcon = icon
                    hudText = text
                },
                onSideSeekChange: { dir, secs in
                    withAnimation(Motion.snappy) {
                        sideSeekDir = dir
                        sideSeekSeconds = secs
                    }
                },
                onLongPressChange: { active in
                    withAnimation(Motion.snappy) { longPressActive = active }
                }
            )

            if sideSeekDir != 0 {
                HStack {
                    if sideSeekDir < 0 {
                        sideSeekPill(forward: false, seconds: sideSeekSeconds)
                            .transition(.scale(scale: 0.86).combined(with: .opacity))
                        Spacer()
                    } else {
                        Spacer()
                        sideSeekPill(forward: true, seconds: sideSeekSeconds)
                            .transition(.scale(scale: 0.86).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, max(42, horizontalSafeInset + 24))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }

            if longPressActive {
                HStack(spacing: 6) {
                    Image(systemName: "forward.fill").font(.system(size: 12, weight: .bold))
                    Text(L("2.0× 快进中")).font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.68), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                .padding(.top, max(Platform.isPhone ? 16 : 52, topSafeInset + 10))
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .allowsHitTesting(false)
            } else if let text = hudText, let icon = hudIcon {
                VStack(spacing: 6) {
                    Image(systemName: icon).font(.system(size: 22, weight: .semibold))
                    Text(text).font(.system(size: 13.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
                .allowsHitTesting(false)
            }
        }
        .onDisappear {
            Platform.endSystemVolumeGesture()
        }
    }

    private func sideSeekPill(forward: Bool, seconds: Int) -> some View {
        VStack(spacing: 5) {
            Image(systemName: forward ? "goforward" : "gobackward")
                .font(.system(size: 22, weight: .bold))
            Text(Lf(forward ? "+%@ 秒" : "-%@ 秒", "\(seconds)"))
                .contentTransition(.numericText())
                .font(.system(size: 13.5, weight: .bold, design: .monospaced))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.16)))
    }
}

/// Low-latency UIKit gesture recognizer layer replacing SwiftUI's ~380ms SpatialTapGesture double-tap delay.
private struct TouchPlayerGestureBridge: UIViewRepresentable {
    let controller: PlayerController
    let ui: PlayerChrome
    let allowVerticalDrag: Bool
    let onSingleTap: () -> Void
    let onHudChange: (String?, String?) -> Void
    let onSideSeekChange: (Int, Int) -> Void
    let onLongPressChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false

        let c = context.coordinator

        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        c.tapGR = tap
        view.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 44
        longPress.cancelsTouchesInView = false
        c.longPressGR = longPress
        view.addGestureRecognizer(longPress)

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.name = "bilimac.player.pan"
        pan.delegate = c
        c.panGR = pan
        view.addGestureRecognizer(pan)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum DragAxis { case none, horizontal, verticalLeft, verticalRight }

        var parent: TouchPlayerGestureBridge
        weak var tapGR: UITapGestureRecognizer?
        weak var longPressGR: UILongPressGestureRecognizer?
        weak var panGR: UIPanGestureRecognizer?

        private var pendingSingleTap: DispatchWorkItem?
        private var lastTapDate: Date = .distantPast
        private var lastTapPoint: CGPoint = .zero
        private var suppressTapUntil: Date = .distantPast
        private var seekBurstDir = 0
        private var seekBurstAccum = 0
        private var seekBurstExpiry: Date = .distantPast
        private var seekBurstResetItem: DispatchWorkItem?

        private var longPressActive = false

        private var dragAxis: DragAxis = .none
        private var dragStartPoint: CGPoint = .zero
        private var dragStartTime: Double = 0
        private var dragSeekTarget: Double?
        private var dragStartValue: CGFloat = 0

        init(parent: TouchPlayerGestureBridge) {
            self.parent = parent
        }

        func teardown() {
            pendingSingleTap?.cancel()
            pendingSingleTap = nil
            resetSeekBurst(notify: false)
            endLongPress()
            Platform.endSystemVolumeGesture()
        }

        private func resetSeekBurst(notify: Bool = true) {
            seekBurstResetItem?.cancel()
            seekBurstResetItem = nil
            let had = seekBurstDir != 0
            seekBurstDir = 0
            seekBurstAccum = 0
            seekBurstExpiry = .distantPast
            if notify && had {
                parent.onSideSeekChange(0, 0)
            }
        }

        private func scheduleSeekBurstReset() {
            seekBurstResetItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.resetSeekBurst(notify: true)
            }
            seekBurstResetItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: item)
        }

        @objc func handleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended, let view = gr.view else { return }
            let now = Date()
            guard now > suppressTapUntil, !longPressActive else { return }

            let pt = gr.location(in: view)
            let w = max(view.bounds.width, 1)
            // Balanced touch zones: outer 22% left/right for ±10s skip, generous 56% center for play/pause.
            let zoneDir = pt.x < w * 0.22 ? -1 : (pt.x > w * 0.78 ? 1 : 0)

            // Consecutive single taps in the active seek side continue accumulating (±20s, ±30s, ...).
            if zoneDir != 0 && zoneDir == seekBurstDir && now < seekBurstExpiry {
                pendingSingleTap?.cancel()
                pendingSingleTap = nil
                lastTapDate = .distantPast
                seekBurstAccum += 10
                seekBurstExpiry = now.addingTimeInterval(0.65)
                parent.controller.seek(by: Double(zoneDir * 10), showFlash: false)
                Haptics.impact(.light)
                parent.onSideSeekChange(zoneDir, seekBurstAccum)
                scheduleSeekBurstReset()
                parent.ui.activity()
                return
            }

            if zoneDir == 0 && seekBurstDir != 0 {
                resetSeekBurst()
            }

            let dt = now.timeIntervalSince(lastTapDate)
            let dist = hypot(pt.x - lastTapPoint.x, pt.y - lastTapPoint.y)

            if pendingSingleTap != nil && dt < 0.21 && dist < 56 {
                pendingSingleTap?.cancel()
                pendingSingleTap = nil
                lastTapDate = .distantPast
                if zoneDir != 0 {
                    seekBurstDir = zoneDir
                    seekBurstAccum = 10
                    seekBurstExpiry = now.addingTimeInterval(0.65)
                    parent.controller.seek(by: Double(zoneDir * 10), showFlash: false)
                    Haptics.impact(.light)
                    parent.onSideSeekChange(zoneDir, seekBurstAccum)
                    scheduleSeekBurstReset()
                } else {
                    resetSeekBurst()
                    parent.controller.togglePlay()
                    Haptics.impact(.soft)
                }
                parent.ui.activity()
            } else {
                pendingSingleTap?.cancel()
                lastTapDate = now
                lastTapPoint = pt
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingSingleTap = nil
                    guard Date() > self.suppressTapUntil, !self.longPressActive else { return }
                    self.parent.onSingleTap()
                }
                pendingSingleTap = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: item)
            }
        }

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            switch gr.state {
            case .began:
                pendingSingleTap?.cancel()
                pendingSingleTap = nil
                guard !longPressActive else { return }
                parent.controller.setTransientFastForward(true)
                longPressActive = true
                suppressTapUntil = Date().addingTimeInterval(0.35)
                Haptics.impact(.light)
                parent.onLongPressChange(true)
            case .ended, .cancelled, .failed:
                endLongPress()
            default:
                break
            }
        }

        private func endLongPress() {
            guard longPressActive else { return }
            parent.controller.setTransientFastForward(false)
            longPressActive = false
            suppressTapUntil = Date().addingTimeInterval(0.25)
            Haptics.impact(.soft)
            parent.onLongPressChange(false)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === panGR, let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return true
            }
            if longPressActive { return false }
            if !parent.allowVerticalDrag {
                let vel = pan.velocity(in: view)
                return abs(vel.x) > abs(vel.y) * 1.15
            }
            return true
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let view = gr.view else { return }
            let w = max(view.bounds.width, 1)
            let h = max(view.bounds.height, 1)

            switch gr.state {
            case .began:
                pendingSingleTap?.cancel()
                pendingSingleTap = nil
                dragStartPoint = gr.location(in: view)
                dragAxis = .none
            case .changed:
                guard !longPressActive else { return }
                let refView = view.window ?? view
                let tr = gr.translation(in: refView)
                let dx = tr.x
                let dy = tr.y
                if dragAxis == .none {
                    guard hypot(dx, dy) >= 10 else { return }
                    if abs(dx) > abs(dy) * 1.2 {
                        dragAxis = .horizontal
                        dragStartTime = parent.controller.clock.time
                    } else if abs(dy) > abs(dx) * 1.2, parent.allowVerticalDrag {
                        if dragStartPoint.x < w * 0.42 {
                            dragAxis = .verticalLeft
                            dragStartValue = Platform.screenBrightness()
                        } else if dragStartPoint.x > w * 0.58 {
                            dragAxis = .verticalRight
                            Platform.beginSystemVolumeGesture()
                            dragStartValue = Platform.isSystemVolumeAvailable
                                ? CGFloat(Platform.systemVolume())
                                : CGFloat(parent.controller.player.volume)
                        } else {
                            return
                        }
                    } else {
                        return
                    }
                    if let lp = longPressGR, lp.state == .possible {
                        lp.isEnabled = false
                        lp.isEnabled = true
                    }
                    suppressTapUntil = Date().addingTimeInterval(0.35)
                }

                switch dragAxis {
                case .horizontal:
                    let dur = max(parent.controller.clock.duration, 0)
                    guard dur > 0 else { return }
                    let span = min(max(dur * 0.25, 90), 240)
                    let target = min(max(dragStartTime + Double(dx / w) * span, 0), dur)
                    let delta = Int((target - dragStartTime).rounded())
                    dragSeekTarget = target
                    let sign = delta >= 0 ? "+\(delta)s" : "\(delta)s"
                    parent.onHudChange(delta >= 0 ? "goforward" : "gobackward", "\(formatTime(target)) / \(formatTime(dur)) · \(sign)")
                case .verticalLeft:
                    let val = min(max(dragStartValue - dy / max(h * 0.7, 180), 0.05), 1.0)
                    Platform.setScreenBrightness(val)
                    parent.onHudChange("sun.max.fill", "\(Int((val * 100).rounded()))%")
                case .verticalRight:
                    let val = Float(min(max(dragStartValue - dy / max(h * 0.7, 180), 0), 1))
                    if Platform.setSystemVolume(val) {
                        if parent.controller.player.isMuted || parent.controller.player.volume < 0.99 {
                            parent.controller.setVolume(1.0, feedback: false)
                        }
                    } else {
                        parent.controller.setVolume(val, feedback: false)
                    }
                    parent.onHudChange(val == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", "\(Int((val * 100).rounded()))%")
                case .none:
                    break
                }
            case .ended, .cancelled, .failed:
                if dragAxis == .horizontal, let target = dragSeekTarget {
                    parent.controller.seek(to: target)
                    parent.ui.activity()
                } else if dragAxis == .verticalRight {
                    Platform.endSystemVolumeGesture()
                }
                if dragAxis != .none {
                    suppressTapUntil = Date().addingTimeInterval(0.25)
                }
                dragAxis = .none
                dragSeekTarget = nil
                parent.onHudChange(nil, nil)
            default:
                break
            }
        }
    }
}
#endif

struct ChromeIcon: View {
    let icon: String
    let help: String
    var active = false
    var barCompact = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        let compactIOS = Platform.isIOS && barCompact
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: compactIOS ? 15 : (Platform.isIOS ? 16 : 15), weight: .semibold))
                .foregroundStyle(active ? Theme.pink : .white)
                .frame(width: compactIOS ? 30 : 32, height: compactIOS ? 30 : 32)
                .background(.white.opacity(hover ? 0.16 : 0), in: Circle())
                .modifier(ChromeIconHitModifier(compactIOS: compactIOS))
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct ChromeIconHitModifier: ViewModifier {
    let compactIOS: Bool
    func body(content: Content) -> some View {
        if compactIOS {
            content
                .frame(minWidth: 34, minHeight: 40)
                .contentShape(Rectangle())
        } else {
            content.touchHitTarget(44)
        }
    }
}

struct ControlsBar: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject private var settings = AppSettings.shared
    @State private var showEnhancements = false
    #if os(iOS)
    @ObservedObject private var pip = PiPManager.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @Environment(\.openWindow) private var openWindow
    @State private var showDanmakuPanel = false
    @State private var showDanmakuSend = false
    #endif
    let mode: PlayerMode
    let onAppFull: (() -> Void)?
    let onScreenFull: (() -> Void)?
    let accessory: AnyView?
    /// Solid bar under the picture (outside layout) rather than floating over it.
    let solid: Bool
    let bottomInset: CGFloat
    var visible: Bool = true
    #if os(iOS)
    var phoneAspectFill: Binding<Bool>?
    #endif

    #if os(iOS)
    init(controller: PlayerController, mode: PlayerMode, onAppFull: (() -> Void)?, onScreenFull: (() -> Void)?,
         accessory: AnyView? = nil, solid: Bool = false, bottomInset: CGFloat = 0, visible: Bool = true,
         phoneAspectFill: Binding<Bool>? = nil) {
        self.controller = controller
        self.mode = mode
        self.onAppFull = onAppFull
        self.onScreenFull = onScreenFull
        self.accessory = accessory
        self.solid = solid
        self.bottomInset = bottomInset
        self.visible = visible
        self.phoneAspectFill = phoneAspectFill
    }
    #else
    init(controller: PlayerController, mode: PlayerMode, onAppFull: (() -> Void)?, onScreenFull: (() -> Void)?,
         accessory: AnyView? = nil, solid: Bool = false, bottomInset: CGFloat = 0, visible: Bool = true) {
        self.controller = controller
        self.mode = mode
        self.onAppFull = onAppFull
        self.onScreenFull = onScreenFull
        self.accessory = accessory
        self.solid = solid
        self.bottomInset = bottomInset
        self.visible = visible
    }
    #endif

    var body: some View {
        let isPhoneInline = Platform.isPhone && mode == .normal
        VStack(spacing: isPhoneInline ? 0 : 6) {
            ControlsScrubberSlot(controller: controller, visible: visible, solid: solid, heatMode: settings.heatMode, compactInline: isPhoneInline)
            if isPhoneInline {
                #if os(iOS)
                HStack(spacing: 4) {
                    ControlsPlayPauseSlot(controller: controller, visible: visible)
                        .layoutPriority(1)
                    ControlsTimeSlot(controller: controller, visible: visible)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    QualityPicker(controller: controller, compactPhone: true)
                    ChromeIcon(icon: settings.danmakuOn ? "text.bubble.fill" : "text.bubble", help: L("弹幕 D"), active: settings.danmakuOn, barCompact: true) {
                        settings.danmakuOn.toggle()
                    }
                    PlayerOverflowButton(
                        controller: controller,
                        mode: mode,
                        level: 4,
                        showEnhancements: $showEnhancements,
                        showDanmakuPanel: $showDanmakuPanel,
                        showDanmakuSend: $showDanmakuSend,
                        phoneAspectFill: phoneAspectFill,
                        onExternalToggle: { toggleExternalOutput() }
                    )
                    if let fs = onAppFull ?? onScreenFull {
                        ChromeIcon(icon: "arrow.up.left.and.arrow.down.right", help: L("全屏"), active: false, barCompact: true, action: fs)
                    }
                }
                .frame(height: 36)
                #endif
            } else {
                HStack(spacing: Platform.isIOS ? 4 : 6) {
                    ControlsPlayPauseSlot(controller: controller, visible: visible)
                        .layoutPriority(1)
                    ControlsTimeSlot(controller: controller, visible: visible)
                        .layoutPriority(1)
                        .padding(.leading, Platform.isIOS ? 2 : 4)
                    if let accessory { accessory.padding(.leading, 12) }
                    // Narrow players step down progressively and fold secondary tools into ··· on iOS.
                    AdaptiveRow(levels: Platform.isIOS ? 7 : 5, height: Platform.isIOS ? 40 : 32) { rightControls(level: $0) }
                        .padding(.leading, Platform.isIOS ? 4 : 8)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, isPhoneInline ? 10 : 14)
        .padding(.bottom, solid ? 8 : ((isPhoneInline ? 2 : 10) + bottomInset))
        .padding(.top, solid ? 4 : (isPhoneInline ? 2 : 28))
        // No background here even when solid: an opaque bar would turn the heat curve, which pokes
        // up over the picture, black. The outside layout paints black behind the whole player.
        .contentShape(Rectangle())
        .floatingPanel(id: "bar-enhance-\(ObjectIdentifier(controller).hashValue)", isPresented: $showEnhancements, placement: .above(.trailing), phoneSheet: true) {
            EnhancementPanel(controller: controller).environment(\.colorScheme, .dark)
        }
        #if os(iOS)
        .topPullExcluded()
        .floatingPanel(id: "bar-danmaku-settings-\(ObjectIdentifier(controller).hashValue)", isPresented: $showDanmakuPanel, placement: .above(.trailing), phoneSheet: true) {
            DanmakuPanel().environment(\.colorScheme, .dark)
        }
        .floatingPanel(id: "bar-danmaku-send-\(ObjectIdentifier(controller).hashValue)", isPresented: $showDanmakuSend, placement: .above(.trailing), phoneSheet: true) {
            DanmakuComposer(controller: controller) { showDanmakuSend = false }.environment(\.colorScheme, .dark)
        }
        #endif
    }

    #if os(iOS)
    private func toggleExternalOutput() {
        extDisplay.send(.userResumedExternalOutput)
        extDisplay.send(.userRequestedCinemaRemote)
    }
    #endif

    private func rightControls(level: Int) -> some View {
        #if os(iOS)
        HStack(spacing: 4) {
            if level < 2 { EnhancementButton(controller: controller, open: $showEnhancements, active: visible).padding(.trailing, 2) }
            if level < 3 { AudioBadge(controller: controller, compact: level >= 1) }
            if level < 6 { QualityPicker(controller: controller) }
            if level < 4 { SpeedPicker(controller: controller).padding(.trailing, 2) }
            if level < 6 {
                ChromeIcon(icon: settings.danmakuOn ? "text.bubble.fill" : "text.bubble", help: L("弹幕 D"), active: settings.danmakuOn, barCompact: true) {
                    settings.danmakuOn.toggle()
                }
            }
            if level < 1 { DanmakuSettingsButton() }
            if level < 2 { DanmakuSendButton(controller: controller) }
            if level < 1 {
                ChromeIcon(icon: "chart.xyaxis.line", help: L("统计信息 I"), active: settings.showStats, barCompact: true) { settings.showStats.toggle() }
            }
            if level < 3 && (!Platform.isPhone || extDisplay.isAnyExternalDisplayConnected || extDisplay.isExternalDirectActive) {
                ChromeIcon(icon: "tv.and.mediabox", help: L("外接屏独立窗口"), active: extDisplay.isExternalDirectActive, barCompact: true) {
                    toggleExternalOutput()
                }
            }
            if level < 4 {
                AirPlayRouteButton()
                    .frame(width: 34, height: 40)
            }
            if level < 3 && pip.isPossible {
                ChromeIcon(icon: pip.isActive ? "pip.exit" : "pip.enter", help: L("画中画"), active: pip.isActive, barCompact: true) {
                    PiPManager.shared.toggle()
                }
            }
            if level >= 1 {
                PlayerOverflowButton(
                    controller: controller,
                    mode: mode,
                    level: level,
                    showEnhancements: $showEnhancements,
                    showDanmakuPanel: $showDanmakuPanel,
                    showDanmakuSend: $showDanmakuSend,
                    phoneAspectFill: phoneAspectFill,
                    onExternalToggle: { toggleExternalOutput() }
                )
            }
            if let fs = onAppFull ?? onScreenFull {
                ChromeIcon(icon: mode != .normal ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: mode != .normal ? L("退出全屏") : L("全屏"), active: mode != .normal, barCompact: true, action: fs)
            }
        }
        .fixedSize()
        #else
        HStack(spacing: 6) {
            if level < 3 { EnhancementButton(controller: controller, open: $showEnhancements, active: visible).padding(.trailing, 2) }
            AudioBadge(controller: controller, compact: level >= 3)
            QualityPicker(controller: controller)
            SpeedPicker(controller: controller).padding(.trailing, 4)
            ChromeIcon(icon: settings.danmakuOn ? "text.bubble.fill" : "text.bubble", help: L("弹幕 D"), active: settings.danmakuOn) {
                settings.danmakuOn.toggle()
            }
            if level < 4 { DanmakuSettingsButton() }
            DanmakuSendButton(controller: controller)
            if level < 2 {
                ChromeIcon(icon: "chart.xyaxis.line", help: L("统计信息 I"), active: settings.showStats) { settings.showStats.toggle() }
            }
            VolumeBar(player: controller, sliderWidth: level == 0 ? 90 : level == 1 ? 50 : 0).padding(.horizontal, 4)
            if let onAppFull {
                ChromeIcon(icon: mode == .appFull ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                           help: mode == .appFull ? L("退出应用内全屏 T") : L("应用内全屏 T"), active: mode == .appFull, action: onAppFull)
            }
            if let onScreenFull {
                ChromeIcon(icon: mode == .screenFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: mode == .screenFull ? L("退出全屏 F") : L("屏幕全屏 F"), active: mode == .screenFull, action: onScreenFull)
            }
        }
        .fixedSize()
        #endif
    }
}

#if os(iOS)
private struct PlayerOverflowButton: View {
    @ObservedObject var controller: PlayerController
    let mode: PlayerMode
    let level: Int
    @Binding var showEnhancements: Bool
    @Binding var showDanmakuPanel: Bool
    @Binding var showDanmakuSend: Bool
    var phoneAspectFill: Binding<Bool>?
    let onExternalToggle: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var pip = PiPManager.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var open = false

    var body: some View {
        ChromeIcon(icon: "ellipsis", help: L("更多"), active: open, barCompact: true) {
            withAnimation(Motion.pop) { open.toggle() }
        }
        .floatingPanel(id: "more-\(ObjectIdentifier(controller).hashValue)", isPresented: $open, placement: .above(.trailing), phoneSheet: true) {
            MenuSurface(width: Platform.isPhone ? nil : 248) {
                if level >= 4 {
                    MenuHeader(text: L("播放速度"))
                    HStack(spacing: 4) {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                            let selected = abs(Double(controller.rate) - r) < 0.01
                            Button {
                                controller.rate = Float(r)
                                open = false
                            } label: {
                                Text(String(format: "%gx", r))
                                    .font(.system(size: 12, weight: selected ? .bold : .medium, design: .monospaced))
                                    .foregroundStyle(selected ? .white : Theme.text2)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: Platform.isPhone ? 36 : 28)
                                    .background(selected ? Theme.pink : Theme.text.opacity(0.08),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    MenuDivider()
                }
                if level >= 6, let options = controller.info?.options, !options.isEmpty {
                    MenuHeader(text: L("清晰度"))
                    ForEach(options) { o in
                        MenuRow(title: o.label,
                                detail: o.available ? nil : (o.qn > 80 ? L("大会员") : L("需登录")),
                                selected: controller.video?.id == o.qn,
                                enabled: o.available) {
                            controller.setQuality(o.qn)
                            open = false
                        }
                    }
                    MenuDivider()
                }
                if level >= 6 {
                    MenuRow(title: settings.danmakuOn ? L("关闭弹幕") : L("开启弹幕"),
                            icon: settings.danmakuOn ? "text.bubble.fill" : "text.bubble",
                            selected: settings.danmakuOn) {
                        settings.danmakuOn.toggle()
                        open = false
                    }
                }
                if level >= 3, let info = controller.info, info.flac != nil || info.dolby != nil {
                    let kind = controller.audioKind
                    let dolby = kind == .dolby || (kind == .standard && (info.flac == nil || (settings.audioPref == .dolby && info.dolby != nil)))
                    let active = kind != .standard
                    MenuRow(title: dolby ? L("杜比全景声") : L("Hi-Res 无损音轨"),
                            icon: dolby ? "hifispeaker.2.fill" : "waveform",
                            selected: active) {
                        if active { settings.audioPref = .standard } else { settings.audioPref = dolby ? .dolby : .hiRes }
                        open = false
                    }
                }
                if Platform.isPhone, mode != .normal, let fill = phoneAspectFill {
                    MenuRow(title: fill.wrappedValue ? L("恢复原始比例") : L("铺满全面屏"),
                            icon: fill.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            selected: fill.wrappedValue) {
                        fill.wrappedValue.toggle()
                        open = false
                    }
                }
                MenuRow(title: L("画质与音效增强"), icon: "sparkles",
                        selected: !controller.enhancementBadges().isEmpty) {
                    open = false
                    showEnhancements = true
                }
                MenuRow(title: L("弹幕设置与屏蔽"), icon: "slider.horizontal.3") {
                    open = false
                    showDanmakuPanel = true
                }
                MenuRow(title: L("发弹幕"), icon: "square.and.pencil") {
                    open = false
                    showDanmakuSend = true
                }
                MenuRow(title: L("统计信息"), icon: "chart.xyaxis.line", selected: settings.showStats) {
                    settings.showStats.toggle()
                    open = false
                }
                if !Platform.isPhone || extDisplay.isAnyExternalDisplayConnected || extDisplay.isExternalDirectActive {
                    MenuRow(title: L("外接屏独立窗口"), icon: "tv.and.mediabox", selected: extDisplay.isExternalDirectActive) {
                        open = false
                        onExternalToggle()
                    }
                }
                if pip.isPossible {
                    MenuRow(title: L("画中画"), icon: pip.isActive ? "pip.exit" : "pip.enter", selected: pip.isActive) {
                        open = false
                        PiPManager.shared.toggle()
                    }
                }
                if level >= 4 {
                    MenuDivider()
                    HStack(spacing: 10) {
                        AirPlayRouteButton()
                            .frame(width: 34, height: 34)
                        Text("AirPlay")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                }
            }
            .environment(\.colorScheme, .dark)
        }
    }
}
#endif

/// Hi-Res 无损 / 杜比全景声 mark, shown when the video has such a track; click to switch it on or off.
private struct AudioBadge: View {
    @ObservedObject var controller: PlayerController
    var compact = false
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        if let info = controller.info, info.flac != nil || info.dolby != nil {
            let kind = controller.audioKind
            // What the badge stands for: the track playing, else the one a click would turn on.
            let dolby = kind == .dolby || (kind == .standard && (info.flac == nil || settings.audioPref == .dolby && info.dolby != nil))
            let on = kind != .standard
            Button {
                if on { settings.audioPref = .standard } else { settings.audioPref = dolby ? .dolby : .hiRes }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: dolby ? "hifispeaker.2.fill" : "waveform").font(.system(size: 11, weight: .bold))
                    if !compact { Text(dolby ? L("杜比全景声") : L("Hi-Res 无损")).font(.system(size: 12, weight: .bold)) }
                }
                .foregroundStyle(on ? Theme.pink : .white.opacity(0.5))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(.white.opacity(0.14), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.pressable)
            .help(on ? Lf("正在播放%@音轨（%@），点击切回标准音质", dolby ? L("杜比全景声") : L("Hi-Res 无损"), controller.audio.map { "\($0.codecName) \($0.bandwidth / 1000) kbps" } ?? "")
                     : Lf("这个视频有%@音轨，点击开启", dolby ? L("杜比全景声") : L("Hi-Res 无损")))
        }
    }
}

private struct PickerPill: View {
    let title: String
    var accent = false
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 3 : 5) {
            Text(title).font(.system(size: compact ? 11.5 : 12.5, weight: .bold))
            Image(systemName: "chevron.up").font(.system(size: compact ? 7 : 8, weight: .heavy)).opacity(0.7)
        }
        .foregroundStyle(accent ? Theme.pink : .white)
        .padding(.horizontal, compact ? 8 : 10)
        .frame(height: compact ? 24 : (Platform.isIOS ? 30 : 26))
        .background(.white.opacity(0.14), in: Capsule())
        .contentShape(Capsule())
        .frame(minHeight: compact ? 36 : (Platform.isIOS ? 40 : 26))
        .contentShape(Rectangle())
    }
}

struct QualityPicker: View {
    @ObservedObject var controller: PlayerController
    var compactPhone = false
    @State private var open = false
    var body: some View {
        Button { withAnimation(Motion.pop) { open.toggle() } } label: {
            PickerPill(title: (controller.video?.id ?? controller.clipQuality).map { shortQuality($0) } ?? L("画质"), accent: true, compact: compactPhone)
        }
        .buttonStyle(.pressable)
        // A single-file clip comes in one quality only.
        .disabled(controller.info == nil && controller.clipQuality != nil)
        .help(L("清晰度"))
        .floatingPanel(id: "quality-\(ObjectIdentifier(controller).hashValue)", isPresented: $open, placement: .above(.center), phoneSheet: true) {
            MenuSurface(width: Platform.isPhone ? nil : 230) {
                MenuHeader(text: controller.manualQuality ? L("清晰度 · 手动选择") : Lf("清晰度 · 按「%@」策略自动选择", "\(AppSettings.shared.qualityPreset.label)"))
                ForEach(controller.info?.options ?? []) { o in
                    MenuRow(title: o.label, detail: o.available ? nil : (o.qn > 80 ? L("大会员") : L("需登录")),
                            selected: controller.video?.id == o.qn, enabled: o.available) {
                        controller.setQuality(o.qn)
                        open = false
                    }
                }
            }
        }
    }
}

struct SpeedPicker: View {
    @ObservedObject var controller: PlayerController
    @State private var open = false
    var body: some View {
        Button { withAnimation(Motion.pop) { open.toggle() } } label: {
            PickerPill(title: controller.rate == 1 ? L("倍速") : String(format: "%gx", controller.rate))
        }
        .buttonStyle(.pressable)
        .help(L("播放速度"))
        .floatingPanel(id: "speed-\(ObjectIdentifier(controller).hashValue)", isPresented: $open, placement: .above(.center)) {
            MenuSurface(width: 150) {
                MenuHeader(text: L("播放速度"))
                // Up to 2×: above that AVPlayer only skims HLS (a key frame every few seconds, no sound).
                ForEach([2.0, 1.5, 1.25, 1.0, 0.75, 0.5], id: \.self) { r in
                    MenuRow(title: r == 1 ? L("正常") : String(format: "%gx", r), selected: abs(Double(controller.rate) - r) < 0.01) {
                        controller.rate = Float(r)
                        open = false
                    }
                }
            }
        }
    }
}

/// One compact line above the video: quality, picture, codecs, and live download speed per CDN host.
/// Its text changes every second, and a layout change inside a stack re-runs every stack above it up to the
/// window, each asking all its children for their sizes again (精选's comment rows: 40–80 ms a tick). So it is
/// only ever placed in an `.overlay`, whose content can't change the size of what it's laid over.
struct InfoStrip: View {
    @ObservedObject var controller: PlayerController
    var plain = false
    var active = true
    /// Widths of the five forms, fullest first (rounded up to 24 pt), for a bar that keeps room for the strip.
    var onWidths: (([CGFloat]) -> Void)? = nil
    @State private var widths: [CGFloat] = [0, 0, 0, 0, 0]

    var body: some View {
        if active {
            InfoStripLive(controller: controller, plain: plain, widths: $widths, onWidths: onWidths)
        } else {
            Color.clear.frame(width: 1, height: 26)
        }
    }
}

private struct InfoStripLive: View {
    @ObservedObject var controller: PlayerController
    let plain: Bool
    @Binding var widths: [CGFloat]
    let onWidths: (([CGFloat]) -> Void)?

    var body: some View {
        ActiveTimeline(active: controller.isPlaying, interval: 1) {
            if !controller.infoChips().isEmpty {
                // Show as much as fits: drop detail level by level rather than truncating with "…".
                ViewThatFits(in: .horizontal) {
                    row(controller.infoChips(compact: 0))
                    row(controller.infoChips(compact: 1))
                    row(controller.infoChips(compact: 2))
                    row(controller.infoChips(compact: 3))
                    row(controller.infoChips(compact: 4))
                    row(Array(controller.infoChips(compact: 4).prefix(1)))
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, plain ? 0 : 12).frame(height: 26)
                .background(plain ? .clear : .black.opacity(0.45), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(plain ? 0 : 0.08)))
            }
        }
        .background { if onWidths != nil && !controller.infoChips().isEmpty { probe } }
    }

    /// Every form laid out unseen when track/CDN metadata changes, to report its width (in a background: it can't change any layout).
    private var probe: some View {
        ZStack {
            ForEach(0..<5, id: \.self) { i in
                row(controller.infoChips(compact: i))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .onGeometryChange(for: CGFloat.self) {
                        ($0.size.width / 24).rounded(.up) * 24 + (plain ? 0 : 24)
                    } action: { w in
                        guard widths[i] != w else { return }
                        widths[i] = w
                        onWidths?(widths)
                    }
            }
        }
        .hidden()
    }

    private func row(_ chips: [InfoChip]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(chips.enumerated()), id: \.offset) { i, c in
                if i > 0 { Text("  ·  ").foregroundStyle(.white.opacity(0.3)) }
                Text(c.label + " ").foregroundStyle(.white.opacity(0.55))
                Text(c.value).foregroundStyle(c.accent ? Theme.pink : .white)
            }
        }
        .fixedSize()
    }
}

/// Bottom-bar pill for the enhancements: what's on (pink = working now, grey = standing by),
/// and a panel to switch each one.
struct EnhancementButton: View {
    @ObservedObject var controller: PlayerController
    @Binding var open: Bool
    var active = true

    var body: some View {
        Group {
            if active {
                EnhancementButtonLive(controller: controller, open: $open)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles").font(.system(size: 11, weight: .bold))
                    Text(L("增强")).font(.system(size: 12.5, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(.white.opacity(0.14), in: Capsule())
                .opacity(0)
            }
        }
    }
}

private struct EnhancementButtonLive: View {
    @ObservedObject var controller: PlayerController
    @Binding var open: Bool
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let needsPoll = controller.isPlaying && (settings.superResolution || settings.audioLoudness || settings.audioVoice)
        ActiveTimeline(active: needsPoll, interval: 1) {
            let badges = controller.enhancementBadges()
            Button { withAnimation(Motion.popover) { open.toggle() } } label: {
                HStack(spacing: 7) {
                    if badges.isEmpty {
                        Image(systemName: "sparkles").font(.system(size: 11, weight: .bold))
                        Text(L("增强")).font(.system(size: 12.5, weight: .bold))
                    } else {
                        ForEach(badges, id: \.icon) { b in
                            HStack(spacing: 3) {
                                Image(systemName: b.icon).font(.system(size: 11, weight: .semibold))
                                if let v = b.value { Text(v).font(.system(size: 11.5, weight: .semibold, design: .monospaced)) }
                            }
                            .foregroundStyle(b.active ? Theme.pink : .white.opacity(0.45))
                        }
                    }
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(.white.opacity(open ? 0.22 : 0.14), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.pressable)
            .help(badges.isEmpty ? L("画质与音效增强") : badges.map(\.help).joined(separator: "\n"))
        }
    }
}

private struct ControlsScrubberSlot: View {
    let controller: PlayerController
    let visible: Bool
    let solid: Bool
    let heatMode: HeatMode
    var compactInline: Bool = false

    private var slotHeight: CGFloat {
        let hitHeight: CGFloat = compactInline ? 20 : (Platform.isIOS ? 36 : 14)
        let heatHeight: CGFloat = compactInline ? 14 : 22
        return hitHeight + (!compactInline && heatMode == .always ? heatHeight + 4 : 0)
    }

    var body: some View {
        if visible {
            LiveControlsScrubber(controller: controller, clock: controller.clock, solid: solid, heatMode: heatMode, compactInline: compactInline)
        } else {
            Color.clear.frame(height: slotHeight)
        }
    }
}

private struct LiveControlsScrubber: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject var clock: PlaybackClock
    let solid: Bool
    let heatMode: HeatMode
    var compactInline: Bool = false

    var body: some View {
        Scrubber(time: clock.time, duration: clock.duration, buffered: clock.buffered, style: .player,
                 heat: controller.heat, heatMode: heatMode, pictureGap: solid ? 4 : 0,
                 compactInline: compactInline,
                 preview: { controller.previewImage(at: $0) }, onHoverStart: { controller.loadShotsIfNeeded() },
                 limit: controller.preview?.clip.length) { controller.seek(to: $0) }
    }
}

private struct ControlsPlayPauseSlot: View {
    let controller: PlayerController
    let visible: Bool

    var body: some View {
        if visible {
            LiveControlsPlayPause(controller: controller)
        } else {
            ChromeIcon(icon: "play.fill", help: "", barCompact: true) {}
                .opacity(0)
        }
    }
}

private struct LiveControlsPlayPause: View {
    @ObservedObject var controller: PlayerController

    var body: some View {
        ChromeIcon(icon: controller.isPlaying ? "pause.fill" : "play.fill", help: controller.isPlaying ? L("暂停 空格") : L("播放 空格"), barCompact: true) {
            controller.togglePlay()
        }
        .contentTransition(.symbolEffect(.replace))
    }
}

private struct ControlsTimeSlot: View {
    let controller: PlayerController
    let visible: Bool

    var body: some View {
        let total = formatTime(controller.clock.duration)
        Text(verbatim: "\(total) / \(total)")
            .hidden()
            .overlay(alignment: .leading) {
                if visible {
                    LiveControlsTime(clock: controller.clock)
                }
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct LiveControlsTime: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        let total = formatTime(clock.duration)
        Text(verbatim: "\(formatTime(clock.time)) / \(total)")
            .foregroundStyle(.white)
    }
}

struct EnhancementPanel: View {
    @ObservedObject var controller: PlayerController
    var showStatsRow = false
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let badges = Dictionary(uniqueKeysWithValues: controller.enhancementBadges().map { ($0.icon, $0) })
            let allOn = settings.superResolution && settings.audioLoudness && settings.audioVoice && settings.danmakuAvoidPeople
            MenuSurface(width: 320) {
                HStack {
                    MenuHeader(text: L("画质与音效增强"))
                    Spacer(minLength: 8)
                    Button {
                        let target = !allOn
                        settings.superResolution = target
                        settings.audioLoudness = target
                        settings.audioVoice = target
                        settings.danmakuAvoidPeople = target
                    } label: {
                        Text(allOn ? L("全部关闭") : L("全部开启"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(allOn ? Theme.text3 : Theme.pink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((allOn ? Theme.text.opacity(0.08) : Theme.pink.opacity(0.14)), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .padding(.trailing, 8)
                }
                row("sparkles", L("画质增强（超分辨率）"), badges["sparkles"], $settings.superResolution)
                row("speaker.wave.2.fill", L("响度均衡"), badges["speaker.wave.2.fill"], $settings.audioLoudness)
                row("person.wave.2.fill", L("人声增强"), badges["person.wave.2.fill"], $settings.audioVoice)
                row("person.fill.viewfinder", L("防挡人物"), badges["person.fill.viewfinder"], $settings.danmakuAvoidPeople)
                if showStatsRow {
                    MenuDivider()
                    row("chart.xyaxis.line", L("统计信息浮层"), nil, $settings.showStats)
                }
            }
        }
    }

    private func row(_ icon: String, _ title: String, _ badge: EnhancementBadge?, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(badge?.active == true ? Theme.pink : Theme.text3).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let badge {
                    let detail = badge.help.components(separatedBy: L("：")).dropFirst().joined(separator: L("："))
                    Text(detail.isEmpty ? L("工作中") : detail).font(.system(size: 11)).foregroundStyle(Theme.text3).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: on).toggleStyle(PinkToggleStyle()).labelsHidden().fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

struct Scrubber: View {
    enum Style { case player, bar }
    let time: Double
    let duration: Double
    let buffered: Double
    var style: Style = .player
    /// Danmaku-density curve drawn above the track (0…1 per bin).
    var heat: [Double] = []
    var heatMode: HeatMode = .off
    /// Gap between the top of the scrubber and the picture's bottom edge (outside layout's bar padding).
    var pictureGap: CGFloat = 0
    /// Compact iPhone inline mode: tight track height, heat curve only while scrubbing and flush on track.
    var compactInline: Bool = false
    /// Hover thumbnail for a time (YouTube-style storyboard); called when hovering starts too.
    var preview: ((Double) -> PlatformImage?)? = nil
    var onHoverStart: (() -> Void)? = nil
    /// 试看: seconds that can be played; the track after it is drawn shut.
    var limit: Double? = nil
    let onSeek: (Double) -> Void
    @State private var hoverX: CGFloat?
    @State private var dragX: CGFloat?

    private var hitHeight: CGFloat { compactInline ? 20 : (Platform.isIOS ? 36 : 14) }
    private var heatHeight: CGFloat { compactInline ? 14 : 22 }
    /// "Always" keeps room for the curve so it never covers the picture.
    private var reservesHeat: Bool { style == .player && !compactInline && heatMode == .always }

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            let midY = g.size.height - hitHeight / 2
            let frac = { (t: Double) in duration > 0 ? CGFloat(min(max(t / duration, 0), 1)) : 0 }
            let played = dragX.map { min(max($0 / w, 0), 1) } ?? frac(time)
            let loaded = frac(buffered)
            let hover = hoverX ?? (style == .player ? Env.scrubHover.map { w * $0 } : nil)
            let active = hover != nil || dragX != nil
            let trackH: CGFloat = active ? (style == .player ? 6 : 5) : (compactInline ? 3 : 4)
            let base: Color = style == .bar ? Theme.line : .white.opacity(0.25)
            let fill: Color = style == .bar ? (active ? Theme.pink : Theme.text) : Theme.pink
            let showHeat: Bool = {
                guard style == .player && !heat.isEmpty else { return false }
                if compactInline {
                    // On compact iPhone inline player, only show heat curve while actively scrubbing (or Always).
                    return heatMode == .always || (heatMode == .hover && active)
                }
                return heatMode == .always || (heatMode == .hover && (active || Platform.isIOS))
            }()
            // Sit flush right on top of the track on compact iPhone inline (no giant void gap over subtitles).
            let heatBottom = (reservesHeat || compactInline || Platform.isIOS) ? midY - 4 : -pictureGap
            ZStack(alignment: .topLeading) {
                if showHeat {
                    ZStack(alignment: .leading) {
                        HeatShape(values: heat).fill(.white.opacity(active ? 0.18 : 0.16))
                        // Clip rather than .mask: a mask over the video layer leaves the masked-out part black.
                        HeatShape(values: heat).fill(Theme.pink.opacity(0.4))
                            .frame(width: w, height: heatHeight)
                            .frame(width: w * played, alignment: .leading)
                            .clipped()
                    }
                    .frame(width: w, height: heatHeight)
                    .position(x: w / 2, y: heatBottom - heatHeight / 2)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                if let limit {
                    // The part after the 试看 is dimmer, with a mark where the clip ends.
                    let open = w * frac(limit)
                    Capsule().fill(base.opacity(0.4)).frame(width: w, height: trackH).position(x: w / 2, y: midY)
                    Capsule().fill(base).frame(width: open, height: trackH).position(x: open / 2, y: midY)
                    Rectangle().fill(.white.opacity(0.8)).frame(width: 2, height: trackH + 6).position(x: open, y: midY)
                } else {
                    Capsule().fill(base).frame(width: w, height: trackH).position(x: w / 2, y: midY)
                }
                Capsule().fill(style == .bar ? Theme.text.opacity(0.25) : .white.opacity(0.4))
                    .frame(width: w * loaded, height: trackH).position(x: w * loaded / 2, y: midY)
                Capsule().fill(fill).frame(width: w * played, height: trackH).position(x: w * played / 2, y: midY)
                if active {
                    Circle().fill(style == .bar ? Theme.text : .white).frame(width: 12, height: 12)
                        .shadow(radius: 2)
                        .position(x: w * played, y: midY)
                }
                if style == .player, let x = dragX ?? hover, duration > 0 {
                    let t = Double(min(max(x / w, 0), 1)) * duration
                    let thumb = preview?(t)
                    let width: CGFloat = thumb == nil ? 60 : (Platform.isPhone && w < 500 ? 112 : 176)
                    let thumbH: CGFloat = Platform.isPhone && w < 500 ? 63 : 99
                    VStack(spacing: 4) {
                        if let thumb {
                            Image(platformImage: thumb).resizable().aspectRatio(16 / 9, contentMode: .fill)
                                .frame(width: width, height: thumbH)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
                        }
                        Text(formatTime(t))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .fixedSize()
                    // Zero-height frame anchored at the bottom: the preview grows upward and never affects layout.
                    .frame(width: width, height: 0, alignment: .bottom)
                    .position(x: min(max(x, width / 2), w - width / 2),
                              y: (showHeat ? heatBottom - heatHeight : midY - trackH / 2) - 8)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: g.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { p in
                if case .active(let pt) = p {
                    if hoverX == nil { onHoverStart?() }
                    hoverX = pt.x
                } else { hoverX = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged {
                    if dragX == nil { onHoverStart?() }
                    dragX = $0.location.x
                }
                .onEnded { v in
                    onSeek(Double(min(max(v.location.x / w, 0), 1)) * duration)
                    dragX = nil
                })
            .onAppear {
                if style == .player, Env.scrubHover != nil { onHoverStart?() }
            }
            .animation(.easeOut(duration: 0.15), value: active)
        }
        .frame(height: hitHeight + (reservesHeat ? heatHeight + 4 : 0))
    }
}

/// Smooth area chart of `values` (0…1), filled down to the bottom edge.
struct HeatShape: Shape {
    let values: [Double]
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard values.count > 1 else { return p }
        let n = CGFloat(values.count)
        let pts = values.enumerated().map { i, v in
            CGPoint(x: r.minX + (CGFloat(i) + 0.5) / n * r.width, y: r.maxY - (1.5 + CGFloat(v) * (r.height - 1.5)))
        }
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: pts[0].y))
        p.addLine(to: pts[0])
        for i in 1..<pts.count {
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            p.addQuadCurve(to: mid, control: pts[i - 1])
        }
        p.addLine(to: pts[pts.count - 1])
        p.addLine(to: CGPoint(x: r.maxX, y: pts[pts.count - 1].y))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Stats

struct StatsPanel: View {
    @ObservedObject var controller: PlayerController
    var closable = true
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        ActiveTimeline(active: controller.isPlaying, interval: 1) {
            let s = controller.stats()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("统计信息")).font(.system(size: 12, weight: .bold))
                    Spacer()
                    if closable {
                        Button { settings.showStats = false } label: {
                            Text(Platform.isIOS ? L("关闭") : L("按 I 关闭")).font(.system(size: 11)).foregroundStyle(Theme.text3)
                                .touchHitTarget(Platform.isIOS ? 36 : 0)
                        }
                        .buttonStyle(.pressable)
                    }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                    ForEach(Array(s.rows.enumerated()), id: \.offset) { _, r in
                        GridRow {
                            Text(r.0).foregroundStyle(Color(hex: 0x8A8A8A)).gridColumnAlignment(.leading)
                            Text(r.1).foregroundStyle(r.0 == L("下载速度") ? Theme.pink : .white).textSelection(.enabled)
                        }
                    }
                }
                Sparkline(values: s.history)
                    .frame(height: 36)
                    .overlay(alignment: .topTrailing) {
                        Text(Lf("近 60 秒 · 峰值 %@", "\(formatBitrate(s.history.max() ?? 0))"))
                            .font(.system(size: 9)).foregroundStyle(Theme.text3)
                    }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
            .padding(14)
            #if os(iOS)
            .frame(maxWidth: 340, alignment: .leading)
            #else
            .frame(width: 360, alignment: .leading)
            #endif
            .background(Color(hex: 0x0A0A0A, alpha: 0.8), in: RoundedRectangle(cornerRadius: 10))
            .environment(\.colorScheme, .dark)
        }
    }
}

struct Sparkline: View {
    let values: [Double]
    var body: some View {
        Canvas { gc, size in
            guard values.count > 1, let mx = values.max(), mx > 0 else { return }
            let step = size.width / CGFloat(max(values.count - 1, 1))
            var p = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(v / mx) * (size.height - 2))
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            var fill = p
            fill.addLine(to: CGPoint(x: CGFloat(values.count - 1) * step, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            gc.fill(fill, with: .color(Theme.pink.opacity(0.16)))
            gc.stroke(p, with: .color(Theme.pink), lineWidth: 1.5)
        }
    }
}

/// Brief centre-of-picture confirmation for play/pause, seeking, volume and speed.
struct FlashView: View {
    @ObservedObject var controller: PlayerController
    @State private var shown: PlayerController.Flash?
    @State private var visible = false

    var body: some View {
        ZStack {
            if let f = shown, visible {
                VStack(spacing: 6) {
                    Image(systemName: f.icon).font(.system(size: 26, weight: .semibold))
                    if let t = f.text { Text(t).font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit() }
                }
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(.black.opacity(0.55), in: Circle())
                .transition(.scale(scale: 0.7).combined(with: .opacity))
                .id(f.id)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: controller.flash) { _, f in
            guard let f else { return }
            shown = f
            withAnimation(Motion.pop) { visible = true }
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                if shown?.id == f.id { withAnimation(.easeOut(duration: 0.25)) { visible = false } }
            }
        }
    }
}

/// Inline players size the picture 16:9 from the width; full-size players fill what they're given.
private struct PictureSizing: ViewModifier {
    let fit: Bool
    func body(content: Content) -> some View {
        if fit { content.aspectRatio(16 / 9, contentMode: .fit) }
        else { content.frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
}

/// The expanded header: avatar, channel, follow, counts and the full title, like the official app's
/// feed card. Shares geometry with the one-line header so it grows out of / folds into the black bar.
struct PlayerHeaderCard: View {
    let header: PlayerHeader
    let ns: Namespace.ID
    @State private var showDesc = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { header.onOwnerTap?() } label: {
                    Avatar(url: header.face, size: 48)
                        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                        .matchedGeometryEffect(id: "face", in: ns)
                }
                .buttonStyle(.pressable)
                .disabled(header.onOwnerTap == nil)
                .help(L("查看 UP 主主页"))
                VStack(alignment: .leading, spacing: 3) {
                    Button { header.onOwnerTap?() } label: {
                        Text(header.owner).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                            .matchedGeometryEffect(id: "owner", in: ns)
                    }
                    .buttonStyle(.plain)
                    .disabled(header.onOwnerTap == nil)
                    if let counts {
                        Text(counts).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .fixedSize()
                if let following = header.following {
                    Button { header.onFollow?() } label: {
                        Text(following ? L("已关注") : L("+ 关注"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(following ? 0.75 : 1))
                            .padding(.horizontal, 16).frame(height: 32)
                            .background(following ? Color.white.opacity(0.18) : Theme.pink.opacity(0.85),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .padding(.leading, 6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button { header.onTap?() } label: {
                    Text(header.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .matchedGeometryEffect(id: "title", in: ns)
                }
                .buttonStyle(.plain)
                .disabled(header.onTap == nil)
                .help(L("打开视频页"))
                if let d = header.desc, !d.isEmpty {
                    Button { withAnimation(Motion.pop) { showDesc.toggle() } } label: {
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                            .rotationEffect(.degrees(showDesc ? 180 : 0))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .help(L("简介"))
                }
            }
            if showDesc, let d = header.desc {
                Text(d).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8)).lineSpacing(3)
                    .lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
        .shadow(color: .black.opacity(0.55), radius: 8, y: 1)
    }

    private var counts: String? {
        let parts = [header.fans.map { Lf("%@ 粉丝", formatCount($0)) }, header.likes.map { Lf("%@ 点赞", formatCount($0)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Takes the first of `widths` that fits the width offered (the last if none does), at `height`; its content is
/// placed at that size. Keeps room for something drawn over it, the way a ViewThatFits of that thing would size.
private struct FirstFit: Layout {
    let widths: [CGFloat]
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let room = max(0, proposal.width ?? .infinity)
        let chosen = widths.first { $0 <= room } ?? min(widths.last ?? 0, room)
        return CGSize(width: chosen, height: height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: b.origin, anchor: .topLeading, proposal: ProposedViewSize(b.size)) }
    }
}
