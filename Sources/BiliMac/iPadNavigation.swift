#if os(iOS)
import SwiftUI
import UIKit

/// Responsive width class on iPadOS: portrait/Split View (< 880 pt), narrow (< 520 pt), or landscape (>= 880 pt).
enum IPadLayoutTier: Equatable {
    case narrow
    case portrait
    case landscape
}

private struct IPadLayoutTierKey: EnvironmentKey {
    static let defaultValue: IPadLayoutTier = .portrait
}

extension EnvironmentValues {
    var iPadLayoutTier: IPadLayoutTier {
        get { self[IPadLayoutTierKey.self] }
        set { self[IPadLayoutTierKey.self] = newValue }
    }
}

/// Weak reference to an anchor UIView so frame queries only happen at open/close (zero per-frame scroll work).
@MainActor
final class HeroAnchorRef {
    weak var view: UIView?

    func frame(in container: UIView?) -> CGRect? {
        guard let v = view, let win = v.window, !v.isHidden else { return nil }
        let b = v.bounds
        guard b.width > 10, b.height > 10 else { return nil }
        let target: UIView = container?.window === win ? container! : win
        let r = v.convert(b, to: target)
        guard r.width.isFinite, r.height.isFinite, r.minX.isFinite, r.minY.isFinite else { return nil }
        return r
    }

    func windowSize() -> CGSize? {
        view?.window?.bounds.size
    }

    func isVisibleInWindow() -> Bool {
        guard let v = view, let win = v.window, !v.isHidden else { return false }
        let r = v.convert(v.bounds, to: win)
        let inter = win.bounds.intersection(r)
        let area = max(r.width * r.height, 1)
        return (inter.width * inter.height) / area >= 0.2
    }
}

/// Passive layout anchor placed under source covers and the destination video player.
struct HeroAnchorView: UIViewRepresentable {
    let ref: HeroAnchorRef
    var onLayout: (() -> Void)? = nil

    final class AnchorUIView: UIView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    func makeUIView(context: Context) -> AnchorUIView {
        let v = AnchorUIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.onLayout = onLayout
        ref.view = v
        return v
    }

    func updateUIView(_ uiView: AnchorUIView, context: Context) {
        uiView.onLayout = onLayout
        if ref.view !== uiView { ref.view = uiView }
    }
}

/// Drives continuous shared-element transitions between grid covers and the video detail player on iPadOS.
@MainActor
final class HeroTransitionCoordinator: ObservableObject {
    static let shared = HeroTransitionCoordinator()

    enum Phase: Equatable { case idle, opening, open, closing }

    struct Payload {
        let bvid: String
        let coverURL: URL?
        let image: UIImage?
        let sourceAnchor: HeroAnchorRef
        let sourceFrame: CGRect
        let sourceRadius: CGFloat
        let sourceRoute: Route
        let screenSize: CGSize
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var active: Payload?
    @Published private(set) var currentFrame: CGRect = .zero
    @Published private(set) var currentRadius: CGFloat = 14
    @Published private(set) var heroOpacity: Double = 0
    @Published private(set) var detailOpacity: Double = 1
    @Published private(set) var hideDestinationPlayer: Bool = false
    @Published private(set) var hiddenSourceBvid: String? = nil
    @Published private(set) var underlayRoute: Route? = nil

    let overlayAnchor = HeroAnchorRef()

    private var generation = 0
    private var destinationAnchor: HeroAnchorRef?
    private var destinationRadius: CGFloat = 12
    private var openAnimationStarted = false
    private var openFlightComplete = false
    private var playerReadyForHandoff = false
    private var pendingTask: Task<Void, Never>?

    private init() {}

    static func bestCachedCover(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        for w in [640, 560, 480, 320, 240] {
            if let img = ImageCache.shared.cachedImage(for: thumbnail(url, width: w)) {
                return img
            }
        }
        return ImageCache.shared.cachedImage(for: url)
    }

    func openWithHero(card: VideoCard, sourceAnchor: HeroAnchorRef, sourceRadius: CGFloat, app: AppModel) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            cancel()
            app.open(card)
            return
        }
        if case .video = app.route {
            cancel()
            app.open(card)
            return
        }
        guard let container = overlayAnchor.view,
              let frame = sourceAnchor.frame(in: container),
              let winSize = sourceAnchor.windowSize() else {
            cancel()
            app.open(card)
            return
        }

        pendingTask?.cancel()
        generation += 1
        let gen = generation
        let img = Self.bestCachedCover(for: card.cover)
        let sourceRoute = app.route

        active = Payload(
            bvid: card.bvid,
            coverURL: card.cover,
            image: img,
            sourceAnchor: sourceAnchor,
            sourceFrame: frame,
            sourceRadius: sourceRadius,
            sourceRoute: sourceRoute,
            screenSize: winSize
        )
        phase = .opening
        openAnimationStarted = false
        openFlightComplete = false
        playerReadyForHandoff = false
        destinationAnchor = nil
        currentFrame = frame
        currentRadius = sourceRadius
        heroOpacity = 1
        detailOpacity = 0
        hideDestinationPlayer = true
        hiddenSourceBvid = card.bvid
        underlayRoute = sourceRoute

        app.open(card, animated: false)

        // Fallback in case the destination player anchor never mounts (e.g. unexpected route change).
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled, self.generation == gen, self.phase == .opening, !self.openAnimationStarted else { return }
            self.finishOpenImmediately(gen: gen)
        }
    }

    func registerDestination(bvid: String, anchor: HeroAnchorRef, radius: CGFloat) {
        guard active?.bvid == bvid else { return }
        destinationAnchor = anchor
        destinationRadius = radius
        guard phase == .opening, !openAnimationStarted else { return }
        let gen = generation
        guard let targetFrame = anchor.frame(in: overlayAnchor.view) else { return }

        openAnimationStarted = true
        pendingTask?.cancel()

        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen, self.phase == .opening else { return }
            let latestFrame = anchor.frame(in: self.overlayAnchor.view) ?? targetFrame
            withAnimation(.smooth(duration: 0.38)) {
                self.currentFrame = latestFrame
                self.currentRadius = radius
                self.detailOpacity = 1
            }
        }

        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(365))
            guard let self, !Task.isCancelled, self.generation == gen, self.phase == .opening else { return }
            self.openFlightComplete = true
            self.hideDestinationPlayer = false
            self.hiddenSourceBvid = nil
            self.underlayRoute = nil
            if self.playerReadyForHandoff {
                self.crossFadeOverlayOut(gen: gen)
            } else {
                // Keep the cover for up to 120ms waiting for first frame readiness, then reveal loading spinner if still buffering.
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, self.generation == gen, self.phase == .opening else { return }
                self.crossFadeOverlayOut(gen: gen)
            }
        }
    }

    func notifyPlayerReady(bvid: String) {
        guard active?.bvid == bvid else { return }
        playerReadyForHandoff = true
        if phase == .opening && openFlightComplete {
            pendingTask?.cancel()
            crossFadeOverlayOut(gen: generation)
        }
    }

    func closeWithHero(bvid: String, returnRoute: Route, onCommit: @escaping () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled,
              phase == .open,
              let payload = active,
              payload.bvid == bvid,
              payload.sourceRoute == returnRoute,
              let container = overlayAnchor.view,
              let destFrame = destinationAnchor?.frame(in: container),
              payload.sourceAnchor.isVisibleInWindow(),
              let liveSourceFrame = payload.sourceAnchor.frame(in: container),
              let curSize = destinationAnchor?.windowSize(),
              abs(curSize.width - payload.screenSize.width) <= 40,
              abs(curSize.height - payload.screenSize.height) <= 40 else {
            cancel()
            onCommit()
            return
        }

        pendingTask?.cancel()
        generation += 1
        let gen = generation

        phase = .closing
        underlayRoute = returnRoute
        hiddenSourceBvid = bvid
        currentFrame = destFrame
        currentRadius = destinationRadius
        heroOpacity = 1
        hideDestinationPlayer = true

        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen, self.phase == .closing else { return }
            withAnimation(.smooth(duration: 0.36)) {
                self.currentFrame = liveSourceFrame
                self.currentRadius = payload.sourceRadius
                self.detailOpacity = 0
            }
        }

        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(375))
            guard let self, !Task.isCancelled, self.generation == gen, self.phase == .closing else { return }
            onCommit()
            self.resetAfterClose(gen: gen)
        }
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        generation += 1
        phase = .idle
        active = nil
        destinationAnchor = nil
        openAnimationStarted = false
        openFlightComplete = false
        playerReadyForHandoff = false
        heroOpacity = 0
        detailOpacity = 1
        hideDestinationPlayer = false
        hiddenSourceBvid = nil
        underlayRoute = nil
    }

    func cancelIfRouteChanged(to r: Route) {
        if case .video(let c) = r, active?.bvid == c.bvid {
            return
        }
        if phase != .idle || active != nil {
            cancel()
        }
    }

    private func finishOpenImmediately(gen: Int) {
        guard generation == gen else { return }
        detailOpacity = 1
        hideDestinationPlayer = false
        hiddenSourceBvid = nil
        underlayRoute = nil
        heroOpacity = 0
        phase = .open
    }

    private func crossFadeOverlayOut(gen: Int) {
        guard generation == gen, phase == .opening else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            heroOpacity = 0
        }
        phase = .open
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.generation == gen, self.phase == .open else { return }
            self.heroOpacity = 0
        }
    }

    private func resetAfterClose(gen: Int) {
        guard generation == gen else { return }
        hiddenSourceBvid = nil
        heroOpacity = 0
        detailOpacity = 1
        hideDestinationPlayer = false
        underlayRoute = nil
        phase = .idle
        active = nil
        destinationAnchor = nil
        openAnimationStarted = false
        openFlightComplete = false
        playerReadyForHandoff = false
    }
}

/// Topmost GPU-composited cover layer flying between list cards and the video player on iPadOS.
struct HeroTransitionOverlay: View {
    @ObservedObject private var hero = HeroTransitionCoordinator.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)
                .background(HeroAnchorView(ref: hero.overlayAnchor))

            if hero.heroOpacity > 0.001,
               let payload = hero.active,
               hero.currentFrame.width > 1,
               hero.currentFrame.height > 1 {
                coverContent(payload)
                    .frame(width: hero.currentFrame.width, height: hero.currentFrame.height)
                    .clipShape(RoundedRectangle(cornerRadius: hero.currentRadius, style: .continuous))
                    .shadow(
                        color: .black.opacity((hero.phase == .opening || hero.phase == .closing) ? 0.34 : 0),
                        radius: 22,
                        y: 10
                    )
                    .position(x: hero.currentFrame.midX, y: hero.currentFrame.midY)
                    .opacity(hero.heroOpacity)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder private func coverContent(_ payload: HeroTransitionCoordinator.Payload) -> some View {
        if let img = payload.image {
            Image(uiImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            RemoteImage(url: thumbnail(payload.coverURL, width: 640), contentMode: .fill)
        }
    }
}

/// Hides only the source grid cover while it is lifted into `HeroTransitionOverlay`.
struct HeroSourceMaskModifier: ViewModifier {
    let bvid: String
    @ObservedObject private var hero = HeroTransitionCoordinator.shared

    func body(content: Content) -> some View {
        content.opacity(hero.hiddenSourceBvid == bvid ? 0 : 1)
    }
}

/// Floating frosted-glass bottom TabBar shown in portrait and compact Split View on iPadOS.
struct iPadTabBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var liveNow = LiveNowCenter.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @Namespace private var tabNS
    var darkGlass: Bool = false

    private var isMySection: Bool {
        switch app.layoutRoute {
        case .myHub, .history, .watchLater, .favorites, .messages, .downloads, .settings:
            return true
        default:
            return false
        }
    }

    private var activeTabKey: String {
        if app.layoutRoute == .home { return "home" }
        if app.layoutRoute == .featured { return "featured" }
        if app.layoutRoute == .dynamics { return "dynamics" }
        if app.onLivePages { return "live" }
        if isMySection { return "my" }
        return ""
    }

    var body: some View {
        let content = HStack(spacing: 4) {
            tab(id: "home", icon: "house", label: L("首页"), selected: activeTabKey == "home") {
                Haptics.selection()
                app.go(.home)
            }
            tab(id: "featured", icon: "play.rectangle", label: L("精选"), selected: activeTabKey == "featured") {
                Haptics.selection()
                app.go(.featured)
            }
            tab(id: "dynamics", icon: "dot.radiowaves.left.and.right", label: L("动态"), selected: activeTabKey == "dynamics",
                dot: liveNow.followedCount > 0) {
                Haptics.selection()
                app.go(.dynamics)
            }
            tab(id: "live", icon: "tv", label: L("直播"), selected: activeTabKey == "live") {
                Haptics.selection()
                app.go(.liveHome)
            }
            tab(id: "my", icon: "person.crop.circle", label: L("我的"), selected: activeTabKey == "my",
                badge: messages.unread.total + downloads.activeCount) {
                Haptics.selection()
                app.go(.myHub)
            }
        }
        .animation(Motion.slide, value: activeTabKey)
        .padding(.horizontal, Platform.isPhone ? 6 : 8)
        .padding(.vertical, Platform.isPhone ? 3 : 5)
        .frame(maxWidth: 490)
        .frame(height: Platform.isPhone ? 50 : 56)
        .background {
            ZStack {
                if darkGlass {
                    Capsule().fill(Color.black.opacity(0.42))
                }
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay(Capsule().strokeBorder(Theme.text.opacity(darkGlass ? 0.14 : 0.10), lineWidth: 0.75))
        .shadow(color: Theme.shadow.opacity(darkGlass ? 0.45 : 0.28), radius: 18, y: 6)

        if darkGlass {
            content.environment(\.colorScheme, .dark)
        } else {
            content
        }
    }

    private func tab(id: String, icon: String, label: String, selected: Bool, badge: Int = 0, dot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: selected ? filledSymbol(icon) : icon)
                        .contentTransition(.symbolEffect(.replace))
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 28, height: 21)
                    if badge > 0 {
                        UnreadBadge(count: badge)
                            .scaleEffect(0.72)
                            .offset(x: 10, y: -5)
                    } else if dot {
                        Circle()
                            .fill(Theme.pink)
                            .frame(width: 7, height: 7)
                            .offset(x: 4, y: -2)
                    }
                }
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(selected ? Theme.pink : (darkGlass ? Color.white.opacity(0.78) : Theme.text2))
            .frame(maxWidth: .infinity, minHeight: Platform.isPhone ? 44 : 46)
            .background {
                if selected {
                    Capsule().fill(Theme.pink.opacity(0.16))
                        .matchedGeometryEffect(id: "ipad-tab-pill", in: tabNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

/// Centered floating pill navigation bar for landscape iPadOS (replaces the Mac left IconRail).
struct iPadNavPillBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var liveNow = LiveNowCenter.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @Namespace private var pillNS
    var darkGlass: Bool = false

    private var isMySection: Bool {
        switch app.layoutRoute {
        case .myHub, .history, .watchLater, .favorites, .messages, .downloads, .settings:
            return true
        default:
            return false
        }
    }

    var body: some View {
        let bar = HStack(spacing: 2) {
            pill(id: "home", icon: "house", title: L("首页"), selected: app.layoutRoute == .home) {
                Haptics.selection()
                app.go(.home)
            }
            pill(id: "featured", icon: "play.rectangle", title: L("精选"), selected: app.layoutRoute == .featured) {
                Haptics.selection()
                app.go(.featured)
            }
            pill(id: "dynamics", icon: "dot.radiowaves.left.and.right", title: L("动态"),
                 selected: app.layoutRoute == .dynamics, dot: liveNow.followedCount > 0) {
                Haptics.selection()
                app.go(.dynamics)
            }
            pill(id: "live", icon: "tv", title: L("直播"), selected: app.onLivePages) {
                Haptics.selection()
                app.go(.liveHome)
            }
            pill(id: "my", icon: "person.crop.circle", title: L("我的"), selected: isMySection,
                 badge: messages.unread.total + downloads.activeCount) {
                Haptics.selection()
                app.go(.myHub)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(Motion.slide, value: app.layoutRoute)
        .padding(4)
        .frame(height: 40)
        .background {
            ZStack {
                if darkGlass {
                    Capsule().fill(Color.black.opacity(0.45))
                }
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay(Capsule().strokeBorder(Theme.text.opacity(darkGlass ? 0.14 : 0.10), lineWidth: 0.75))
        .shadow(color: Theme.shadow.opacity(darkGlass ? 0.45 : 0.2), radius: 12, y: 4)

        if darkGlass {
            bar.environment(\.colorScheme, .dark)
        } else {
            bar
        }
    }

    private func pill(id: String, icon: String, title: String, selected: Bool, badge: Int = 0, dot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: selected ? filledSymbol(icon) : icon)
                        .contentTransition(.symbolEffect(.replace))
                        .font(.system(size: 13.5, weight: .semibold))
                    if badge > 0 {
                        Circle()
                            .fill(Theme.pink)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: -2)
                    } else if dot {
                        Circle()
                            .fill(Theme.pink)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: -2)
                    }
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(selected ? Theme.pink : (darkGlass ? Color.white.opacity(0.78) : Theme.text2))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if selected {
                    Capsule().fill(Theme.pink.opacity(0.16))
                        .matchedGeometryEffect(id: "ipad-nav-pill", in: pillNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
    }
}

/// Top navigation bar in iPad landscape mode: Back + Brand Logo | Centered Pill Nav | Search Pill + Account.
struct iPadLandscapeTopBar: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                if app.canBack {
                    CircleIconButton(icon: "chevron.left", label: L("后退"), enabled: true) { app.goBack() }
                }
                Button { app.go(.home) } label: {
                    HStack(spacing: 8) {
                        LogoMark(size: 28)
                        Text("BiliMac")
                            .font(.system(size: 16, weight: .black))
                            .foregroundStyle(Theme.text)
                            .fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            iPadNavPillBar()
                .layoutPriority(3)

            HStack(spacing: 10) {
                SearchBox(search: app.search, maxWidth: 190)
                AccountButton()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }
}

/// Floating frosted-glass mini-player capsule replacing the legacy flat bottom dock on iPadOS.
struct iPadMiniPlayerPill: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var player: PlayerController
    @ObservedObject var actions: VideoActions
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    let wide: Bool
    @State private var dismissDragY: CGFloat = 0

    init(player: PlayerController, actions: VideoActions, wide: Bool) {
        self.player = player
        self.actions = actions
        self.wide = wide
    }

    private func openPlayer() {
        Haptics.impact(.light)
        if extDisplay.isExternalDirectActive {
            extDisplay.send(.userRequestedCinemaRemote)
        } else {
            app.expandNowPlaying()
        }
    }

    var body: some View {
        HStack(spacing: wide ? 14 : 10) {
            // Single-intent tap area: opens player / cinema remote (owner text is strictly non-interactive).
            Button { openPlayer() } label: {
                HStack(spacing: 10) {
                    if extDisplay.isExternalDirectActive {
                        ZStack {
                            Color.black
                            RemoteImage(url: thumbnail(app.nowCard?.cover, width: 240), contentMode: .fill)
                                .opacity(0.65)
                            Image(systemName: "tv.and.mediabox")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Theme.pink)
                        }
                        .frame(width: wide ? 68 : (Platform.isPhone ? 48 : 56), height: wide ? 38 : (Platform.isPhone ? 30 : 34))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        VideoLayer(player: player.player, enablesPiP: false)
                            .frame(width: wide ? 68 : (Platform.isPhone ? 48 : 56), height: wide ? 38 : (Platform.isPhone ? 30 : 34))
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    let miniTitle = (app.nowCard?.title.isEmpty == false ? app.nowCard?.title : nil) ?? app.nowDetail?.title ?? ""
                    let miniOwner = (app.nowCard?.owner.isEmpty == false ? app.nowCard?.owner : nil) ?? app.nowDetail?.ownerName ?? ""
                    VStack(alignment: .leading, spacing: 2) {
                        Text(miniTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if !miniOwner.isEmpty {
                            Text(miniOwner)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: wide ? 6 : 2) {
                if wide {
                    Button { Haptics.impact(.light); app.playPrevious() } label: {
                        Image(systemName: "backward.end.fill").font(.system(size: 15)).foregroundStyle(Theme.text2)
                    }
                    .buttonStyle(.pressable)
                    .touchHitTarget(40)
                }
                PlayPauseButton(clock: player.clock, size: 34) { Haptics.impact(.light); player.togglePlay() }
                    .touchHitTarget(42)
                Button { Haptics.impact(.light); app.playNext() } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 15)).foregroundStyle(Theme.text2)
                }
                .buttonStyle(.pressable)
                .touchHitTarget(42)
                if wide {
                    Button { actions.toggleLike() } label: {
                        Image(systemName: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .contentTransition(.symbolEffect(.replace))
                            .font(.system(size: 15))
                            .foregroundStyle(actions.relation.like ? Theme.pink : Theme.text2)
                    }
                    .buttonStyle(.pressable)
                    .touchHitTarget(40)
                    Button { Haptics.selection(); settings.danmakuOn.toggle() } label: {
                        Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                            .contentTransition(.symbolEffect(.replace))
                            .font(.system(size: 15))
                            .foregroundStyle(settings.danmakuOn ? Theme.pink : Theme.text2)
                    }
                    .buttonStyle(.pressable)
                    .touchHitTarget(40)
                }
                Button { Haptics.impact(.soft); withAnimation(Motion.smooth) { app.closeNowPlaying() } } label: {
                    Image(systemName: "xmark").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text2)
                }
                .buttonStyle(.pressable)
                .touchHitTarget(42)
            }
            .fixedSize()
        }
        .padding(.horizontal, Platform.isPhone ? 10 : 12)
        .frame(height: wide ? 58 : (Platform.isPhone ? 48 : 54))
        .frame(maxWidth: wide ? 700 : 500)
        .background {
            ZStack {
                Theme.elevated.opacity(0.68)
                Rectangle().fill(.ultraThinMaterial)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .overlay(alignment: .bottomLeading) {
            MiniPillProgress(clock: player.clock)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.text.opacity(0.10), lineWidth: 0.75))
        .shadow(color: Theme.shadow.opacity(0.28), radius: 14, y: 5)
        .offset(y: dismissDragY)
        .scaleEffect(1 - min(max(dismissDragY, 0) / 360, 0.08))
        .opacity(Double(1 - min(max(dismissDragY, 0) / 110, 0.45)))
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { v in
                    guard v.translation.height > 0, abs(v.translation.height) > abs(v.translation.width) * 1.2 else { return }
                    dismissDragY = v.translation.height * 0.75
                }
                .onEnded { v in
                    let vy = v.predictedEndTranslation.height - v.translation.height
                    if dismissDragY > 36 || (v.translation.height > 20 && vy > 48) {
                        Haptics.impact(.soft)
                        withAnimation(Motion.smooth) {
                            dismissDragY = 76
                            app.closeNowPlaying()
                        }
                    } else {
                        withAnimation(Motion.snappy) { dismissDragY = 0 }
                    }
                }
        )
    }
}

/// Isolated 2pt bottom hairline so 4Hz PlaybackClock updates never rebuild iPadMiniPlayerPill's VideoLayer.
private struct MiniPillProgress: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        let frac = clock.duration > 0 ? min(max(clock.time / clock.duration, 0), 1) : 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.line.opacity(0.25))
                Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
            }
        }
        .frame(height: 2)
    }
}

/// Compact/portrait hub for account, history, watch later, favorites, messages, downloads, quick settings, and settings.
struct MyHubPage: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @Environment(\.iPadLayoutTier) private var tier

    private var pagePadH: CGFloat { tier == .landscape ? 24 : 16 }
    private var bentoColumns: [GridItem] {
        let count = tier == .landscape ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        MainPanel {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    accountHeroCard

                    VStack(spacing: 12) {
                        LazyVGrid(columns: bentoColumns, spacing: 12) {
                            hubTile(icon: "clock", title: L("历史记录"), color: Theme.blue) { app.go(.history) }
                            hubTile(icon: "rectangle.stack.badge.play", title: L("稍后再看"), color: Theme.pink) { app.go(.watchLater) }
                            hubTile(icon: "star", title: L("收藏夹"), color: Color(hex: 0xF0A24A)) { app.go(.favorites(nil)) }
                            hubTile(icon: "arrow.down.circle", title: L("下载"), color: Color(hex: 0x8B7CFF), badge: downloads.activeCount) { app.go(.downloads) }
                        }

                        Button { app.go(.messages) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bell")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x4CC38A))
                                    .frame(width: 28)
                                Text(L("消息"))
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                Spacer()
                                UnreadBadge(count: messages.unread.total)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(Theme.text3)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }

                    quickSettingsSection

                    if app.account.loggedIn && !app.favFolders.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("收藏夹")).font(.system(size: 17, weight: .bold))
                            VStack(spacing: 0) {
                                ForEach(Array(app.favFolders.enumerated()), id: \.element.id) { idx, f in
                                    Button { app.go(.favorites(f.id)) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "star.fill").foregroundStyle(Theme.pink)
                                            Text(f.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                                            Spacer()
                                            Text(verbatim: "\(f.count)").font(.system(size: 12.5)).foregroundStyle(Theme.text3)
                                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text3)
                                        }
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 50)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.pressable)
                                    if idx < app.favFolders.count - 1 {
                                        Rectangle().fill(Theme.line.opacity(0.18)).frame(height: 1).padding(.leading, 46)
                                    }
                                }
                            }
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, pagePadH)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
    }

    private var accountHeroCard: some View {
        VStack(spacing: 0) {
            if Platform.isPhone {
                phoneAccountHeader
            } else {
                HStack(spacing: 14) {
                    if app.account.loggedIn {
                        Avatar(url: app.account.face, size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.account.name ?? "").font(.system(size: 18, weight: .bold))
                                .foregroundStyle(app.account.isVip ? Theme.pink : Theme.text)
                            HStack(spacing: 6) {
                                Text(verbatim: "LV\(app.account.level)").font(.system(size: 10, weight: .heavy))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color(hex: 0xF0A24A), in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.black)
                                if let v = app.account.vipLabel {
                                    Text(v).font(.system(size: 10, weight: .heavy))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Theme.pink, in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(Theme.onPrimary)
                                }
                                Text(Lf("硬币 %@", "\(Int(app.account.coins))")).font(.system(size: 12)).foregroundStyle(Theme.text2)
                            }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 6) {
                            if let mid = app.account.mid {
                                PillButton(title: L("个人空间"), filled: true, tint: Theme.primary) { app.go(.space(mid)) }
                            }
                            Button(L("退出登录")) { Task { await app.logout() } }
                                .buttonStyle(.pressable)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.text3)
                        }
                    } else {
                        Image(systemName: "person.crop.circle").font(.system(size: 42)).foregroundStyle(Theme.text2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("未登录")).font(.system(size: 17, weight: .bold))
                            Text(L("使用哔哩哔哩手机客户端扫码登录")).font(.system(size: 12.5)).foregroundStyle(Theme.text2)
                        }
                        Spacer(minLength: 8)
                        PillButton(title: L("扫码登录"), filled: true, tint: Theme.primary) { app.showLogin = true }
                    }
                }
                .padding(16)
            }

            Rectangle().fill(Theme.line.opacity(0.18)).frame(height: 1)

            HStack {
                Label(L("外观"), systemImage: "circle.lefthalf.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                AppearanceSwitch()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private var phoneAccountHeader: some View {
        if app.account.loggedIn {
            VStack(spacing: 12) {
                Button {
                    if let mid = app.account.mid { app.go(.space(mid)) }
                } label: {
                    HStack(spacing: 12) {
                        Avatar(url: app.account.face, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.account.name ?? "")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(app.account.isVip ? Theme.pink : Theme.text)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(verbatim: "LV\(app.account.level)").font(.system(size: 10, weight: .heavy))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color(hex: 0xF0A24A), in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.black)
                                if let v = app.account.vipLabel {
                                    Text(v).font(.system(size: 10, weight: .heavy))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Theme.pink, in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(Theme.onPrimary)
                                        .lineLimit(1)
                                }
                                Text(Lf("硬币 %@", "\(Int(app.account.coins))"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.text2)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.text3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle").font(.system(size: 38)).foregroundStyle(Theme.text2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("未登录")).font(.system(size: 16, weight: .bold))
                        Text(L("支持网页登录或保存二维码扫码登录")).font(.system(size: 12.5)).foregroundStyle(Theme.text2).lineLimit(2)
                    }
                }
                PillButton(title: L("登录账号"), filled: true, tint: Theme.primary) { app.showLogin = true }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    private var quickSettingsSection: some View {
        let extSub = extDisplay.isExternalDirectActive
            ? L("已连接外接屏")
            : (Platform.isPhone ? L("通过 USB-C 外接屏时独立输出") : L("合盖仍可继续播放"))
        let profileCount = settings.displayAudioProfiles.count
        let routeDetail = profileCount > 0 ? Lf("%@ 条规则", "\(profileCount)") : L("未配置")

        return VStack(alignment: .leading, spacing: 10) {
            Text(L("快捷设置")).font(.system(size: 17, weight: .bold))
            VStack(spacing: 0) {
                if !Platform.isPhone {
                    toggleRow(icon: "tv.and.mediabox", color: Theme.pink, title: L("外接显示器独立视频流"), subtitle: extSub, isOn: $settings.externalDisplayNativeStream)
                    rowDivider
                    navRow(icon: "airplayaudio", color: Theme.blue, title: L("显示器音频路由"), detail: routeDetail) {
                        app.settingsFocus = "外接显示器与后台"
                        app.go(.settings)
                    }
                    rowDivider
                } else {
                    navRow(icon: "square.grid.2x2", color: Theme.pink, title: L("首页视频布局"), detail: settings.phoneFeedLayout.label) {
                        settings.phoneFeedLayout = settings.phoneFeedLayout == .twoColumn ? .singleColumn : .twoColumn
                    }
                    rowDivider
                }
                toggleRow(icon: "sparkles", color: Color(hex: 0xF0A24A), title: L("画质增强（超分辨率）"), subtitle: nil, isOn: $settings.superResolution)
                rowDivider
                toggleRow(icon: "speaker.wave.2.fill", color: Color(hex: 0x4CC38A), title: L("响度均衡"), subtitle: nil, isOn: $settings.audioLoudness)
                rowDivider
                toggleRow(icon: "person.wave.2.fill", color: Color(hex: 0x8B7CFF), title: L("人声增强"), subtitle: nil, isOn: $settings.audioVoice)
                rowDivider
                toggleRow(icon: "person.fill.viewfinder", color: Theme.pink, title: L("防挡人物"), subtitle: nil, isOn: $settings.danmakuAvoidPeople)
                rowDivider
                navRow(icon: "gearshape", color: Theme.text2, title: L("全部设置"), detail: nil) {
                    app.go(.settings)
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var rowDivider: some View {
        Rectangle().fill(Theme.line.opacity(0.18)).frame(height: 1).padding(.leading, 52)
    }

    private func toggleRow(icon: String, color: Color, title: String, subtitle: String?, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .toggleStyle(PinkToggleStyle())
                .labelsHidden()
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 54)
    }

    private func navRow(icon: String, color: Color, title: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 28, height: 28)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.text2)
                }
                Image(systemName: "chevron.right").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func hubTile(icon: String, title: String, color: Color, badge: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 30)
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                UnreadBadge(count: badge)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 58)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

/// Native iPadOS left-edge swipe-back gesture with floating back chevron indicator.
struct iPadEdgeBackOverlay: View {
    let enabled: Bool
    let onBack: () -> Void

    @State private var dragX: CGFloat = 0
    @State private var active = false
    @State private var crossed = false

    private var progress: CGFloat {
        min(max(dragX / 72, 0), 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            EdgeBackBridgeView(enabled: enabled) { dx, ended, vx in
                if ended {
                    let trigger = dx >= 72 || vx >= 500
                    withAnimation(Motion.snappy) {
                        dragX = 0
                        active = false
                    }
                    crossed = false
                    if trigger {
                        Haptics.impact(.light)
                        onBack()
                    }
                } else {
                    active = true
                    dragX = max(0, dx)
                    let nowCrossed = dx >= 72
                    if nowCrossed != crossed {
                        crossed = nowCrossed
                        if nowCrossed { Haptics.impact(.light) }
                    }
                }
            }
            .frame(width: 24)
            .frame(maxHeight: .infinity)
            .allowsHitTesting(enabled)

            if active || dragX > 1 {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 40, height: 40)
                    .overlay {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(crossed ? Theme.pink : Theme.text)
                    }
                    .overlay(Circle().strokeBorder(Theme.text.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: Theme.shadow.opacity(0.35), radius: 12, y: 4)
                    .scaleEffect(0.74 + 0.26 * progress)
                    .opacity(Double(min(progress * 1.6, 1)))
                    .offset(x: -18 + min(dragX * 0.38, 34))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 72, alignment: .leading)
        .frame(maxHeight: .infinity)
    }
}

private struct EdgeBackBridgeView: UIViewRepresentable {
    let enabled: Bool
    let onEvent: (CGFloat, Bool, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let edge = UIScreenEdgePanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        edge.edges = .left
        edge.cancelsTouchesInView = false
        edge.delegate = context.coordinator
        context.coordinator.edgeGR = edge
        v.addGestureRecognizer(edge)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        uiView.isUserInteractionEnabled = enabled
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: EdgeBackBridgeView
        weak var edgeGR: UIScreenEdgePanGestureRecognizer?

        init(parent: EdgeBackBridgeView) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled, let edge = gestureRecognizer as? UIScreenEdgePanGestureRecognizer, let view = edge.view else { return false }
            let vel = edge.velocity(in: view.window ?? view)
            return vel.x > 0 && abs(vel.x) > abs(vel.y) * 1.15
        }

        @objc func handle(_ gr: UIScreenEdgePanGestureRecognizer) {
            let ref = gr.view?.window ?? gr.view
            let dx = gr.translation(in: ref).x
            let vx = gr.velocity(in: ref).x
            switch gr.state {
            case .began, .changed:
                parent.onEvent(dx, false, vx)
            case .ended:
                parent.onEvent(dx, true, vx)
            case .cancelled, .failed:
                parent.onEvent(0, true, 0)
            default:
                break
            }
        }
    }
}
#endif
