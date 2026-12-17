#if os(iOS)
import SwiftUI

/// Root container for the dedicated iPhone UI (`Platform.isPhone == true`).
/// Completely isolated from iPad & macOS views while sharing 100% of AppModel / PlayerController / BiliAPI.
struct PhoneRootView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var detailDrag = DetailDragCoordinator.shared
    @ObservedObject private var fullscreenDrag = DetailDragCoordinator.fullscreen
    @ObservedObject private var hero = HeroTransitionCoordinator.shared
    @Namespace private var playerNS

    @State private var showSearchOverlay = false
    @State private var searchInitialText = ""
    @State private var aliveTabs: Set<PhoneTab> = [.home]
    @State private var lastRootTab: PhoneTab = .home
    @State private var rootHeight: CGFloat = 874

    enum PhoneTab: String, CaseIterable, Identifiable {
        case home, featured, live, dynamics, my
        var id: String { rawValue }

        var title: String {
            switch self {
            case .home: return L("首页")
            case .featured: return L("精选")
            case .live: return L("直播")
            case .dynamics: return L("动态")
            case .my: return L("我的")
            }
        }

        var icon: String {
            switch self {
            case .home: return "house"
            case .featured: return "flame"
            case .live: return "dot.radiowaves.left.and.right"
            case .dynamics: return "sparkles"
            case .my: return "person.crop.circle"
            }
        }

        var route: Route {
            switch self {
            case .home: return .home
            case .featured: return .featured
            case .live: return .liveHome
            case .dynamics: return .dynamics
            case .my: return .myHub
            }
        }
    }

    private var activeTab: PhoneTab? {
        switch app.route {
        case .home: return .home
        case .featured: return .featured
        case .liveHome: return .live
        case .dynamics: return .dynamics
        case .myHub: return .my
        default: return nil
        }
    }

    private var isPlayerDetailRoute: Bool {
        switch app.layoutRoute {
        case .video, .live: return true
        default: return false
        }
    }

    private var showsBottomTabBar: Bool {
        activeTab != nil && !app.immersive && !showSearchOverlay
    }

    private var showsMiniPlayer: Bool {
        !app.immersive && app.showsNowPlayingBar && app.nowPlaying != nil && app.layoutRoute != .settings && !showSearchOverlay
    }

    var body: some View {
        ZStack {
            // Root backing surface (prevents any seam behind Dynamic Island or Home Indicator)
            rootBackdrop.ignoresSafeArea()

            // Background external display video attachment when route doesn't host player
            if (extDisplay.isExternalDirectActive || extDisplay.isHandshakingExternal),
               !routeHostsPlayer,
               let activePlayer = app.nowPlaying?.player ?? app.activeLive?.player {
                VideoLayer(player: activePlayer, enablesPiP: true)
                    .frame(width: 320, height: 180)
                    .allowsHitTesting(false)
                    .opacity(0.01)
                    .onAppear { extDisplay.observe(player: activePlayer) }
                    .onChange(of: ObjectIdentifier(activePlayer)) { _, _ in
                        extDisplay.observe(player: activePlayer)
                    }
            }

            // Main content stack
            mainContentLayer
                .scaleEffect(app.immersive ? 0.96 : 1)
                .opacity(app.immersive ? 0 : 1)
                .allowsHitTesting(!app.immersive && !showSearchOverlay)
                .animation(Motion.smooth, value: app.immersive)
                .environment(\.playerNamespace, playerNS)

            // Hero transition overlay
            HeroTransitionOverlay()

            // Native full-screen Search overlay (replaces desktop FloatingLayer dropdown)
            if showSearchOverlay {
                PhoneSearchOverlay(
                    initialQuery: searchInitialText,
                    onSubmit: { query in
                        withAnimation(Motion.snappy) { showSearchOverlay = false }
                        app.submitSearch(query)
                    },
                    onDismiss: {
                        withAnimation(Motion.snappy) { showSearchOverlay = false }
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .zIndex(4)
            }

            // Fullscreen Landscape Player Overlay
            if app.immersive {
                fullscreenOverlay
                    .zIndex(5)
                    .transition(.opacity)
            }

            // External Display Cinema Remote & Dim overlays
            if extDisplay.isCinemaRemoteVisible && (app.nowPlaying != nil || app.activeLive != nil) {
                ExternalCinemaRemoteView()
                    .zIndex(15)
                    .transition(.opacity)
            }
            if extDisplay.isZeroBrightnessDimActive {
                ExternalBlackScreenDimOverlay {
                    extDisplay.send(.userToggledScreenDim(false))
                }
                .zIndex(20)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) { toastOverlay }
        .sheet(isPresented: $app.showLogin) {
            LoginView { ok in
                app.showLogin = false
                if ok { Task { await app.didLogin() } }
            }
            .phoneSheetStyle()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            if h > 0 { rootHeight = h }
        }
        .onChange(of: app.route, initial: true) { _, r in
            if let t = tabFor(r) {
                aliveTabs.insert(t)
                lastRootTab = t
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("BiliMacFocusSearch"))) { _ in
            searchInitialText = app.searchText
            withAnimation(Motion.snappy) { showSearchOverlay = true }
        }
        .statusBarHidden(app.immersive || extDisplay.isZeroBrightnessDimActive)
        .environment(\.iPadLayoutTier, .narrow)
        .environment(\.appFormFactor, app.immersive ? .phoneLandscape : .phonePortrait)
        .foregroundStyle(Theme.text)
    }

    private func tabFor(_ r: Route) -> PhoneTab? {
        switch r {
        case .home: return .home
        case .featured: return .featured
        case .liveHome: return .live
        case .dynamics: return .dynamics
        case .myHub: return .my
        default: return nil
        }
    }

    private var routeHostsPlayer: Bool {
        if app.immersive { return true }
        switch app.layoutRoute {
        case .video, .live, .featured: return true
        default: return false
        }
    }

    @ViewBuilder private var rootBackdrop: some View {
        let isDraggingVideo = detailDrag.isDragging || detailDrag.isDismissing || detailDrag.dragOffset > 0.5
        if app.immersive || app.layoutRoute == .featured {
            Color.black
        } else if isPlayerDetailRoute && !isDraggingVideo {
            VStack(spacing: 0) {
                Color.black.frame(height: 120)
                Theme.panel
            }
        } else {
            Theme.panel
        }
    }

    // MARK: - Main Layer (Tabs + Pushed Pages + Floating Dock)

    @ViewBuilder private var mainContentLayer: some View {
        Group {
            if app.route == .settings {
                PhoneSettingsView()
            } else {
                pageHost
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if showsMiniPlayer || showsBottomTabBar {
                            VStack(spacing: 6) {
                                if showsMiniPlayer, let player = app.nowPlaying {
                                    PhoneMiniPlayerBar(player: player)
                                        .transition(.opacity)
                                }
                                if showsBottomTabBar {
                                    PhoneBottomTabBar(
                                        selected: activeTab,
                                        darkGlass: app.route == .featured,
                                        unreadCount: messages.unread.total
                                    ) { tab in
                                        Haptics.selection()
                                        if app.route == tab.route, tab == .home {
                                            Task { await app.list(for: app.homeTab.key).reload() }
                                        } else {
                                            app.go(tab.route)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 2)
                            .padding(.bottom, 4)
                            .animation(detailDrag.isDismissing ? nil : Motion.smooth, value: showsMiniPlayer)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            // Left-edge swipe back on pushed pages (not on video/featured/root tabs)
            let isVideo: Bool = { if case .video = app.route { return true }; return false }()
            let canSwipeBack = (app.canBack || (app.route == .messages && messages.pane != nil))
                && !app.immersive
                && !isVideo
                && app.route != .featured
                && activeTab == nil
                && app.route != .settings
            iPadEdgeBackOverlay(enabled: canSwipeBack) {
                if app.route == .messages, messages.pane != nil {
                    withAnimation(Motion.snappy) { messages.pane = nil }
                } else {
                    app.goBack()
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var pageHost: some View {
        let isDraggingDetail = detailDrag.isDragging || detailDrag.isDismissing || detailDrag.dragOffset > 0.5
        let dragP = isDraggingDetail ? min(max(detailDrag.dragOffset / max(220, rootHeight - 240), 0), 1) : 0
        let isHeroAnimating: Bool = {
            if case .video = app.route, hero.active != nil {
                return hero.phase == .opening || hero.phase == .closing
            }
            return false
        }()
        let revealUnderlay = (isDraggingDetail || isHeroAnimating) && app.route != .home

        ZStack {
            // Keep main tab views alive so switching tabs preserves scroll position & data
            ForEach(Array(aliveTabs), id: \.self) { tab in
                let isCurrent = app.route == tab.route
                let visible = isCurrent || (revealUnderlay && tab == lastRootTab && activeTab == nil)
                tabView(for: tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(isCurrent)
                    .zIndex(isCurrent ? 1 : 0)
            }

            // Reveal the destination bottom Tab Bar smoothly behind the shrinking video player during pull-down
            if isDraggingDetail && activeTab == nil {
                VStack {
                    Spacer()
                    PhoneBottomTabBar(
                        selected: lastRootTab,
                        darkGlass: lastRootTab == .featured,
                        unreadCount: messages.unread.total
                    ) { _ in }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                    .opacity(Double(min(1, dragP * 2.6)))
                    .offset(y: (1 - min(1, dragP * 2.2)) * 22)
                }
                .allowsHitTesting(false)
                .zIndex(1.5)
            }

            // Pushed detail / secondary routes on top
            if activeTab == nil {
                let isVideoRoute: Bool = { if case .video = app.route { return true }; return false }()
                pushedView(for: app.route)
                    .id(routeIdentity(app.route))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(isVideoRoute ? .identity : .opacity)
                    .zIndex(2)
            }
        }
    }

    @ViewBuilder private func tabView(for tab: PhoneTab) -> some View {
        switch tab {
        case .home:
            PhoneHomeView(onOpenSearch: {
                searchInitialText = ""
                withAnimation(Motion.snappy) { showSearchOverlay = true }
            })
        case .featured:
            PhoneFeaturedView(feed: app.featured, actions: app.nowActions)
        case .live:
            PhoneLiveHomeView()
        case .dynamics:
            PhoneDynamicsView()
        case .my:
            PhoneMyHubView()
        }
    }

    @ViewBuilder private func pushedView(for route: Route) -> some View {
        switch route {
        case .video(let card):
            PhoneVideoDetailView(card: card)
        case .region(let id):
            PhoneRegionView(regionId: id)
        case .search(let query):
            PhoneSearchResultsView(query: query) { currentQuery in
                searchInitialText = currentQuery
                withAnimation(Motion.snappy) { showSearchOverlay = true }
            }
        case .live(let roomId):
            PhoneLiveRoomView(roomId: roomId)
        case .space(let mid):
            PhoneSpaceView(mid: mid)
        case .collection(let col):
            PhoneCollectionView(collection: col)
        case .history:
            PhoneLibraryView(kind: .history)
        case .watchLater:
            PhoneLibraryView(kind: .watchLater)
        case .favorites(let folderId):
            PhoneLibraryView(kind: .favorites(folderId))
        case .downloads:
            PhoneDownloadsView()
        case .messages:
            PhoneMessagesView()
        default:
            EmptyView()
        }
    }

    private func routeIdentity(_ r: Route) -> String {
        switch r {
        case .video(let c): return "v-\(c.bvid)-\(c.cid ?? 0)"
        case .live(let id): return "l-\(id)"
        case .space(let mid): return "s-\(mid)"
        case .region(let id): return "r-\(id)"
        case .search(let q): return "q-\(q)"
        case .collection(let c): return "c-\(c.id)"
        case .favorites(let f): return "f-\(f ?? 0)"
        default: return "\(r)"
        }
    }

    // MARK: - Fullscreen Landscape Overlay

    @ViewBuilder private var fullscreenOverlay: some View {
        let controller = app.route == .featured ? (app.featured.current ?? app.nowPlaying) : app.nowPlaying
        if let p = controller {
            GeometryReader { safeGeo in
                let safe = safeGeo.safeAreaInsets
                let totalH = max(360, safeGeo.size.height + safe.top + safe.bottom)
                let fsPullable = (app.route != .featured)
                let fsDragging = fsPullable && (fullscreenDrag.isDragging || fullscreenDrag.isDismissing || fullscreenDrag.dragOffset > 0.5)
                let progress = fsPullable ? fullscreenDrag.progress(for: totalH) : 0

                PhoneFullscreenPlayer(
                    controller: p,
                    card: app.nowCard,
                    detail: app.nowDetail,
                    actions: app.nowActions,
                    safeInsets: safe,
                    isFeatured: app.route == .featured,
                    onExit: { app.exitPlayerMode() },
                    onMinimize: app.route == .featured ? nil : { app.leaveVideos() },
                    onNext: { app.playNext() },
                    onOwnerTap: { mid in
                        app.exitPlayerMode()
                        app.go(.space(mid))
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: fsDragging ? max(12, progress * 24) : 0, style: .continuous))
                .scaleEffect(fsDragging ? (fullscreenDrag.isDismissing ? 0.88 : (1 - progress * 0.12)) : 1, anchor: .bottom)
                .offset(y: fsPullable ? fullscreenDrag.dragOffset * 0.78 : 0)
                .opacity(fsDragging && fullscreenDrag.isDismissing ? 0 : 1)
                .overlay(alignment: .top) {
                    if fsPullable && fullscreenDrag.isDragging {
                        TopPullHintPill(text: L("松手退出全屏"), isVisible: true, crossed: fullscreenDrag.crossedDetent)
                            .padding(.top, max(safe.top, 10))
                    }
                }
                .background {
                    TopPullGestureInstaller(
                        contextKind: .fullscreenPlayer,
                        enabled: fsPullable
                            && !extDisplay.isCinemaRemoteVisible
                            && !extDisplay.isZeroBrightnessDimActive
                            && !fullscreenDrag.isDismissing
                            && !app.showLogin,
                        onDrag: { dy in fullscreenDrag.updateDrag(dy) },
                        onEnd: { dy, vy in
                            if TopPullArbitration.shouldCommit(dy: Double(dy), vy: Double(vy)) {
                                Haptics.impact(.soft)
                                fullscreenDrag.reset()
                                app.exitPlayerMode()
                            } else {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    fullscreenDrag.reset()
                                }
                            }
                        }
                    )
                }
                .ignoresSafeArea()
            }
            .onDisappear { fullscreenDrag.reset() }
        }
    }

    // MARK: - Toast

    @ViewBuilder private var toastOverlay: some View {
        if let t = app.toast {
            Button {
                if app.toastAction != nil { app.runToastAction() }
            } label: {
                HStack(spacing: 8) {
                    Text(t)
                    if app.toastAction != nil {
                        Text(L("查看 ›")).foregroundStyle(Theme.pink)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.panel)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Theme.text, in: Capsule())
                .shadow(color: Theme.shadow, radius: 12, y: 4)
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Phone Bottom Tab Bar

private struct PhoneBottomTabBar: View {
    let selected: PhoneRootView.PhoneTab?
    let darkGlass: Bool
    let unreadCount: Int
    let onSelect: (PhoneRootView.PhoneTab) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PhoneRootView.PhoneTab.allCases) { tab in
                let isSelected = selected == tab
                Button { onSelect(tab) } label: {
                    VStack(spacing: 2.5) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: isSelected ? filledSymbol(tab.icon) : tab.icon)
                                .font(.system(size: 18, weight: isSelected ? .bold : .medium))
                            if tab == .my && unreadCount > 0 {
                                Circle()
                                    .fill(Theme.pink)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        .frame(height: 21)
                        Text(tab.title)
                            .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Theme.pink : (darkGlass ? .white.opacity(0.68) : Theme.text2))
                    .frame(maxWidth: .infinity)
                    .frame(height: PhoneMetrics.tabBarHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(.horizontal, 6)
        .background {
            ZStack {
                (darkGlass ? Color.black.opacity(0.55) : Theme.elevated.opacity(0.76))
                Rectangle().fill(.ultraThinMaterial)
            }
            .clipShape(Capsule())
        }
        .overlay(
            Capsule().strokeBorder(
                darkGlass ? Color.white.opacity(0.14) : Theme.text.opacity(0.10),
                lineWidth: 0.75
            )
        )
        .shadow(color: Theme.shadow.opacity(0.22), radius: 14, y: 5)
    }
}

// MARK: - Phone Floating Mini-Player

private struct PhoneMiniPlayerBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var player: PlayerController
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var dragY: CGFloat = 0

    private var displayTitle: String {
        if let t = app.nowCard?.title, !t.isEmpty { return t }
        if let t = app.nowDetail?.title, !t.isEmpty { return t }
        return L("正在播放")
    }

    private var displayOwner: String {
        if let o = app.nowCard?.owner, !o.isEmpty { return o }
        if let o = app.nowDetail?.ownerName, !o.isEmpty { return o }
        return ""
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.impact(.light)
                if extDisplay.isExternalDirectActive {
                    extDisplay.send(.userRequestedCinemaRemote)
                } else {
                    app.expandNowPlaying()
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Color.black
                        if extDisplay.isExternalDirectActive {
                            RemoteImage(url: thumbnail(app.nowCard?.cover ?? app.nowDetail?.cover, width: 200))
                                .opacity(0.65)
                            Image(systemName: "tv.and.mediabox")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Theme.pink)
                        } else {
                            VideoLayer(player: player.player, enablesPiP: false)
                        }
                    }
                    .frame(width: 56, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if !displayOwner.isEmpty {
                            Text(displayOwner)
                                .font(.system(size: 11))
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

            HStack(spacing: 4) {
                PlayPauseButton(clock: player.clock, size: 32) {
                    Haptics.impact(.light)
                    player.togglePlay()
                }
                .touchHitTarget(40)

                Button {
                    Haptics.impact(.light)
                    app.playNext()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                        .frame(width: 30, height: 30)
                        .touchHitTarget(40)
                }
                .buttonStyle(.pressable)

                Button {
                    Haptics.impact(.soft)
                    withAnimation(Motion.smooth) { app.closeNowPlaying() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 28, height: 28)
                        .touchHitTarget(40)
                }
                .buttonStyle(.pressable)
            }
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: PhoneMetrics.miniPlayerHeight)
        .background {
            ZStack {
                Theme.elevated.opacity(0.84)
                Rectangle().fill(.ultraThinMaterial)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .overlay(alignment: .bottomLeading) {
            PhoneMiniProgressLine(clock: player.clock)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Theme.text.opacity(0.11), lineWidth: 0.75)
        )
        .shadow(color: Theme.shadow.opacity(0.28), radius: 14, y: 5)
        .offset(y: dragY)
        .opacity(Double(1 - min(max(dragY, 0) / 100, 0.5)))
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { v in
                    guard v.translation.height > 0, abs(v.translation.height) > abs(v.translation.width) * 1.2 else { return }
                    dragY = v.translation.height * 0.75
                }
                .onEnded { v in
                    if dragY > 34 || v.predictedEndTranslation.height > 60 {
                        Haptics.impact(.soft)
                        withAnimation(Motion.smooth) { app.closeNowPlaying() }
                    } else {
                        withAnimation(Motion.snappy) { dragY = 0 }
                    }
                }
        )
    }
}

private struct PhoneMiniProgressLine: View {
    @ObservedObject var clock: PlaybackClock
    var body: some View {
        let frac = clock.duration > 0 ? min(max(clock.time / clock.duration, 0), 1) : 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.line.opacity(0.22))
                Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
            }
        }
        .frame(height: 2)
    }
}
#endif
