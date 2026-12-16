import Combine
import SwiftUI
#if canImport(BiliMacState)
import BiliMacState
#endif

@MainActor
final class DetailModel: ObservableObject {
    let card: VideoCard
    let player: PlayerController
    let actions: VideoActions
    @Published var detail: VideoDetail?
    @Published var error: String?
    @Published var page: VideoPage?
    @Published var tint = Theme.tint(hex: 0x1F3B5C, light: 0xDDE6F0)
    /// The uploader's space card, for the banner above their name.
    @Published var ownerSpace: SpaceInfo?
    /// The episode this page plays when it is a 番剧 / 国创 … one (from the card, or found from the details), and its season.
    @Published private(set) var episode: EpisodeRef?
    @Published var season: SeasonDetail?
    let comments = CommentsModel()

    /// The card with the episode found for it, for the bottom bar and playing on to the next episode.
    private var playCard: VideoCard {
        var c = card
        c.episode = episode
        return c
    }
    private var started = false
    private var closed = false
    private let adopted: Bool
    private var bag: Set<AnyCancellable> = []

    init(card: VideoCard) {
        self.card = card
        episode = card.episode
        let app = AppModel.shared
        actions = app.nowActions
        if let p = app.nowPlaying, app.nowCard?.bvid == card.bvid {
            player = p
            adopted = true
        } else {
            player = PlayerController()
            adopted = false
        }
    }

    func start() async {
        guard !started else { return }
        started = true
        Task { if let t = await TintCache.shared.tint(for: card.cover) { tint = t } }
        // The 选集 comes from the season, not the archive: it shows even when the details can't be had (a
        // region-locked episode's archive answers -404 outside its region).
        if let ref = episode { Task { self.season = await AppModel.shared.season(ref) } }
        do {
            let d: VideoDetail
            // A card that knows its part starts the video now, with the details loading alongside (they took ~0.3 s
            // before the play URL was even asked for).
            var early = false
            if !adopted, let cid = card.cid {
                player.load(bvid: card.bvid, cid: cid, aid: card.aid, episode: card.episode)
                AppModel.shared.setNowPlaying(player, card: card, context: .video)   // stops what played before
                early = true
            }
            if let nd = AppModel.shared.nowDetail, nd.bvid == card.bvid { d = nd } else { d = try await BiliAPI.shared.detail(bvid: card.bvid) }
            if closed { return }
            // An archive that is really an episode (opened from 历史 or a link): play it as one, with its 选集.
            if episode == nil, let ep = d.episodeID, let s = await AppModel.shared.season(episode: ep),
               let e = s.episodes.first(where: { $0.id == ep }) {
                episode = EpisodeRef(id: e.id, season: s.id, seasonType: s.type)
                season = s
            }
            if closed { return }
            detail = d
            actions.detail = d
            AppModel.shared.stageRelated(d)
            Task { self.ownerSpace = try? await BiliAPI.shared.space(mid: d.ownerMid) }
            if card.cover == nil, let t = await TintCache.shared.tint(for: d.cover) { tint = t }
            if adopted, player.phase != .idle, player.episode == episode {
                if case .failed = player.phase { player.retry() } else { player.play() }
            } else if early, player.episode == episode, d.pages.isEmpty || d.pages.contains(where: { $0.cid == card.cid }) {
                player.adoptAid(d.aid)
            } else {
                let cid = d.pages.first { $0.cid == card.cid }?.cid ?? d.cid
                player.load(bvid: d.bvid, cid: cid, aid: d.aid, episode: episode)
            }
            AppModel.shared.setNowPlaying(player, card: playCard, context: .video)
            player.$cid.receive(on: RunLoop.main).sink { [weak self] cid in
                self?.page = self?.detail?.pages.first { $0.cid == cid }
            }.store(in: &bag)
            comments.reset(aid: d.aid, upMid: d.ownerMid, total: d.stat.reply)
            await comments.reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// ✕ on the player: stop it, and keep a load still in flight from starting it in the bottom bar.
    func close() {
        closed = true
        // Still loading: whatever played before this page is still the bottom bar's, and goes too.
        if AppModel.shared.nowPlaying !== player { player.stop() }
        AppModel.shared.closeNowPlaying()
    }

    func select(_ p: VideoPage) {
        guard let d = detail, p.cid != player.cid else { return }
        player.load(bvid: d.bvid, cid: p.cid, aid: d.aid, resume: false)
    }

    /// Another episode is another archive (its own comments and counts): it gets its own page, in place of this one.
    func select(_ e: Episode) {
        guard let s = season else { return }
        AppModel.shared.openEpisode(s.card(e))
    }

}

struct VideoScreen: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.playerNamespace) private var playerNS
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var model: DetailModel
    #if os(iOS)
    @ObservedObject private var detailDrag = DetailDragCoordinator.shared
    @ObservedObject private var hero = HeroTransitionCoordinator.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var playerHeroAnchor = HeroAnchorRef()
    @State private var selectedTab: DetailTab = .overview
    @State private var pageHeight: CGFloat = 744
    @State private var playerFrameInPage: CGRect = .zero
    private enum DetailTab { case overview, comments, episodes }
    #endif

    init(card: VideoCard) { _model = StateObject(wrappedValue: DetailModel(card: card)) }

    var body: some View {
        #if os(iOS)
        GeometryReader { g in
            let wide = g.size.width >= 880
            let dragActive = detailDrag.isDragging || detailDrag.isDismissing || detailDrag.dragOffset > 0.5
            let p = detailDrag.progress(for: g.size.height)
            let isCurrentVideoRoute: Bool = {
                if case .video(let c) = app.route { return c.bvid == model.card.bvid }
                return false
            }()
            VStack(spacing: 0) {
                TopPullGrabberBar(dragOffset: detailDrag.dragOffset, isDarkSurface: !wide)
                    .background(wide ? Theme.panel : Color.black)

                if wide {
                    let leftW = floor(g.size.width * 0.64)
                    HStack(spacing: 0) {
                        TintedPanel(tint: model.tint, height: 380) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) {
                                    iPadDetailPlayer(rounded: true, containerHeight: g.size.height)
                                        .frame(maxWidth: max(280, (g.size.height - 180) * 16 / 9))
                                    detailMainBody(compact: false, includeHotCommentPreview: false, includeRelatedGrid: false)
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                                .padding(.bottom, 28)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(width: leftW, height: max(0, g.size.height - 22))

                        Rectangle().fill(Theme.line.opacity(0.22)).frame(width: 1, height: max(0, g.size.height - 22))

                        VStack(spacing: 0) {
                            detailTabBar(portrait: false)
                            ScrollView {
                                switch selectedTab {
                                case .overview:
                                    landscapeRelatedDrawer
                                case .comments:
                                    CommentsSection(model: model.comments)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(14)
                                case .episodes:
                                    episodesTabBody
                                        .padding(14)
                                }
                            }
                        }
                        .frame(width: max(0, g.size.width - leftW - 1), height: max(0, g.size.height - 22))
                        .background(Theme.panel)
                    }
                    .frame(width: g.size.width, height: max(0, g.size.height - 22))
                } else {
                    VStack(spacing: 0) {
                        iPadDetailPlayer(rounded: false, containerHeight: g.size.height)
                        TintedPanel(tint: model.tint, height: 240) {
                            VStack(spacing: 0) {
                                detailTabBar(portrait: true)
                                ScrollView {
                                    switch selectedTab {
                                    case .overview:
                                        detailMainBody(compact: true, includeHotCommentPreview: true, includeRelatedGrid: true)
                                            .padding(.horizontal, 16)
                                            .padding(.top, 14)
                                            .padding(.bottom, 28)
                                    case .comments:
                                        CommentsSection(model: model.comments)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 12)
                                    case .episodes:
                                        episodesTabBody
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 14)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: g.size.width, height: max(0, g.size.height - 22))
                }
            }
            .coordinateSpace(name: "video-screen-space")
            .frame(width: g.size.width, height: g.size.height)
            .overlay(alignment: .top) {
                TopPullHintPill(text: L("松手缩到底栏"), isVisible: detailDrag.isDragging, crossed: detailDrag.crossedDetent)
            }
            .clipShape(RoundedRectangle(cornerRadius: dragActive ? max(12, p * 28) : 0, style: .continuous))
            .scaleEffect(detailDrag.isDismissing ? 0.72 : (1 - p * 0.14), anchor: .bottom)
            .offset(y: detailDrag.dragOffset)
            .opacity((hero.active?.bvid == model.card.bvid ? hero.detailOpacity : 1) * (detailDrag.isDismissing ? 0 : Double(1 - p * 0.15)))
            .shadow(color: .black.opacity(dragActive ? 0.45 : 0), radius: 28, y: 12)
            .allowsHitTesting(!detailDrag.isDismissing && !(hero.active?.bvid == model.card.bvid && hero.phase == .closing))
            .background {
                TopPullGestureInstaller(
                    contextKind: .detailPage,
                    enabled: isCurrentVideoRoute
                        && !app.immersive
                        && !extDisplay.isCinemaRemoteVisible
                        && !extDisplay.isZeroBrightnessDimActive
                        && !app.showLogin
                        && !detailDrag.isDismissing,
                    playerRectInAnchor: playerFrameInPage,
                    onDrag: { dy in detailDrag.updateDrag(dy) },
                    onEnd: { dy, vy in handleMinimizeEnd(dy: dy, vy: vy, height: g.size.height) }
                )
            }
            .onChange(of: g.size.height, initial: true) { _, h in
                if h > 0 { pageHeight = h }
            }
        }
        .onAppear {
            if !detailDrag.isDismissing { detailDrag.reset() }
            if model.player.phase == .ready {
                HeroTransitionCoordinator.shared.notifyPlayerReady(bvid: model.card.bvid)
            }
        }
        .onChange(of: model.player.phase) { _, p in
            if p == .ready {
                HeroTransitionCoordinator.shared.notifyPlayerReady(bvid: model.card.bvid)
            }
        }
        .onChange(of: model.card.bvid) { _, _ in
            selectedTab = .overview
            if !detailDrag.isDismissing { detailDrag.reset() }
        }
        .task { await model.start() }
        #else
        GeometryReader { g in
            let wide = g.size.width > 1100
            let compact = g.size.width < 680
            let sideWidth: CGFloat = 340
            // Not an HStack: it measured the page (player, info, comments) again whenever the side panel changed, and
            // the side panel whenever the page did.
            SideBySide(panelWidth: sideWidth, shown: wide ? 1 : 0) {
                TintedPanel(tint: model.tint, height: 440) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            let outside = settings.chromeLayout == .outside
                            Group {
                                if app.immersive {
                                    Color.black.aspectRatio(16 / 9, contentMode: .fit)   // the full-window player is showing this video
                                } else {
                                    PlayerSurface(controller: model.player, chrome: .full, mode: .normal,
                                                  onAppFull: { app.toggleAppFull() }, onScreenFull: { app.toggleScreenFull() },
                                                  onDoubleClick: { app.playerDoubleClick() }, topLeading: AnyView(backBar),
                                                  fitVideo: outside)
                                        .matchedPlayer(playerNS)
                                }
                            }
                                .modifier(SixteenNine(enabled: !outside))
                                // Outside layout adds ~100 pt of bars above/below the picture.
                                .frame(maxWidth: max(520, (g.size.height - (outside ? 240 : 140)) * 16 / 9))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                // In dark mode the black player meets a near-black page and its edge disappears
                                // (the shadow can't show on black either), so trace it with a hairline.
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.dyn(0xFFFFFF, 0x000000, darkAlpha: 0.1, lightAlpha: 0), lineWidth: 1)
                                    .allowsHitTesting(false))
                                // One shadow for the whole player, not one per layer (the heat curve would cast its own).
                                .compositingGroup()
                                .shadow(color: Theme.shadow, radius: 24, y: 16)
                            if let d = model.detail {
                                VideoInfo(model: model, actions: model.actions, detail: d, compact: compact)
                                if !wide { SidePanel(model: model, actions: model.actions).padding(.vertical, 10) }
                                CommentsSection(model: model.comments)
                            } else if model.error != nil, model.season != nil {
                                // An episode whose details bilibili won't give here: its name, and the rest of the series.
                                Text(model.card.title).font(.system(size: compact ? 21 : 26, weight: .black)).lineSpacing(3).textSelection(.enabled)
                                if !wide { SidePanel(model: model, actions: model.actions).padding(.vertical, 10) }
                            } else if let e = model.error {
                                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.text2)
                            } else {
                                ProgressView().frame(maxWidth: .infinity).padding(40)
                            }
                        }
                        .padding(.horizontal, compact ? 16 : 28)
                        .padding(.top, settings.railAutoHide ? 26 : 16)   // clear the traffic lights when the rail is hidden
                        .padding(.bottom, 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if wide {
                    ScrollView { SidePanel(model: model, actions: model.actions).padding(16) }
                        .frame(width: sideWidth)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .task { await model.start() }
        #endif
    }

    #if os(iOS)
    @Namespace private var detailTabNS

    private var hasEpisodesTab: Bool {
        model.season != nil || (model.detail?.pages.count ?? 0) > 1
    }

    @ViewBuilder private func iPadDetailPlayer(rounded: Bool, containerHeight: CGFloat) -> some View {
        let radius: CGFloat = rounded ? 12 : 0
        Group {
            if app.immersive {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
            } else {
                PlayerSurface(controller: model.player, chrome: .full, mode: .normal,
                              onAppFull: { app.toggleAppFull() }, onScreenFull: { app.toggleScreenFull() },
                              onDoubleClick: { app.playerDoubleClick() }, topLeading: AnyView(backBar(containerHeight: containerHeight)),
                              fitVideo: false)
                    .matchedPlayer(playerNS)
                    .aspectRatio(16 / 9, contentMode: .fit)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("video-screen-space")) } action: { rect in
            playerFrameInPage = rect
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .background(
            HeroAnchorView(ref: playerHeroAnchor) {
                HeroTransitionCoordinator.shared.registerDestination(bvid: model.card.bvid, anchor: playerHeroAnchor, radius: radius)
            }
        )
        .opacity((hero.active?.bvid == model.card.bvid && hero.hideDestinationPlayer) ? 0 : 1)
        .onAppear {
            HeroTransitionCoordinator.shared.registerDestination(bvid: model.card.bvid, anchor: playerHeroAnchor, radius: radius)
        }
        .onChange(of: rounded) { _, isRounded in
            HeroTransitionCoordinator.shared.registerDestination(bvid: model.card.bvid, anchor: playerHeroAnchor, radius: isRounded ? 12 : 0)
        }
        .overlay {
            if rounded {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.dyn(0xFFFFFF, 0x000000, darkAlpha: 0.1, lightAlpha: 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private func handleMinimizeEnd(dy: CGFloat, vy: CGFloat, height: CGFloat) {
        if TopPullArbitration.shouldCommit(dy: Double(dy), vy: Double(vy)) {
            commitMinimize(height: height)
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                detailDrag.reset()
            }
        }
    }

    private func commitMinimize(height: CGFloat) {
        guard !detailDrag.isDismissing else { return }
        HeroTransitionCoordinator.shared.cancel()
        Haptics.impact(.soft)
        detailDrag.isDragging = false
        let targetH = max(height, pageHeight)
        withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
            detailDrag.isDismissing = true
            detailDrag.dragOffset = max(targetH * 0.56, 360)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(155))
            app.leaveVideos()
            try? await Task.sleep(for: .milliseconds(150))
            if detailDrag.isDismissing {
                detailDrag.reset()
            }
        }
    }

    private func detailTabBar(portrait: Bool) -> some View {
        let commentCount = model.detail.map { max($0.stat.reply, model.comments.total) } ?? model.comments.total
        let overviewLabel = portrait ? L("简介与推荐") : L("相关推荐")
        let commentsLabel = commentCount > 0 ? Lf("评论 %@", formatCount(commentCount)) : L("评论")
        let epCount = model.season?.episodes.count ?? model.detail?.pages.count ?? 0
        let episodesLabel = epCount > 0 ? Lf("选集 %@", "\(epCount)") : L("选集")

        return HStack(spacing: 4) {
            detailTabButton(.overview, title: overviewLabel)
            detailTabButton(.comments, title: commentsLabel)
            if hasEpisodesTab {
                detailTabButton(.episodes, title: episodesLabel)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.text.opacity(0.08)).frame(height: 1)
        }
    }

    private func detailTabButton(_ tab: DetailTab, title: String) -> some View {
        let on = selectedTab == tab
        return Button {
            Haptics.selection()
            withAnimation(Motion.slide) { selectedTab = tab }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: on ? .bold : .medium))
                .foregroundStyle(on ? Theme.pink : Theme.text2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if on {
                        Capsule()
                            .fill(Theme.pink)
                            .frame(width: 28, height: 3)
                            .matchedGeometryEffect(id: "detail-tab-indicator", in: detailTabNS)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder
    private func detailMainBody(compact: Bool, includeHotCommentPreview: Bool, includeRelatedGrid: Bool) -> some View {
        let activeDetail = model.detail.map { base in model.actions.detail?.bvid == base.bvid ? model.actions.detail! : base }
        if let d = activeDetail {
            VStack(alignment: .leading, spacing: 16) {
                iPadUPHeroBar(detail: d, actions: model.actions)
                VideoInfo(model: model, actions: model.actions, detail: d, compact: compact, showCastPill: true)
                if includeHotCommentPreview, let hot = model.comments.comments.first {
                    Button { withAnimation(Motion.slide) { selectedTab = .comments } } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("热门评论")).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.text)
                                Spacer()
                                HStack(spacing: 3) {
                                    Text(Lf("查看全部 %@ 条", "\(formatCount(max(d.stat.reply, model.comments.total)))"))
                                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.pink)
                            }
                            HStack(alignment: .top, spacing: 10) {
                                Avatar(url: hot.avatar, size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hot.uname)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Theme.text2)
                                        .lineLimit(1)
                                    Text(hot.message)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
                if includeRelatedGrid && !d.related.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(L("相关推荐")).font(.system(size: 17, weight: .bold))
                            Spacer()
                            Button { settings.detailAutoNext.toggle() } label: {
                                Text(Lf("自动连播 %@", "\(settings.detailAutoNext ? L("开") : L("关"))"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(settings.detailAutoNext ? Theme.pink : Theme.text2)
                                    .touchHitTarget(40)
                            }
                            .buttonStyle(.pressable)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Platform.isPhone ? 10 : 16, alignment: .top), count: 2),
                                  alignment: .leading, spacing: Platform.isPhone ? 14 : 18) {
                            ForEach(d.related) { r in
                                ShelfCard(card: r, compactPhone: Platform.isPhone) { app.open(r) }
                                    .contextMenu { CardMenu(card: r) }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        } else if model.error != nil, model.season != nil {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.card.title).font(.system(size: 20, weight: .black)).lineSpacing(3).textSelection(.enabled)
                if includeRelatedGrid, let s = model.season {
                    EpisodeList(season: s, current: model.episode?.id) { model.select($0) }
                }
            }
        } else if let e = model.error {
            Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.text2)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        }
    }

    @ViewBuilder private var landscapeRelatedDrawer: some View {
        let d = model.detail.map { base in model.actions.detail?.bvid == base.bvid ? model.actions.detail! : base }
        if let d {
            if d.related.isEmpty {
                Text(L("暂无相关推荐"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text3)
                    .frame(maxWidth: .infinity)
                    .padding(32)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L("接下来播放")).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text2)
                        Spacer()
                        Button { settings.detailAutoNext.toggle() } label: {
                            Text(Lf("自动连播 %@", "\(settings.detailAutoNext ? L("开") : L("关"))"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(settings.detailAutoNext ? Theme.pink : Theme.text2)
                                .touchHitTarget(36)
                        }
                        .buttonStyle(.pressable)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                    ForEach(d.related) { r in
                        iPadRelatedRow(card: r) { app.open(r) }
                            .contextMenu { CardMenu(card: r) }
                    }
                }
                .padding(14)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(36)
        }
    }

    @ViewBuilder private var episodesTabBody: some View {
        let d = model.detail.map { base in model.actions.detail?.bvid == base.bvid ? model.actions.detail! : base }
        LazyVStack(alignment: .leading, spacing: 10) {
            if let s = model.season {
                EpisodeList(season: s, current: model.episode?.id) { model.select($0) }
            }
            if let d, d.pages.count > 1 {
                HStack {
                    Text(L("选集")).font(.system(size: 15, weight: .bold))
                    Spacer()
                    Text(verbatim: "\((model.page.flatMap { d.pages.firstIndex(of: $0) } ?? 0) + 1) / \(d.pages.count)")
                        .font(.system(size: 12)).foregroundStyle(Theme.text2)
                }
                .padding(.horizontal, 4)
                ForEach(d.pages) { p in
                    Button { model.select(p) } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: "P\(p.page)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text3)
                                .frame(width: 34, alignment: .leading)
                            Text(p.part).lineLimit(1)
                            Spacer()
                            Text(formatDuration(p.duration)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.text3)
                        }
                        .font(.system(size: 13.5, weight: p == model.page ? .bold : .regular))
                        .foregroundStyle(p == model.page ? Theme.pink : Theme.text)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .background(p == model.page ? Theme.raised : Theme.elevated.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }
    #endif

    /// Close + back + minimise + 分区, at the top-left of the player instead of a row of its own.
    /// ✕ and minimise leave every video page for the page they were opened from; back (only when the page
    /// before is a video) closes this one and returns to that video.
    private func backBar(containerHeight: CGFloat) -> some View {
        let phone = Platform.isPhone
        return HStack(spacing: phone ? 2 : 6) {
            ChromeIcon(icon: "xmark", help: L("关闭播放器"), barCompact: phone) {
                #if os(iOS)
                HeroTransitionCoordinator.shared.closeWithHero(bvid: model.card.bvid, returnRoute: app.returnRouteFromVideo) {
                    app.leaveVideos(animated: false)
                    model.close()
                }
                #else
                app.leaveVideos()
                model.close()
                #endif
            }
            if app.backIsVideo {
                ChromeIcon(icon: "chevron.left", help: L("回到上一个视频"), barCompact: phone) {
                    app.goBack()
                    model.close()
                }
            }
            ChromeIcon(icon: "chevron.down", help: L("缩到底栏继续播放"), barCompact: phone) {
                #if os(iOS)
                commitMinimize(height: containerHeight)
                #else
                app.leaveVideos()
                #endif
            }
            if !phone, let p = model.detail?.partition, !p.isEmpty {
                Text(p).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
        }
    }

    private var backBar: some View {
        backBar(containerHeight: 0)
    }
}

private struct VideoInfo: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: DetailModel
    @ObservedObject var actions: VideoActions
    let detail: VideoDetail
    var compact = false
    var showCastPill = false
    #if os(iOS)
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var castPressed = false
    #endif
    @State private var expanded = false
    @State private var showFav = false
    @State private var showCoin = false
    @State private var showDownload = false

    var body: some View {
        let d = actions.detail?.bvid == detail.bvid ? actions.detail! : detail
        VStack(alignment: .leading, spacing: Platform.isIOS ? 14 : 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(d.title).font(.system(size: Platform.isIOS ? 20 : (compact ? 21 : 26), weight: .black)).lineSpacing(3).textSelection(.enabled)
                FlowLayout(spacing: compact ? 10 : 16) {
                    Text(Lf("%@ 播放", "\(formatCount(d.stat.view))"))
                    Text(Lf("%@ 弹幕", "\(formatCount(d.stat.danmaku))"))
                    if let p = d.pubdate { Text(p.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())) }
                    Text(d.bvid).textSelection(.enabled)
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.text2)
            }
            if Platform.isPhone {
                phoneActionRow(d: d)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    actionBar(d: d)
                        .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
            if !d.desc.isEmpty && d.desc != "-" {
                VStack(alignment: .leading, spacing: 6) {
                    Text(d.desc)
                        .font(.system(size: 14))
                        .lineSpacing(5)
                        .foregroundStyle(Color.dyn(0xD0D0D0, 0x3B3F45))
                        .lineLimit(expanded ? nil : 3)
                        .textSelection(.enabled)
                    if d.desc.count > 90 || d.desc.filter({ $0 == "\n" }).count > 2 {
                        Button(expanded ? L("收起") : L("展开")) { expanded.toggle() }
                            .buttonStyle(.pressable)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .frame(minHeight: Platform.isIOS ? 32 : 20, alignment: .leading)
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
            }
            if !d.tags.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(d.tags, id: \.self) { t in
                        Text(t).font(.system(size: 12.5)).foregroundStyle(Theme.text2)
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(Theme.chip, in: Capsule())
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
            }
        }
    }

    private func phoneActionRow(d: VideoDetail) -> some View {
        HStack(spacing: 4) {
            phoneActionTile(
                icon: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup",
                label: formatCount(d.stat.like),
                active: actions.relation.like
            ) { actions.toggleLike() }

            phoneActionTile(
                icon: "bitcoinsign.circle",
                label: actions.relation.coin > 0 ? "\(actions.relation.coin)币" : formatCount(d.stat.coin),
                active: actions.relation.coin > 0
            ) {
                if app.account.loggedIn { showCoin = true } else { app.showLogin = true }
            }
            .floatingPanel(id: "coin-detail", isPresented: $showCoin, placement: .below(.leading), phoneSheet: true) {
                CoinPopover(actions: actions) { showCoin = false }
            }

            phoneActionTile(
                icon: actions.relation.favorite ? "star.fill" : "star",
                label: formatCount(d.stat.favorite),
                active: actions.relation.favorite
            ) {
                if app.account.loggedIn { showFav = true } else { app.showLogin = true }
            }
            .floatingPanel(id: "fav-detail", isPresented: $showFav, placement: .below(.leading), phoneSheet: true) {
                FavPopover(actions: actions) { showFav = false }
            }

            if model.episode == nil {
                phoneActionTile(icon: "arrow.down.to.line", label: L("缓存"), active: false) {
                    showDownload = true
                }
                .floatingPanel(id: "download-detail", isPresented: $showDownload, placement: .below(.leading), phoneSheet: true) {
                    let page = model.page ?? d.pages.first { $0.cid == d.cid }
                    let multi = d.pages.count > 1
                    DownloadPanel(bvid: d.bvid, cid: page?.cid ?? d.cid,
                                  title: multi ? "\(d.title) - P\(page?.page ?? 1) \(page?.part ?? "")" : d.title,
                                  owner: d.ownerName, cover: d.cover,
                                  duration: page?.duration ?? d.duration) { showDownload = false }
                }
            } else {
                phoneActionTile(icon: "text.badge.plus", label: L("稍后看"), active: false) {
                    actions.watchLater()
                }
            }

            Menu {
                if model.episode == nil {
                    Button { actions.watchLater() } label: { Label(L("稍后再看"), systemImage: "text.badge.plus") }
                }
                #if os(iOS)
                if extDisplay.hasPhysicalExternalScreen || extDisplay.isExternalDirectActive || extDisplay.hasExternalDisplayHardwareSignal {
                    Button {
                        extDisplay.send(.userResumedExternalOutput)
                        extDisplay.send(.userRequestedCinemaRemote)
                    } label: {
                        Label(extDisplay.isExternalDirectActive ? L("打开外接遥控台") : L("投屏到外接显示器"), systemImage: "tv.and.mediabox")
                    }
                }
                #endif
                Button { app.copyLink(model.card) } label: { Label(L("复制链接"), systemImage: "link") }
                Button { Platform.openURL(model.card.url) } label: { Label(L("在浏览器中打开"), systemImage: "safari") }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                        .frame(height: 22)
                    Text(L("更多"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 4)
        .background(Theme.text.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func phoneActionTile(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : Theme.text2)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(height: 22)
                Text(label)
                    .font(.system(size: 11, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? Theme.pink : Theme.text2)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder private func actionBar(d: VideoDetail) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            PillButton(title: actions.relation.like ? Lf("已赞 %@", "\(formatCount(d.stat.like))") : Lf("点赞 %@", "\(formatCount(d.stat.like))"),
                       icon: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup",
                       filled: actions.relation.like) { actions.toggleLike() }
            Button {
                if app.account.loggedIn { showCoin = true } else { app.showLogin = true }
            } label: {
                PillLabel(title: actions.relation.coin > 0 ? Lf("已投 %@ · %@", "\(actions.relation.coin)", "\(formatCount(d.stat.coin))") : Lf("投币 %@", "\(formatCount(d.stat.coin))"),
                          icon: "bitcoinsign.circle", active: actions.relation.coin > 0)
            }
            .buttonStyle(.pressable)
            .floatingPanel(id: "coin-detail", isPresented: $showCoin, placement: .below(.leading)) {
                CoinPopover(actions: actions) { showCoin = false }
            }
            PillButton(title: actions.relation.favorite ? Lf("已收藏 %@", "\(formatCount(d.stat.favorite))") : Lf("收藏 %@", "\(formatCount(d.stat.favorite))"),
                       icon: actions.relation.favorite ? "star.fill" : "star") {
                if app.account.loggedIn { showFav = true } else { app.showLogin = true }
            }
            .floatingPanel(id: "fav-detail", isPresented: $showFav, placement: .below(.leading)) {
                FavPopover(actions: actions) { showFav = false }
            }
            // Episodes aren't offered for download (licensed content, and the download path is UGC only).
            if model.episode == nil {
                RoundOutlineButton(icon: "arrow.down.to.line", label: L("下载")) { showDownload = true }
                    .floatingPanel(id: "download-detail", isPresented: $showDownload, placement: .below(.leading)) {
                        let page = model.page ?? d.pages.first { $0.cid == d.cid }
                        let multi = d.pages.count > 1
                        DownloadPanel(bvid: d.bvid, cid: page?.cid ?? d.cid,
                                      title: multi ? "\(d.title) - P\(page?.page ?? 1) \(page?.part ?? "")" : d.title,
                                      owner: d.ownerName, cover: d.cover,
                                      duration: page?.duration ?? d.duration) { showDownload = false }
                    }
            }
            RoundOutlineButton(icon: "text.badge.plus", label: L("稍后再看")) { actions.watchLater() }
            #if os(iOS)
            if showCastPill {
                if extDisplay.hasPhysicalExternalScreen || extDisplay.isExternalDirectActive || extDisplay.hasExternalDisplayHardwareSignal {
                    PillButton(
                        title: extDisplay.isExternalDirectActive ? L("外接中") : L("投屏"),
                        icon: "tv.and.mediabox",
                        filled: extDisplay.isExternalDirectActive
                    ) {
                        extDisplay.send(.userResumedExternalOutput)
                        extDisplay.send(.userRequestedCinemaRemote)
                    }
                } else {
                    PillLabel(title: L("投屏"), icon: "tv.and.mediabox", active: extDisplay.isExternalPlaybackActive)
                        .allowsHitTesting(false)
                        .scaleEffect(castPressed ? 0.96 : 1)
                        .animation(.easeOut(duration: 0.12), value: castPressed)
                        .overlay {
                            AirPlayFullAreaTrigger(prioritizesVideoDevices: true, isPressed: $castPressed)
                        }
                        .accessibilityLabel(L("投屏"))
                }
            }
            #endif
            RoundOutlineButton(icon: "link", label: Platform.isIOS ? L("复制链接") : L("复制链接（右键：在浏览器中打开）")) { app.copyLink(model.card) }
                .contextMenu { Button(L("在浏览器中打开")) { Platform.openURL(model.card.url) } }
        }
    }
}

private struct PillLabel: View {
    let title: String
    let icon: String
    let active: Bool
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(title).font(.system(size: 13.5, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(active ? Theme.pink : Theme.text)
        .padding(.horizontal, 18)
        .frame(height: 40)
        .overlay(Capsule().strokeBorder(active ? Theme.pink : Theme.line))
    }
}

private struct RoundOutlineButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(hover ? Theme.text : Theme.line))
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .help(label)
    }
}

private struct SidePanel: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: DetailModel
    @ObservedObject var actions: VideoActions
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let d = model.detail.map { base in actions.detail?.bvid == base.bvid ? actions.detail! : base }
        // Lazy, with the 选集 and 相关推荐 rows as its own items: only rows on screen get built, so
        // a video with 40 related cards (or hundreds of parts) doesn't build them all in one frame.
        LazyVStack(alignment: .leading, spacing: 4) {
            if let d {
                VStack(alignment: .leading, spacing: 10) {
                    // The uploader's own banner; their cover tint shows while it loads (or if they have none).
                    Color.clear.frame(height: 96)
                        .overlay(RemoteImage(url: model.ownerSpace?.banner))
                        .background(model.tint)
                        .clipped()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .bottom) {
                            Button { app.go(.space(d.ownerMid)) } label: {
                                Avatar(url: d.ownerFace, size: 56)
                                    .overlay(Circle().strokeBorder(Theme.elevated, lineWidth: 3))
                            }
                            .buttonStyle(.pressable)
                            .help(L("查看 UP 主主页"))
                            Spacer()
                            Button { actions.toggleFollow() } label: {
                                Text(d.following ? L("已关注") : L("+ 关注"))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(d.following ? Theme.text : Theme.onPrimary)
                                    .padding(.horizontal, 16).frame(height: 32)
                                    .background(d.following ? Theme.chip : Theme.primary, in: Capsule())
                            }
                            .buttonStyle(.pressable)
                        }
                        .padding(.top, -38)
                        HStack(spacing: 8) {
                            Button { app.go(.space(d.ownerMid)) } label: {
                                HStack(spacing: 4) {
                                    Text(d.ownerName).font(.system(size: 16, weight: .bold)).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text3)
                                }
                            }
                            .buttonStyle(.pressable)
                            .help(L("查看 UP 主主页"))
                            LiveBadge(uid: d.ownerMid)
                        }
                        Text(Lf("%@ 粉丝 · %@ 投稿", "\(formatCount(d.follower))", "\(formatCount(d.archiveCount))"))
                            .font(.system(size: 12.5)).foregroundStyle(Theme.text2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
                .background(Theme.elevated)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contextMenu {
                    Button(L("查看 UP 主主页")) { app.go(.space(d.ownerMid)) }
                }
                .padding(.bottom, 14)
            }

            if let s = model.season {
                EpisodeList(season: s, current: model.episode?.id) { model.select($0) }
            }

            if let d {
                if d.pages.count > 1 {
                    Group {
                        HStack {
                            Text(L("选集")).font(.system(size: 15, weight: .bold))
                            Spacer()
                            Text(verbatim: "\((model.page.flatMap { d.pages.firstIndex(of: $0) } ?? 0) + 1) / \(d.pages.count)")
                                .font(.system(size: 12)).foregroundStyle(Theme.text2)
                        }
                        .padding(.horizontal, 4).padding(.bottom, 4)
                        ForEach(d.pages) { p in
                            Button { model.select(p) } label: {
                                HStack(spacing: 10) {
                                    Text(verbatim: "P\(p.page)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text3)
                                        .frame(width: 34, alignment: .leading)
                                    Text(p.part).lineLimit(1)
                                    Spacer()
                                    Text(formatDuration(p.duration)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.text3)
                                }
                                .font(.system(size: 13))
                                .foregroundStyle(p == model.page ? Theme.pink : Theme.text)
                                .padding(.horizontal, 10).frame(minHeight: Platform.isIOS ? 44 : 36)
                                .background(p == model.page ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                }

                if !d.related.isEmpty {
                    Group {
                        HStack {
                            Text(L("相关推荐")).font(.system(size: 15, weight: .bold))
                            Spacer()
                            Button { settings.detailAutoNext.toggle() } label: {
                                Text(Lf("自动连播 %@", "\(settings.detailAutoNext ? L("开") : L("关"))"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(settings.detailAutoNext ? Theme.pink : Theme.text2)
                            }
                            .buttonStyle(.pressable)
                        }
                        .padding(.horizontal, 4).padding(.bottom, 4)
                        .padding(.top, d.pages.count > 1 ? 14 : 0)
                        ForEach(d.related) { r in
                            Button { app.open(r) } label: { RelatedRow(card: r) }
                                .buttonStyle(.pressableCard)
                                .contextMenu { CardMenu(card: r) }
                        }
                    }
                }
            }
        }
    }
}

private struct RelatedRow: View {
    let card: VideoCard
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 120, height: 68)
                .overlay(RemoteImage(url: thumbnail(card.cover, width: 260)))
                .overlay(alignment: .bottomTrailing) { DurationBadge(seconds: card.duration).scaleEffect(0.9) }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).font(.system(size: 13)).lineLimit(2).lineSpacing(1)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    OwnerLink(name: card.owner, mid: card.ownerMid, font: .system(size: 11.5))
                    Text(" · " + Lf("%@ 播放", "\(formatCount(card.views))")).font(.system(size: 11.5)).foregroundStyle(Theme.meta).lineLimit(1)
                }
            }
            .frame(height: 68, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(hover ? Theme.elevated : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

private struct SixteenNine: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.aspectRatio(16 / 9, contentMode: .fit) } else { content }
    }
}

#if os(iOS)
/// Dedicated 56pt full-row creator card on iPadOS: unambiguous UP tap on the left, + 关注 button on the right.
private struct iPadUPHeroBar: View {
    let detail: VideoDetail
    @ObservedObject var actions: VideoActions
    @EnvironmentObject var app: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Button { app.go(.space(detail.ownerMid)) } label: {
                HStack(spacing: 11) {
                    Avatar(url: detail.ownerFace, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(detail.ownerName)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            LiveBadge(uid: detail.ownerMid)
                        }
                        Text(Lf("%@ 粉丝 · %@ 投稿", "\(formatCount(detail.follower))", "\(formatCount(detail.archiveCount))"))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.text3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { actions.toggleFollow() } label: {
                Text(detail.following ? L("已关注") : L("+ 关注"))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(detail.following ? Theme.text : Theme.onPrimary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(detail.following ? Theme.chip : Theme.primary, in: Capsule())
                    .touchHitTarget(44)
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Touch-friendly landscape drawer row: single-intent tap opens video, sibling ··· menu opens UP/actions.
private struct iPadRelatedRow: View {
    let card: VideoCard
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 10) {
                    Color.clear
                        .frame(width: 132, height: 74)
                        .overlay(RemoteImage(url: thumbnail(card.cover, width: 320)))
                        .overlay(alignment: .bottomTrailing) {
                            DurationBadge(seconds: card.duration, radius: 5)
                                .scaleEffect(0.92)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(card.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .lineSpacing(1.5)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            if !card.owner.isEmpty {
                                Text(card.owner).lineLimit(1)
                            }
                            if let views = card.views {
                                Text((card.owner.isEmpty ? "" : " · ") + Lf("%@ 播放", "\(formatCount(views))"))
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.meta)
                    }
                    .frame(height: 74, alignment: .topLeading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressableCard)

            Menu {
                CardMenu(card: card)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 4)
        .padding(.leading, 4)
    }
}
#endif
