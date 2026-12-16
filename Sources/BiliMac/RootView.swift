import SwiftUI
#if canImport(BiliMacState)
import BiliMacState
#endif
#if os(macOS)
import AppKit
#endif

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @ObservedObject private var fullscreenDrag = DetailDragCoordinator.fullscreen
    #endif
    @Namespace private var playerNS
    /// Narrow window (macOS) or compact/portrait width (iPadOS < 880 pt).
    @State private var compact = Platform.isPhone
    #if os(iOS)
    @State private var iPadTier: IPadLayoutTier = Platform.isPhone ? .narrow : .portrait
    @State private var formFactor: AppFormFactor = Platform.isPhone ? .phonePortrait : .pad
    @State private var rootHeight: CGFloat = 844
    #endif
    static let minSize = CGSize(width: 960, height: 620)

    /// 应用内全屏 / 屏幕全屏: the playing video fills the window.
    @ViewBuilder private func fullPlayerView(safeInsets: EdgeInsets) -> some View {
        if app.route == .featured && !Platform.isPhone {
            FeaturedView(feed: app.featured, actions: app.nowActions, fullBleed: true)
        } else if let p = (app.route == .featured ? (app.featured.current ?? app.nowPlaying) : app.nowPlaying) {
            #if os(macOS)
            let topInset: CGFloat = app.playerMode == .appFull ? 22 : 0
            let leadingInset: CGFloat = app.playerMode == .appFull ? 64 : 0
            let trailingInset: CGFloat = 0
            let bottomInset: CGFloat = 0
            let topLeading: AnyView? = nil
            let topTrailing: AnyView? = nil
            #else
            let isPhone = Platform.isPhone
            let topInset: CGFloat = isPhone ? max(safeInsets.top, 10) : max(safeInsets.top, 24)
            let leadingInset: CGFloat = isPhone ? max(safeInsets.leading, 14) : safeInsets.leading
            let trailingInset: CGFloat = isPhone ? max(safeInsets.trailing, 14) : safeInsets.trailing
            let bottomInset: CGFloat = isPhone ? max(safeInsets.bottom, 12) : max(safeInsets.bottom, 20)
            let topLeading: AnyView? = AnyView(
                ChromeIcon(icon: "chevron.backward", help: L("退出全屏"), barCompact: true) {
                    app.exitPlayerMode()
                }
            )
            let topTrailing: AnyView? = AnyView(
                HStack(spacing: 4) {
                    if app.route != .featured {
                        ChromeIcon(icon: "chevron.down", help: L("缩到底栏继续播放"), barCompact: true) {
                            app.leaveVideos()
                        }
                        ChromeIcon(icon: "xmark", help: L("关闭播放器"), barCompact: true) {
                            app.leaveVideos()
                            app.closeNowPlaying()
                        }
                    }
                }
            )
            #endif
            PlayerSurface(controller: p, chrome: .full, mode: app.playerMode,
                          onAppFull: { app.toggleAppFull() }, onScreenFull: { app.toggleScreenFull() },
                          onDoubleClick: { app.playerDoubleClick() },
                          topInset: topInset, bottomInset: bottomInset,
                          header: app.nowCard.map { c in
                              let ownerMid = c.ownerMid ?? app.nowDetail?.ownerMid
                              return PlayerHeader(
                                  title: c.title.isEmpty ? (app.nowDetail?.title ?? "") : c.title,
                                  owner: c.owner.isEmpty ? (app.nowDetail?.ownerName ?? "") : c.owner,
                                  face: app.nowDetail?.ownerFace ?? c.ownerFace,
                                  onOwnerTap: (ownerMid ?? 0) > 0 ? {
                                      app.exitPlayerMode()
                                      app.go(.space(ownerMid!))
                                  } : nil
                              )
                          },
                          topLeading: topLeading,
                          topTrailing: topTrailing,
                          headerLeadingInset: leadingInset,
                          headerTrailingInset: trailingInset)
                .matchedGeometryEffect(id: "player", in: playerNS)
                .background(.black)
                .environment(\.colorScheme, .dark)
        }
    }

    /// The window's layers: background, the normal UI, and the full-window player over it.
    private var rootStack: some View {
        #if os(macOS)
        FillStack { rootLayers }.ignoresSafeArea()
        #else
        Color.clear
            .background {
                ZStack {
                    if (extDisplay.isExternalDirectActive || extDisplay.isHandshakingExternal),
                       !routeHostsPlayer,
                       let activePlayer = app.nowPlaying?.player ?? app.activeLive?.player {
                        VideoLayer(player: activePlayer, enablesPiP: true)
                            .frame(width: 320, height: 180)
                            .allowsHitTesting(false)
                            .onAppear { extDisplay.observe(player: activePlayer) }
                            .onChange(of: ObjectIdentifier(activePlayer)) { _, _ in
                                extDisplay.observe(player: activePlayer)
                            }
                    }
                    rootSurfaceBackgroundView.ignoresSafeArea()
                }
            }
            .overlay {
                let fsPullable = (app.route != .featured)
                let fsDragging = app.immersive && fsPullable && (fullscreenDrag.isDragging || fullscreenDrag.isDismissing || fullscreenDrag.dragOffset > 0.5)
                let fsProgress = fsDragging ? fullscreenDrag.progress(for: max(360, rootHeight)) : 0
                iPadNormalLayers
                    .scaleEffect(app.immersive ? (fsDragging ? (0.96 + 0.04 * fsProgress) : 0.97) : 1)
                    .opacity(app.immersive ? (fsDragging ? Double(0.45 + 0.55 * fsProgress) : 0) : 1)
                    .allowsHitTesting(!app.immersive)
                    .animation(fullscreenDrag.isDragging ? nil : Motion.smooth, value: app.immersive)
                    .environment(\.playerNamespace, playerNS)
            }
            .overlay {
                HeroTransitionOverlay()
            }
            .overlay {
                if app.immersive {
                    GeometryReader { safeGeo in
                        let safe = safeGeo.safeAreaInsets
                        let totalH = max(360, safeGeo.size.height + safe.top + safe.bottom)
                        let fsPullable = (app.route != .featured)
                        let fsDragging = fsPullable && (fullscreenDrag.isDragging || fullscreenDrag.isDismissing || fullscreenDrag.dragOffset > 0.5)
                        let p = fsPullable ? fullscreenDrag.progress(for: totalH) : 0
                        FillStack { fullPlayerView(safeInsets: safe) }
                            .overlay(alignment: .top) {
                                if fsPullable {
                                    ZStack(alignment: .top) {
                                        TopPullGrabberBar(dragOffset: fullscreenDrag.dragOffset, isDarkSurface: true, compactHeight: !fullscreenDrag.isDragging)
                                            .padding(.top, max(safe.top, 4) + (fullscreenDrag.isDragging ? 6 : 0))
                                            .opacity(fullscreenDrag.isDragging ? 1 : 0.42)
                                            .allowsHitTesting(false)
                                        TopPullHintPill(text: L("松手退出全屏"), isVisible: fullscreenDrag.isDragging, crossed: fullscreenDrag.crossedDetent)
                                            .padding(.top, max(safe.top, 10))
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: fsDragging ? max(12, p * 26) : 0, style: .continuous))
                            .scaleEffect(fsDragging ? (fullscreenDrag.isDismissing ? 0.88 : (1 - p * 0.12)) : 1, anchor: .bottom)
                            .offset(y: fsPullable ? fullscreenDrag.dragOffset * 0.78 : 0)
                            .opacity(fsDragging && fullscreenDrag.isDismissing ? 0 : 1)
                            .shadow(color: .black.opacity(fsDragging ? 0.45 : 0), radius: 28, y: 12)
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
                    .zIndex(5)
                    .transition(.opacity)
                    .onDisappear { fullscreenDrag.reset() }
                }
            }
            .statusBarHidden(app.immersive || extDisplay.isZeroBrightnessDimActive)
            .environment(\.iPadLayoutTier, iPadTier)
            .environment(\.appFormFactor, formFactor)
        #endif
    }

    #if os(iOS)
    @ViewBuilder private var rootSurfaceBackgroundView: some View {
        if app.immersive {
            Color.black
        } else {
            switch app.layoutRoute {
            case .featured:
                Platform.isPhone ? Color.black : Theme.ground
            case .video, .live:
                if Platform.isPhone {
                    // Black cap behind Dynamic Island / inline player; Theme.panel extends cleanly under the bottom Home Indicator.
                    VStack(spacing: 0) {
                        Color.black.frame(height: 120)
                        Theme.panel
                    }
                } else {
                    Theme.ground
                }
            case .settings:
                Theme.panel
            default:
                Theme.ground
            }
        }
    }

    private var routeHostsPlayer: Bool {
        if app.immersive { return true }
        switch app.layoutRoute {
        case .video, .live, .featured: return true
        default: return false
        }
    }

    @ViewBuilder private var iPadNormalLayers: some View {
        if app.layoutRoute == .settings {
            SettingsPage()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    iPadEdgeBackOverlay(enabled: app.canBack && !app.immersive && !Platform.isPhone) {
                        app.goBack()
                    }
                    .ignoresSafeArea()
                }
        } else {
            let isPlayerDetailRoute: Bool = {
                switch app.layoutRoute {
                case .video, .live: return true
                default: return false
                }
            }()
            let isVideoRoute: Bool = {
                if case .video = app.layoutRoute { return true }
                return false
            }()
            let showPortraitTabBar = compact && !isPlayerDetailRoute
            let showMini = app.showsNowPlayingBar && app.nowPlaying != nil
            PageHost()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showMini || showPortraitTabBar {
                        VStack(spacing: Platform.isPhone ? 6 : 8) {
                            if showMini, let p = app.nowPlaying {
                                iPadMiniPlayerPill(player: p, actions: app.nowActions, wide: !compact)
                                    .transition(.move(edge: .bottom).combined(with: .scale(scale: 0.94)).combined(with: .opacity))
                            }
                            if showPortraitTabBar {
                                iPadTabBar(darkGlass: app.layoutRoute == .featured)
                            }
                        }
                        .animation(Motion.smooth, value: showMini)
                        .padding(.horizontal, Platform.isPhone ? 10 : 12)
                        .padding(.bottom, Platform.isPhone ? 4 : 8)
                        .padding(.top, Platform.isPhone ? 2 : 4)
                        .frame(maxWidth: .infinity)
                    }
                }
                .overlay(alignment: .leading) {
                    iPadEdgeBackOverlay(enabled: (app.canBack || (app.layoutRoute == .messages && MessageCenter.shared.pane != nil)) && !app.immersive && !isVideoRoute && app.layoutRoute != .featured) {
                        if app.layoutRoute == .messages, MessageCenter.shared.pane != nil {
                            withAnimation(Motion.snappy) { MessageCenter.shared.pane = nil }
                        } else {
                            app.goBack()
                        }
                    }
                    .ignoresSafeArea()
                }
        }
    }
    #endif

    @ViewBuilder private var rootLayers: some View {
        #if os(macOS)
        Theme.ground.ignoresSafeArea()
        // The normal UI stays alive under the full-window player so pages keep their state.
        Group {
            VStack(spacing: 8) {
                if app.layoutRoute == .settings {
                    SettingsPage()
                } else {
                    HStack(spacing: 8) {
                        if !app.layoutRoute.usesRail && !compact { Sidebar().frame(width: 300) }
                        else if !settings.railAutoHide || !app.layoutRoute.usesRail { IconRail() }
                        PageHost().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if app.showsNowPlayingBar, let p = app.nowPlaying {
                    NowPlayingBar(player: p, actions: app.nowActions, compact: false)
                        .frame(height: 84)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(8)
            .ignoresSafeArea()
        }
        .opacity(app.immersive ? 0 : 1)
        .allowsHitTesting(!app.immersive)
        .environment(\.playerNamespace, playerNS)

        if app.immersive {
            fullPlayerView(safeInsets: .init())
                .ignoresSafeArea()
                .zIndex(5)
                .transition(.opacity)
        }
        #endif
    }

    var body: some View {
        rootStack
        .overlay(alignment: .leading) {
            #if os(macOS)
            // Hot zone starts at the window edge so flicking the pointer left reveals the rail.
            if !app.immersive, app.layoutRoute.usesRail, settings.railAutoHide {
                AutoHideRail(bottomInset: app.showsNowPlayingBar ? 100 : 8)
            }
            #endif
        }
        .floatingLayer()
        .overlay(alignment: .top) { toast }
        .sheet(isPresented: $app.showLogin) {
            LoginView { ok in
                app.showLogin = false
                if ok { Task { await app.didLogin() } }
            }
            #if os(iOS)
            .preferredColorScheme(settings.appearance.colorScheme)
            .tint(Theme.pink)
            #endif
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            app.windowExitedFullScreen()
        }
        .frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height)
        .onGeometryChange(for: Bool.self) { $0.size.width < 1180 } action: { compact = $0 }
        .background(WindowAccessor())
        .onChange(of: lightsPlacement, initial: true) { _, p in TrafficLights.shared.placement = p }
        #else
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in
            rootHeight = sz.height
            compact = Platform.isPhone ? true : (sz.width < 880)
            iPadTier = sz.width < 520 ? .narrow : (sz.width < 880 ? .portrait : .landscape)
            if Platform.isPhone {
                formFactor = sz.width > sz.height ? .phoneLandscape : .phonePortrait
            } else {
                formFactor = .pad
            }
        }
        #endif
        #if os(iOS)
        .overlay {
            if extDisplay.isCinemaRemoteVisible
                && (app.nowPlaying != nil || app.activeLive != nil) {
                ExternalCinemaRemoteView()
                    .zIndex(15)
                    .transition(.opacity)
            }
        }
        .overlay {
            if extDisplay.isZeroBrightnessDimActive {
                ExternalBlackScreenDimOverlay {
                    extDisplay.send(.userToggledScreenDim(false))
                }
                .zIndex(20)
                .transition(.opacity)
            }
        }
        #endif
        .foregroundStyle(Theme.text)
    }

    #if os(macOS)
    /// Where the window buttons go for the current layout.
    private var lightsPlacement: TrafficLights.Placement {
        if app.immersive { return .system }
        if app.layoutRoute == .settings { return .sidebar }
        if app.layoutRoute.usesRail { return settings.railAutoHide ? .system : .rail }
        return compact ? .rail : .sidebar
    }
    #endif

    @ViewBuilder private var toast: some View {
        if let t = app.toast {
            Group {
                if app.toastAction != nil {
                    Button { app.runToastAction() } label: { toastPill(t, action: true) }.buttonStyle(.pressable)
                } else {
                    toastPill(t, action: false)
                }
            }
            .shadow(color: Theme.shadow, radius: 12, y: 4)
            .padding(.top, 18)
            .transition(.move(edge: .top).combined(with: .scale(scale: 0.8)).combined(with: .opacity))
        }
    }

    private func toastPill(_ t: String, action: Bool) -> some View {
        HStack(spacing: 10) {
            Text(t)
            if action { Text(L("查看 ›")).foregroundStyle(Theme.pink) }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.panel)
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(Theme.text, in: Capsule())
        .contentShape(Capsule())
    }
}

/// Keeps list pages alive between visits (switching back is just a visibility change, no rebuild).
/// Pages only fade: sliding them moved the scroll views AppKit hosts them in on every frame, and each
/// move made AppKit recompute the window's drag region, walking the whole view tree every frame.
private struct PageHost: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alive: [Route] = []
    #if os(iOS)
    @ObservedObject private var detailDrag = DetailDragCoordinator.shared
    @ObservedObject private var hero = HeroTransitionCoordinator.shared
    #endif

    static func cacheable(_ r: Route) -> Bool {
        switch r {
        case .home, .region, .dynamics, .history, .watchLater, .favorites, .search, .space, .collection, .liveHome: return true
        default: return false
        }
    }

    var body: some View {
        let current = app.route
        #if os(iOS)
        let isVideoRoute: Bool = {
            if case .video = current { return true }
            return false
        }()
        let peeking = isVideoRoute && (detailDrag.isDragging || detailDrag.isDismissing || detailDrag.dragOffset > 0.5)
        let peekRoute: Route? = peeking ? app.returnRouteFromVideo : nil
        let peekProgress = detailDrag.isDismissing ? 1.0 : detailDrag.progress(for: 760)
        #endif
        let routes = alive.contains(current) || !Self.cacheable(current) ? alive : alive + [current]
        // Pages on top of each other at the host's full size: a ZStack measured every kept-alive page (up to six,
        // each measuring everything in its scroll view) on every switch.
        FillStack {
            ForEach(routes, id: \.self) { r in
                let on = r == current
                #if os(iOS)
                let isPeek = (r == peekRoute)
                let isHeroUnderlay = (r == hero.underlayRoute)
                let heroSuppressesPageAnim = isHeroUnderlay || hero.phase == .opening || hero.phase == .closing
                PageContent(route: r, loggedIn: app.account.loggedIn, firstFavFolder: app.favFolders.first?.id)
                    .equatable()
                    .scaleEffect(isPeek ? (0.96 + 0.04 * peekProgress) : 1)
                    .opacity(on ? 1 : (isHeroUnderlay ? 1 : (isPeek ? (0.55 + 0.45 * peekProgress) : 0)))
                    .allowsHitTesting(on && !isHeroUnderlay)
                    .accessibilityHidden(!on)
                    .zIndex(on ? 1 : ((isHeroUnderlay || isPeek) ? 0.5 : 0))
                    .animation((detailDrag.isDragging || heroSuppressesPageAnim) ? nil : (on ? Motion.page : Motion.exit), value: on)
                #else
                PageContent(route: r, loggedIn: app.account.loggedIn, firstFavFolder: app.favFolders.first?.id)
                    .equatable()
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(on)
                    .accessibilityHidden(!on)
                    .zIndex(on ? 1 : 0)
                    .animation(on ? Motion.page : Motion.exit, value: on)
                #endif
            }
            if !Self.cacheable(current) {
                #if os(iOS)
                let disableVideoTransition: Bool = {
                    if case .video(let c) = current, hero.active?.bvid == c.bvid { return true }
                    return hero.phase == .opening || hero.phase == .closing
                }()
                PageContent(route: current, loggedIn: app.account.loggedIn, firstFavFolder: app.favFolders.first?.id)
                    .equatable()
                    .id(current)
                    .zIndex(2)
                    .transition(reduceMotion || disableVideoTransition
                        ? .identity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.965, anchor: .bottom)).combined(with: .offset(y: 22)),
                            removal: .opacity.animation(Motion.exit)))
                #else
                PageContent(route: current, loggedIn: app.account.loggedIn, firstFavFolder: app.favFolders.first?.id)
                    .equatable()
                    .id(current)
                    .zIndex(2)
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity.animation(Motion.exit)))
                #endif
            }
        }
        .onChange(of: current, initial: true) {
            guard Self.cacheable(current) else { return }
            alive.removeAll { $0 == current }
            alive.append(current)
            if alive.count > 6 { alive.removeFirst(alive.count - 6) }
        }
    }
}

/// A page, re-rendered only when what it's given changes. It used to observe the whole app model, so every
/// kept-alive page (up to six) rebuilt on every change anywhere: four or five times while 精选 opens.
private struct PageContent: View, Equatable {
    private var app: AppModel { AppModel.shared }
    let route: Route
    let loggedIn: Bool
    let firstFavFolder: Int?

    var body: some View {
        let r = route
        // BILIMAC_LIVE_UIDS lets 动态 open signed out, to check the 正在直播 strip.
        if r.needsLogin && !loggedIn && !(r == .dynamics && LiveNowCenter.testUIDs != nil) {
            MainPanel { LoginPromptView(what: r == .messages ? L("消息") : L("动态、历史记录、稍后再看和收藏夹")) }
        } else {
            switch r {
            case .home: HomePage()
            case .featured: FeaturedView(feed: app.featured, actions: app.nowActions)
            case .dynamics:
                ListPage(kicker: L("关注"), title: L("动态"), subtitle: L("关注的 UP 主最新投稿"), key: "dynamics",
                         accessory: AnyView(LiveNowStrip()))
            case .history:
                ListPage(kicker: L("我的"), title: L("历史记录"), subtitle: L("在任意设备上看过的视频"), key: "history")
            case .watchLater:
                ListPage(kicker: L("我的"), title: L("稍后再看"), subtitle: nil, key: "watchLater") { app.removeFromWatchLater($0) }
            case .favorites(let id): FavoritesPage(folderID: id ?? firstFavFolder)
            case .search(let q):
                SearchPage(query: q).id(q)
            case .video(let card): VideoScreen(card: card).id(card.bvid)
            case .space(let mid): SpacePage(mid: mid).id(mid)
            case .collection(let c):
                ListPage(kicker: c.kind == .season ? L("合集") : L("系列"), title: c.name, subtitle: nil, key: c.listKey,
                         tint: Theme.tint(hex: 0x3D2A5C, light: 0xE6DDF3))


            case .region(let id): RegionPage(id: id).id(id)
            case .messages: MessagesPage()
            case .live(let id): LivePage(roomId: id).id(id)
            case .liveHome: LiveHomePage()
            case .downloads: DownloadsPage()
            case .myHub:
                #if os(iOS)
                MyHubPage()
                #else
                EmptyView()
                #endif
            case .settings: EmptyView()
            }
        }
    }
}

// MARK: - Main panel + top bar

struct MainPanel<Content: View>: View {
    var tint: Color = Theme.defaultTint
    @ViewBuilder var content: () -> Content
    var body: some View {
        TintedPanel(tint: tint) {
            VStack(spacing: 0) {
                TopBar()
                content()
            }
        }
    }
}

struct TopBar: View {
    @EnvironmentObject var app: AppModel
    @State private var compact = false
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif

    var body: some View {
        #if os(iOS)
        if tier == .landscape {
            iPadLandscapeTopBar()
        } else {
            HStack(spacing: 10) {
                if app.canBack {
                    CircleIconButton(icon: "chevron.left", label: L("后退"), enabled: true) { app.goBack() }
                }
                SearchBox(search: app.search, maxWidth: .infinity)
                AccountButton()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        #else
        HStack(spacing: compact ? 8 : 10) {
            CircleIconButton(icon: "chevron.left", label: L("后退"), enabled: app.canBack) { app.goBack() }
            if !compact {
                CircleIconButton(icon: "chevron.right", label: L("前进"), enabled: app.canForward) { app.goForward() }
            }
            SearchBox(search: app.search).padding(.leading, compact ? 0 : 6)
            Spacer(minLength: 4)
            if !compact {
                AppearanceSwitch()
                CircleIconButton(icon: "gearshape", label: L("设置"), size: 36) { app.go(.settings) }
            }
            AccountButton()
        }
        .padding(.horizontal, compact ? 14 : 24)
        .padding(.vertical, compact ? 10 : 14)
        .onGeometryChange(for: Bool.self) { Platform.isIOS && $0.size.width < 760 } action: { compact = $0 }
        #endif
    }
}

struct AccountButton: View {
    @EnvironmentObject var app: AppModel
    @State private var open = false

    var body: some View {
        if app.account.loggedIn {
            Button { withAnimation(Motion.pop) { open.toggle() } } label: {
                Avatar(url: app.account.face, size: 30)
                    .padding(3)
                    .background(Theme.floatingButton, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .help(app.account.name ?? L("账号"))
            .floatingPanel(id: "account", isPresented: $open, placement: .below(.trailing)) { menu }
        } else {
            PillButton(title: L("登录"), filled: true, tint: Theme.primary) { app.showLogin = true }
        }
    }

    private var menu: some View {
        MenuSurface(width: 270) {
            HStack(spacing: 12) {
                Avatar(url: app.account.face, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.account.name ?? "").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(app.account.isVip ? Theme.pink : Theme.text).lineLimit(1)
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
                Spacer(minLength: 0)
            }
            .padding(10)
            MenuDivider()
            MenuRow(title: L("个人空间"), icon: "person.crop.circle") {
                open = false
                if let mid = app.account.mid { app.go(.space(mid)) }
            }
            MenuRow(title: L("设置"), icon: "gearshape") { open = false; app.go(.settings) }
            MenuDivider()
            MenuRow(title: L("退出登录"), icon: "rectangle.portrait.and.arrow.right") { open = false; Task { await app.logout() } }
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var liveNow = LiveNowCenter.shared
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    LogoMark()
                    Text("BiliMac").font(.system(size: 18, weight: .black))
                }
                .padding(.horizontal, 12)
                .padding(.top, 34)
                .padding(.bottom, 12)
                NavRow(icon: "house", title: L("首页"), selected: app.route == .home, ns: ns) { app.go(.home) }
                NavRow(icon: "play.rectangle", title: L("精选"), selected: app.route == .featured, ns: ns) { app.go(.featured) }
                NavRow(icon: "dot.radiowaves.left.and.right", title: L("动态"), selected: app.route == .dynamics, ns: ns,
                       live: liveNow.followedCount) { app.go(.dynamics) }
                NavRow(icon: "tv", title: L("直播"), selected: app.onLivePages, ns: ns) { app.go(.liveHome) }
                NavRow(icon: "bell", title: L("消息"), selected: app.route == .messages, ns: ns, badge: messages.unread.total) { app.go(.messages) }
                DownloadsNavRow(selected: app.route == .downloads, ns: ns) { app.go(.downloads) }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            LibraryPanel()
        }
    }
}

struct LogoMark: View {
    var size: CGFloat = 30
    /// The knitted TV from the app icon; falls back to a pink tile when run outside the .app bundle.
    private static let logo: PlatformImage? = Bundle.main.url(forResource: "Logo", withExtension: "png").flatMap(PlatformImage.fromURL)
    var body: some View {
        if let logo = Self.logo {
            Image(platformImage: logo).resizable().interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        } else {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.42))
                .foregroundStyle(Theme.onPrimary)
                .frame(width: size, height: size)
                .background(Theme.pink, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
        }
    }
}

/// 下载, with the number of downloads still running. Observes the download list on its own, so the rest of the
/// sidebar doesn't redraw when a download starts or ends.
private struct DownloadsNavRow: View {
    let selected: Bool
    let ns: Namespace.ID
    let action: () -> Void
    @ObservedObject private var downloads = DownloadCenter.shared
    var body: some View {
        NavRow(icon: "arrow.down.circle", title: L("下载"), selected: selected, ns: ns, badge: downloads.activeCount, action: action)
    }
}

private struct NavRow: View {
    let icon: String
    let title: String
    let selected: Bool
    let ns: Namespace.ID
    var badge = 0
    /// Followed streamers live now (动态).
    var live = 0
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: selected ? filledSymbol(icon) : icon).font(.system(size: 19, weight: .semibold)).frame(width: 24)
                Text(title).font(.system(size: 15, weight: .bold))
                Spacer()
                LiveCountBadge(count: live)
                UnreadBadge(count: badge)
            }
            .foregroundStyle(selected || hover ? Theme.text : Theme.text2)
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.raised).matchedGeometryEffect(id: "nav", in: ns)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
    }
}

private struct LibraryPanel: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical").font(.system(size: 18, weight: .semibold))
                Text(L("我的")).font(.system(size: 15, weight: .bold))
                Spacer()
            }
            .foregroundStyle(Theme.text2)
            .padding(.horizontal, 12)

            if app.account.loggedIn {
                SlidingChips(options: LibraryFilter.allCases.map { ($0, L($0.rawValue)) }, selection: $app.libraryFilter, style: .white)
                    .padding(.horizontal, 12)
                ScrollView {
                    LazyVStack(spacing: 2) { rows }
                        .padding(.horizontal, 6)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("登录后查看历史记录、稍后再看和收藏夹")).font(.system(size: 14, weight: .bold))
                    HStack(spacing: 5) {
                        ForEach([("sparkles", L("个性推荐")), ("4k.tv", "1080P+")], id: \.1) { icon, text in
                            Label(text, systemImage: icon)
                                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text2)
                                .padding(.horizontal, 8).frame(height: 22)
                                .background(Theme.text.opacity(0.07), in: Capsule())
                        }
                    }
                    PillButton(title: L("扫码登录"), icon: "qrcode", filled: true, tint: Theme.primary) { app.showLogin = true }
                }
                .padding(16)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 8)
                Spacer()
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var rows: some View {
        switch app.libraryFilter {
        case .history:
            LibraryList(list: app.list(for: "history"), limit: 40, meta: { c in
                guard let p = c.progress else { return L("历史") }
                return p < 0 ? L("历史 · 已看完") : Lf("历史 · 看到 %@", "\(formatDuration(p))")
            }, footer: L("查看全部历史")) { app.go(.history) }
        case .watchLater:
            LibraryList(list: app.list(for: "watchLater"), limit: 100, meta: { Lf("稍后再看 · %@", "\(formatDuration($0.duration))") },
                        footer: L("打开稍后再看")) { app.go(.watchLater) }
        case .favorites:
            ForEach(app.favFolders) { f in
                Button { app.go(.favorites(f.id)) } label: {
                    LibraryRow(cover: nil, title: f.title, meta: Lf("收藏夹 · %@ 个视频", "\(f.count)"),
                               selected: app.route == .favorites(f.id), placeholderIcon: "star.fill")
                }
                .buttonStyle(.pressable)
            }
        }
    }
}

private struct LibraryList: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var list: PagedList
    let limit: Int
    let meta: (VideoCard) -> String
    let footer: String
    let onFooter: () -> Void

    var body: some View {
        ForEach(list.items.prefix(limit)) { c in
            Button { app.open(c) } label: {
                LibraryRow(cover: c.cover, title: c.title, meta: meta(c), progress: c, selected: app.route == .video(c))
            }
            .buttonStyle(.pressable)
            .contextMenu { CardMenu(card: c) }
        }
        if list.loading && list.items.isEmpty { ProgressView().controlSize(.small).padding() }
        Button(action: onFooter) {
            Text(footer).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .buttonStyle(.pressable)
        .task { if list.isEmptyAndIdle { await list.loadMore() } }
    }
}

// MARK: - Icon rail (精选 / video page)

/// Rail that stays hidden until the pointer reaches the window's left edge.
private struct AutoHideRail: View {
    var bottomInset: CGFloat = 8
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?
    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: 20)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { if $0 { show() } }
            if shown {
                IconRail()
                    .padding(.leading, 8).padding(.top, 8).padding(.bottom, bottomInset)
                    .shadow(color: Theme.shadow, radius: 18, x: 6)
                    .onHover { inside in inside ? show() : scheduleHide() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: shown)
    }

    private func show() {
        hideTask?.cancel()
        shown = true
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(0.35))
            if !Task.isCancelled { shown = false }
        }
    }
}

private struct IconRail: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var liveNow = LiveNowCenter.shared
    @ObservedObject private var settings = AppSettings.shared
    @Namespace private var ns
    var body: some View {
        VStack(spacing: 6) {
            // 34 below the window top, like the sidebar's logo row: the same gap under the window buttons.
            LogoMark(size: 32).padding(.top, Platform.isIOS ? 12 : 34).padding(.bottom, 14)

            RailIcon(icon: "house", label: L("首页"), selected: app.route == .home, ns: ns) { app.go(.home) }
            RailIcon(icon: "play.rectangle", label: L("精选"), selected: app.route == .featured, ns: ns) { app.go(.featured) }
            RailIcon(icon: "dot.radiowaves.left.and.right", label: L("动态"), selected: app.route == .dynamics, ns: ns) { app.go(.dynamics) }
                .overlay(alignment: .topTrailing) {
                    if liveNow.followedCount > 0 {
                        Circle().fill(Theme.pink).frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 1.5))
                            .offset(x: -8, y: 9).allowsHitTesting(false)
                    }
                }
            RailIcon(icon: "tv", label: L("直播"), selected: app.onLivePages, ns: ns) { app.go(.liveHome) }
            RailIcon(icon: "clock", label: L("历史记录"), selected: app.route == .history, ns: ns) { app.go(.history) }
            RailIcon(icon: "rectangle.stack.badge.play", label: L("稍后再看"), selected: app.route == .watchLater, ns: ns) { app.go(.watchLater) }
            RailIcon(icon: "star", label: L("收藏夹"), selected: { if case .favorites = app.route { return true }; return false }(), ns: ns) {
                app.go(.favorites(nil))
            }
            RailIcon(icon: "bell", label: L("消息"), selected: app.route == .messages, ns: ns) { app.go(.messages) }
                .overlay(alignment: .topTrailing) { UnreadBadge(count: messages.unread.total).scaleEffect(0.85).offset(x: 2, y: 4).allowsHitTesting(false) }
            RailIcon(icon: "arrow.down.circle", label: L("下载"), selected: app.route == .downloads, ns: ns) { app.go(.downloads) }
            Spacer()
            // Only the 精选 / video pages hide the rail; elsewhere it is just the narrow-window sidebar.
            #if os(macOS)
            if app.route.usesRail {
                RailIcon(icon: settings.railAutoHide ? "pin" : "sidebar.left",
                         label: settings.railAutoHide ? L("固定侧栏") : L("自动隐藏侧栏"), selected: false, ns: ns) {
                    withAnimation(.easeOut(duration: 0.2)) { settings.railAutoHide.toggle() }
                }
            }
            #endif
            RailIcon(icon: "gearshape", label: L("设置"), selected: false, ns: ns) { app.go(.settings) }
                .padding(.bottom, 10)
        }
        .frame(width: 72)
        .frame(maxHeight: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct RailIcon: View {
    let icon: String
    let label: String
    let selected: Bool
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: selected ? filledSymbol(icon) : icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(selected ? Theme.pink : (hover ? Theme.text : Theme.text2))
                .frame(width: 48, height: 48)
                .background {
                    if selected { RoundedRectangle(cornerRadius: 8).fill(Theme.raised).matchedGeometryEffect(id: "rail", in: ns) }
                }
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Now playing bar

struct NowPlayingBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var player: PlayerController
    @ObservedObject var actions: VideoActions
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    #endif
    var compact = false
    @State private var showStats = false

    var body: some View {
        if compact {
            compactBar
        } else {
            GeometryReader { g in
                let w = g.size.width
                let showBadge = settings.infoOverlay != .off && w >= 1220
                let showStatsBtn = w >= 960
                let volWidth: CGFloat = w >= 1060 ? (Platform.isIOS ? 68 : 90) : (w >= 920 ? 52 : 0)
                let leftMax = min(max(w * 0.27, 200), 340)
                HStack(spacing: Platform.isIOS ? 12 : 16) {
                    left(compactThumb: w < 1000)
                        .frame(maxWidth: leftMax, alignment: .leading)
                        .clipped()
                    center(tight: w < 1040)
                        .frame(maxWidth: 640)
                        .frame(maxWidth: .infinity)
                        .layoutPriority(1)
                    right(showBadge: showBadge, showStatsBtn: showStatsBtn, volumeSliderWidth: volWidth)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 12)
                .frame(width: g.size.width, height: g.size.height, alignment: .center)
            }
        }
    }

    private var compactBar: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                let frac = player.clock.duration > 0 ? min(max(player.clock.time / player.clock.duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.line.opacity(0.4))
                    Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
                }
            }
            .frame(height: 2)
            HStack(spacing: 10) {
                Button {
                    #if os(iOS)
                    if extDisplay.isExternalDirectActive {
                        extDisplay.send(.userRequestedCinemaRemote)
                    } else {
                        app.expandNowPlaying()
                    }
                    #else
                    app.expandNowPlaying()
                    #endif
                } label: {
                    HStack(spacing: 10) {
                        #if os(iOS)
                        if extDisplay.isExternalDirectActive {
                            ZStack {
                                Color.black
                                RemoteImage(url: thumbnail(app.nowCard?.cover, width: 240), contentMode: .fill)
                                    .opacity(0.65)
                                Image(systemName: "tv.and.mediabox")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.pink)
                            }
                            .frame(width: 64, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else {
                            VideoLayer(player: player.player, enablesPiP: false)
                                .frame(width: 64, height: 36)
                                .background(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        #else
                        VideoLayer(player: player.player, enablesPiP: false)
                            .frame(width: 64, height: 36)
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        #endif
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.nowCard?.title ?? "")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            if let owner = app.nowCard?.owner, !owner.isEmpty {
                                Text(owner)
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

                PlayPauseButton(clock: player.clock, size: 34) { player.togglePlay() }
                    .touchHitTarget(44)
                Button { app.playNext() } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 16)).foregroundStyle(Theme.text2)
                }
                .buttonStyle(.pressable)
                .touchHitTarget(44)
                Button { withAnimation(Motion.page) { app.closeNowPlaying() } } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text2)
                }
                .buttonStyle(.pressable)
                .touchHitTarget(44)
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func left(compactThumb: Bool) -> some View {
        let thumbW: CGFloat = compactThumb ? 96 : 128
        let thumbH: CGFloat = compactThumb ? 54 : 72
        return HStack(spacing: compactThumb ? 10 : 14) {
            Button {
                #if os(iOS)
                if extDisplay.isExternalDirectActive {
                    extDisplay.send(.userRequestedCinemaRemote)
                } else {
                    app.expandNowPlaying()
                }
                #else
                app.expandNowPlaying()
                #endif
            } label: {
                #if os(iOS)
                if extDisplay.isExternalDirectActive {
                    ZStack {
                        Color.black
                        RemoteImage(url: thumbnail(app.nowCard?.cover, width: 320), contentMode: .fill)
                            .opacity(0.65)
                        Image(systemName: "tv.and.mediabox")
                            .font(.system(size: compactThumb ? 16 : 20, weight: .bold))
                            .foregroundStyle(Theme.pink)
                    }
                    .frame(width: thumbW, height: thumbH)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    VideoLayer(player: player.player, enablesPiP: false)
                        .frame(width: thumbW, height: thumbH)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10, weight: .bold))
                                .padding(5).background(.black.opacity(0.55), in: Circle()).padding(5)
                                .foregroundStyle(.white)
                        }
                }
                #else
                VideoLayer(player: player.player, enablesPiP: false)
                    .frame(width: thumbW, height: thumbH)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10, weight: .bold))
                            .padding(5).background(.black.opacity(0.55), in: Circle()).padding(5)
                            .foregroundStyle(.white)
                    }
                #endif
            }
            .buttonStyle(.pressable)
            .help(L("展开播放器"))
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    #if os(iOS)
                    if extDisplay.isExternalDirectActive {
                        extDisplay.send(.userRequestedCinemaRemote)
                    } else {
                        app.expandNowPlaying()
                    }
                    #else
                    app.expandNowPlaying()
                    #endif
                } label: {
                    Text(app.nowCard?.title ?? "").font(.system(size: 14, weight: .medium)).lineLimit(1)
                }
                .buttonStyle(.pressable)
                OwnerLink(name: app.nowCard?.owner ?? "", mid: app.nowCard?.ownerMid ?? app.nowDetail?.ownerMid,
                          font: .system(size: 12), color: Theme.text2)
            }
            .frame(minWidth: 0, alignment: .leading)
            Button { actions.toggleLike() } label: {
                Image(systemName: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: actions.relation.like)
                    .font(.system(size: 16))
                    .foregroundStyle(actions.relation.like ? Theme.pink : Theme.text2)
            }
            .buttonStyle(.pressable)
            .help(L("点赞"))
        }
    }

    private func center(tight: Bool) -> some View {
        let autoNext = app.nowContext == .featured ? $settings.featuredAutoNext : $settings.detailAutoNext
        return VStack(spacing: 8) {
            HStack(spacing: tight ? 14 : (Platform.isIOS ? 18 : 22)) {
                Button { autoNext.wrappedValue.toggle() } label: {
                    Image(systemName: "repeat").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(autoNext.wrappedValue ? Theme.pink : Theme.text2)
                }
                .help(autoNext.wrappedValue ? L("自动连播：开") : L("自动连播：关"))
                Button { app.playPrevious() } label: { Image(systemName: "backward.end.fill").font(.system(size: 17)) }
                    .foregroundStyle(Theme.text2).help(L("上一个"))
                PlayPauseButton(clock: player.clock) { player.togglePlay() }
                Button { app.playNext() } label: { Image(systemName: "forward.end.fill").font(.system(size: 17)) }
                    .foregroundStyle(Theme.text2).help(L("下一个"))
                Button { settings.danmakuOn.toggle() } label: {
                    Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble").font(.system(size: 15))
                        .foregroundStyle(settings.danmakuOn ? Theme.text : Theme.text2)
                }
                .help(L("弹幕"))
                DanmakuSettingsButton(inPlayer: false)
            }
            .buttonStyle(.pressable)
            BarProgress(clock: player.clock) { player.seek(to: $0) }
        }
    }

    private func right(showBadge: Bool, showStatsBtn: Bool, volumeSliderWidth: CGFloat) -> some View {
        HStack(spacing: Platform.isIOS ? 12 : 14) {
            if showBadge {
                // The bitrate changes every second. The bar sits under every page, so the text is drawn over a
                // placeholder that only changes with the quality / codec / line: a tick can't re-lay out the window.
                Text(player.badgeTemplate).font(Theme.mono).hidden()
                    .overlay(alignment: .leading) {
                        NowPlayingBadgeText(player: player)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 4))
                    .lineLimit(1)
            }
            if showStatsBtn {
                Button { withAnimation(Motion.pop) { showStats.toggle() } } label: {
                    Image(systemName: "chart.xyaxis.line").font(.system(size: 15)).foregroundStyle(showStats ? Theme.pink : Theme.text2)
                }
                .buttonStyle(.pressable)
                .help(L("统计信息"))
                .floatingPanel(id: "bar-stats", isPresented: $showStats, placement: .above(.trailing)) {
                    StatsPanel(controller: player, closable: false)
                        .shadow(color: Theme.shadow, radius: 24, y: 12)
                }
            }
            VolumeBar(player: player, sliderWidth: volumeSliderWidth)
            Button {
                #if os(iOS)
                if extDisplay.isExternalDirectActive {
                    extDisplay.send(.userRequestedCinemaRemote)
                } else {
                    app.expandNowPlaying()
                }
                #else
                app.expandNowPlaying()
                #endif
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text2)
            }
            .buttonStyle(.pressable)
            .help(L("展开播放器"))
            Button { withAnimation(Motion.page) { app.closeNowPlaying() } } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text2)
            }
            .buttonStyle(.pressable)
            .help(L("关闭播放器"))
        }
    }
}

struct PlayPauseButton: View {
    @ObservedObject var clock: PlaybackClock
    var size: CGFloat = 36
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size * 0.42))
                .foregroundStyle(Theme.panel)
                .frame(width: size, height: size)
                .background(Theme.text, in: Circle())
                .scaleEffect(hover ? 1.06 : 1)
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .help(clock.playing ? L("暂停") : L("播放"))
    }
}

private struct NowPlayingBadgeText: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        ActiveTimeline(active: player.isPlaying, interval: 1) {
            Text(player.badge).font(Theme.mono).foregroundStyle(Theme.text2).fixedSize()
        }
    }
}

struct BarProgress: View {
    @ObservedObject var clock: PlaybackClock
    let onSeek: (Double) -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(formatTime(clock.time)).frame(width: 52, alignment: .trailing)
            Scrubber(time: clock.time, duration: clock.duration, buffered: clock.buffered, style: .bar, onSeek: onSeek)
            Text(formatTime(clock.duration)).frame(width: 52, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(Theme.meta)
    }
}

struct VolumeBar: View {
    @ObservedObject var player: PlayerController
    /// 0 hides the slider (the icon still mutes; ↑/↓ and the scroll wheel still change the volume).
    var sliderWidth: CGFloat = 90
    var body: some View {
        HStack(spacing: 8) {
            Button { player.toggleMute() } label: {
                Image(systemName: player.player.isMuted || player.player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 14)).foregroundStyle(Theme.text2).frame(width: 20)
            }
            .buttonStyle(.pressable)
            if sliderWidth > 0 {
                ThinSlider(value: Binding(get: { player.player.isMuted ? 0 : Double(player.player.volume) },
                                          set: { player.setVolume(Float($0)) }))
                    .frame(width: sliderWidth)
            }
        }
    }
}

// MARK: - Login

struct LoginPromptView: View {
    @EnvironmentObject var app: AppModel
    let what: String
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: Platform.isPhone ? "person.crop.circle.badge.checkmark" : "qrcode").font(.system(size: 44)).foregroundStyle(Theme.text2)
            Text(Lf("登录后查看%@", "\(what)")).font(.system(size: 22, weight: .black))
            Text(Platform.isPhone ? L("支持网页登录或保存二维码扫码登录") : L("使用哔哩哔哩手机客户端扫码登录"))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            PillButton(title: Platform.isPhone ? L("登录账号") : L("扫码登录"), filled: true) { app.showLogin = true }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct LoginView: View {
    /// `.appFeed` authorizes the phone feed for 首页 (a TV-style login) instead of signing in.
    enum Kind { case web, appFeed }
    #if os(iOS)
    private enum PhoneLoginChannel: String, CaseIterable, Identifiable {
        case webPage, qrCode
        var id: String { rawValue }
        var label: String { self == .webPage ? L("网页登录") : L("二维码登录") }
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var phoneChannel: PhoneLoginChannel = .webPage
    @State private var webLoading = true
    @State private var saveToast: String?
    #endif
    var kind: Kind = .web
    let done: (Bool) -> Void
    @State private var qr: PlatformImage?
    @State private var activeKey: String?
    @State private var message = L("正在获取二维码…")
    @State private var scanned = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        #if os(iOS)
        if Platform.isPhone {
            phoneLoginBody
        } else {
            standardQRBody
        }
        #else
        standardQRBody
        #endif
    }

    #if os(iOS)
    private var phoneLoginBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if kind == .web {
                    Picker("", selection: $phoneChannel) {
                        ForEach(PhoneLoginChannel.allCases) { ch in
                            Text(ch.label).tag(ch)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if kind == .web && phoneChannel == .webPage {
                    ZStack {
                        Theme.panel
                        BiliWebLoginView(onSuccess: {
                            task?.cancel()
                            done(true)
                        }, isLoading: $webLoading)
                        if webLoading {
                            ProgressView(L("正在加载哔哩哔哩登录页…"))
                                .padding(16)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        qrContent(compactPhone: true)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(kind == .web ? L("登录哔哩哔哩") : L("授权手机端推荐"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消")) {
                        task?.cancel()
                        done(false)
                    }
                }
            }
        }
        .onAppear {
            if kind == .appFeed || phoneChannel == .qrCode { start() }
        }
        .onChange(of: phoneChannel) { _, ch in
            if ch == .qrCode {
                if qr == nil { start() }
            } else {
                task?.cancel()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, (kind == .appFeed || phoneChannel == .qrCode), activeKey != nil {
                Task { await pollOnceNow() }
            }
        }
        .onDisappear { task?.cancel() }
    }
    #endif

    private var standardQRBody: some View {
        ScrollView {
            qrContent(compactPhone: false)
                .padding(32)
                .frame(maxWidth: 380)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.panel)
        .onAppear(perform: start)
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private func qrContent(compactPhone: Bool) -> some View {
        VStack(spacing: compactPhone ? 14 : 16) {
            if !compactPhone {
                LogoMark(size: 40)
                Text(kind == .web ? L("扫码登录哔哩哔哩") : L("授权手机端推荐")).font(.system(size: 20, weight: .black))
            }
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.white)
                if let qr {
                    Image(platformImage: qr).interpolation(.none).resizable().padding(12).opacity(scanned ? 0.12 : 1)
                } else {
                    ProgressView().tint(.black)
                }
                if scanned { Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(Theme.pink) }
            }
            .frame(width: compactPhone ? 200 : 220, height: compactPhone ? 200 : 220)
            Text(message).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
            #if os(iOS)
            if let saveToast {
                Text(saveToast)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.pink)
                    .multilineTextAlignment(.center)
            }
            if compactPhone {
                Text(L("可先保存二维码到相册，再打开哔哩哔哩 App「扫一扫 → 相册」识别登录"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                HStack(spacing: 10) {
                    PillButton(title: L("保存二维码"), icon: "square.and.arrow.down", filled: true, tint: Theme.primary) {
                        guard let qr else { return }
                        QRPhotoSaver.shared.save(qrImage: qr) { res in
                            switch res {
                            case .success:
                                saveToast = L("已保存到相册，请在哔哩哔哩扫一扫中选择相册识别")
                            case .failure:
                                saveToast = L("保存失败，请检查相册写入权限")
                            }
                        }
                    }
                    .disabled(qr == nil)
                    PillButton(title: L("打开 B 站"), icon: "arrow.up.forward.app") {
                        if !QRPhotoSaver.openBilibiliApp() {
                            saveToast = L("未检测到已安装的哔哩哔哩 App")
                        }
                    }
                }
            } else {
                qrStepsRow
            }
            #else
            qrStepsRow
            #endif
            if kind == .appFeed {
                Text(L("授权后首页推荐会与手机端同步；B 站登录设备中会显示一台「电视」设备。"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                if !compactPhone {
                    PillButton(title: L("取消")) { task?.cancel(); done(false) }
                }
                PillButton(title: L("刷新二维码"), filled: !compactPhone, tint: Theme.primary) { start() }
            }
        }
    }

    private var qrStepsRow: some View {
        FlowLayout(spacing: 6) {
            Label(L("哔哩哔哩 App"), systemImage: "iphone")
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text3)
            Label(L("「我的」"), systemImage: "person")
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text3)
            Label(L("扫一扫"), systemImage: "qrcode.viewfinder")
        }
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text2)
    }

    #if os(iOS)
    @MainActor private func pollOnceNow() async {
        guard let key = activeKey else { return }
        do {
            if kind == .appFeed {
                switch try await AppAPI.qrPoll(code: key) {
                case .waiting: break
                case .scanned: scanned = true; message = L("已扫码，请在手机上确认")
                case .expired: message = L("二维码已过期，请刷新"); task?.cancel()
                case .done(let token):
                    AppFeedAuth.shared.save(token)
                    message = L("授权成功")
                    task?.cancel()
                    done(true)
                case .other(let c, let m): message = Lf("授权失败 %@ %@", "\(c)", "\(m)")
                }
            } else {
                switch try await BiliAPI.shared.qrPoll(key: key) {
                case .waiting: break
                case .scanned: scanned = true; message = L("已扫码，请在手机上确认")
                case .expired: message = L("二维码已过期，请刷新"); task?.cancel()
                case .done:
                    message = L("登录成功")
                    task?.cancel()
                    done(true)
                case .other(let c, let m): message = Lf("登录失败 %@ %@", "\(c)", "\(m)")
                }
            }
        } catch {}
    }
    #endif

    private func start() {
        task?.cancel()
        scanned = false
        activeKey = nil
        #if os(iOS)
        saveToast = nil
        #endif
        task = Task { @MainActor in
            if kind == .appFeed { await runAppFeed(); return }
            do {
                let (url, key) = try await BiliAPI.shared.qrGenerate()
                activeKey = key
                qr = Self.qrImage(url)
                message = L("等待扫码…")
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    switch try await BiliAPI.shared.qrPoll(key: key) {
                    case .waiting: break
                    case .scanned: scanned = true; message = L("已扫码，请在手机上确认")
                    case .expired: message = L("二维码已过期，请刷新"); return
                    case .done: message = L("登录成功"); done(true); return
                    case .other(let c, let m): message = Lf("登录失败 %@ %@", "\(c)", "\(m)"); return
                    }
                }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func runAppFeed() async {
        do {
            let (url, code) = try await AppAPI.qrGenerate()
            activeKey = code
            qr = Self.qrImage(url)
            message = L("等待扫码…")
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                switch try await AppAPI.qrPoll(code: code) {
                case .waiting: break
                case .scanned: scanned = true; message = L("已扫码，请在手机上确认")
                case .expired: message = L("二维码已过期，请刷新"); return
                case .done(let token):
                    AppFeedAuth.shared.save(token)
                    message = L("授权成功")
                    done(true)
                    return
                case .other(let c, let m): message = Lf("授权失败 %@ %@", "\(c)", "\(m)"); return
                }
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    static func qrImage(_ s: String) -> PlatformImage? {
        Platform.qrImage(s)
    }
}

private struct PlayerNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// Shared so the inline player can grow into the full-window one.
    var playerNamespace: Namespace.ID? {
        get { self[PlayerNamespaceKey.self] }
        set { self[PlayerNamespaceKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder func matchedPlayer(_ ns: Namespace.ID?) -> some View {
        if let ns { matchedGeometryEffect(id: "player", in: ns) } else { self }
    }
}
