#if os(iOS)
import SwiftUI

// MARK: - Vertical Video Feed Queue Model

@MainActor
final class PhonePortraitFeedModel: ObservableObject {
    @Published private(set) var items: [VideoCard]
    @Published private(set) var index: Int = 0
    @Published private(set) var current: PlayerController?
    @Published private(set) var currentDetail: VideoDetail?
    @Published var ownerFollowing: Bool?
    @Published private(set) var fetchingMore = false

    private var players: [String: PlayerController] = [:]
    private var details: [String: VideoDetail] = [:]
    private var positions: [String: Double] = [:]
    private var fetchRound = 0
    private var popularPage = 1
    private var closed = false

    var currentItem: VideoCard? { items.indices.contains(index) ? items[index] : nil }
    var canGoPrevious: Bool { index > 0 }
    var canGoNext: Bool { index + 1 < items.count }

    init(seedCard: VideoCard, adoptedPlayer: PlayerController? = nil, adoptedDetail: VideoDetail? = nil) {
        var initialCard = seedCard
        if let adoptedDetail {
            initialCard = Self.enrichedCard(seedCard, with: adoptedDetail)
            self.details[seedCard.bvid] = adoptedDetail
            self.currentDetail = adoptedDetail
            self.ownerFollowing = adoptedDetail.following
        }
        self.items = [initialCard]
        if let adoptedDetail {
            AppModel.shared.nowActions.detail = adoptedDetail
            // Immediately harvest any portrait videos from related recommendations.
            self.appendPortraitCandidates(adoptedDetail.related)
        }
        if let adoptedPlayer {
            self.players[seedCard.bvid] = adoptedPlayer
            self.current = adoptedPlayer
        }
    }

    private static func enrichedCard(_ card: VideoCard, with d: VideoDetail) -> VideoCard {
        var c = card
        if c.title.isEmpty { c.title = d.title }
        if c.cover == nil { c.cover = d.cover }
        if c.owner.isEmpty { c.owner = d.ownerName }
        if c.ownerFace == nil { c.ownerFace = d.ownerFace }
        if c.ownerMid == nil || c.ownerMid == 0 { c.ownerMid = d.ownerMid }
        if c.cid == nil || c.cid == 0 { c.cid = d.cid }
        if c.aid == nil || c.aid == 0 { c.aid = d.aid }
        if c.duration == 0 { c.duration = d.duration }
        if c.dimension == nil { c.dimension = d.dimension }
        return c
    }

    func start() async {
        guard !closed else { return }
        if current == nil {
            activate(index: index, userInitiated: true)
        } else if let c = current, let item = currentItem {
            configureEndHandler(for: c, bvid: item.bvid)
            AppModel.shared.setNowPlaying(c, card: item, context: .video, userInitiated: true)
            if let d = currentDetail {
                AppModel.shared.nowActions.detail = d
            }
            if c.phase == .ready {
                c.play()
            } else if c.phase == .idle {
                // Adopted player may still be idle if DetailModel.start() was cancelled during handoff.
                if let d = currentDetail {
                    c.load(bvid: d.bvid, cid: d.cid, aid: d.aid, autoplay: true, resume: false)
                } else if let cid = item.cid, cid > 0 {
                    c.load(bvid: item.bvid, cid: cid, aid: item.aid, episode: item.episode, autoplay: true, resume: false)
                } else {
                    Task { await loadDetail(for: item) }
                }
            }
            if currentDetail == nil {
                Task { await loadDetail(for: item) }
            }
        }
        if items.count < 5 {
            Task { await fetchMorePortraitVideos() }
        }
    }

    func next() {
        if index + 1 < items.count {
            move(to: index + 1)
        } else {
            Task {
                await fetchMorePortraitVideos()
                if index + 1 < items.count {
                    move(to: index + 1)
                } else {
                    AppModel.shared.notify(L("暂时没有更多竖屏推荐"))
                }
            }
        }
    }

    func previous() {
        guard index > 0 else { return }
        move(to: index - 1)
    }

    private func move(to target: Int) {
        guard items.indices.contains(target), target != index else { return }
        rememberPosition()
        index = target
        activate(index: target, userInitiated: true)
        if items.count - 1 - index < 3 {
            Task { await fetchMorePortraitVideos() }
        }
    }

    private func rememberPosition() {
        guard let c = current, let item = currentItem else { return }
        let t = c.clock.time, d = c.clock.duration
        if t > 2, d == 0 || t < d - 3 {
            positions[item.bvid] = t
        } else {
            positions[item.bvid] = nil
        }
    }

    private func activate(index i: Int, userInitiated: Bool) {
        guard !closed, items.indices.contains(i) else { return }
        let item = items[i]
        let saved = positions[item.bvid]

        // Pause all other players
        for (k, p) in players where k != item.bvid {
            p.pause()
        }

        let player = controller(for: item, autoplay: true, startAt: saved)
        configureEndHandler(for: player, bvid: item.bvid)
        current = player
        currentDetail = details[item.bvid]
        ownerFollowing = currentDetail?.following

        if player.phase == .ready {
            if let saved, abs(player.clock.time - saved) > 1 {
                player.seek(to: saved)
            } else if player.clock.duration > 0, player.clock.time > player.clock.duration - 3 {
                player.seek(to: 0)
            }
            player.play()
        }

        AppModel.shared.setNowPlaying(player, card: item, context: .video, userInitiated: userInitiated)
        if let d = details[item.bvid] {
            AppModel.shared.nowActions.detail = d
        } else {
            Task { await loadDetail(for: item) }
        }
        preloadNeighbors()
    }

    private func controller(for item: VideoCard, autoplay: Bool, startAt: Double? = nil) -> PlayerController {
        if let existing = players[item.bvid] { return existing }
        // Adopt AppModel.nowPlaying if it's already playing this exact video
        if let now = AppModel.shared.nowPlaying, AppModel.shared.nowCard?.bvid == item.bvid {
            players[item.bvid] = now
            return now
        }
        let p = PlayerController()
        players[item.bvid] = p
        if let cid = item.cid, cid > 0 {
            p.load(bvid: item.bvid, cid: cid, aid: item.aid, episode: item.episode, autoplay: autoplay, resume: false, startAt: startAt)
        } else {
            // Fetch detail first to obtain cid
            Task {
                if let d = await fetchDetail(bvid: item.bvid), !closed {
                    p.load(bvid: d.bvid, cid: d.cid, aid: d.aid, autoplay: autoplay && currentItem?.bvid == item.bvid, resume: false, startAt: startAt)
                }
            }
        }
        return p
    }

    private func configureEndHandler(for player: PlayerController, bvid: String) {
        player.onEnd = { [weak self, weak player] in
            guard let self, let player, self.current === player, self.currentItem?.bvid == bvid else { return }
            if AppSettings.shared.featuredAutoNext, self.canGoNext {
                self.next()
            } else {
                // Smooth TikTok/Shorts-style loop
                player.seek(to: 0)
                player.play()
            }
        }
    }

    private func loadDetail(for item: VideoCard) async {
        guard let d = await fetchDetail(bvid: item.bvid), !closed else { return }
        if let idx = items.firstIndex(where: { $0.bvid == item.bvid }) {
            items[idx] = Self.enrichedCard(items[idx], with: d)
        }
        if currentItem?.bvid == item.bvid {
            currentDetail = d
            ownerFollowing = d.following
            AppModel.shared.nowActions.detail = d
            AppModel.shared.stageRelated(d)
            if let p = players[item.bvid] {
                p.adoptAid(d.aid)
                if p.phase == .idle {
                    p.load(bvid: d.bvid, cid: d.cid, aid: d.aid, autoplay: true, resume: false)
                }
            }
        }
        appendPortraitCandidates(d.related)
        preloadNeighbors()
    }

    private func fetchDetail(bvid: String) async -> VideoDetail? {
        if let cached = details[bvid] { return cached }
        guard let d = try? await BiliAPI.shared.detail(bvid: bvid) else { return nil }
        details[bvid] = d
        return d
    }

    private func preloadNeighbors() {
        let keepIndices = [index - 1, index, index + 1].filter(items.indices.contains)
        let keepIDs = Set(keepIndices.map { items[$0].bvid })
        for (k, p) in players where !keepIDs.contains(k) && p !== AppModel.shared.nowPlaying {
            p.stop()
            players[k] = nil
        }
        if index + 1 < items.count {
            let nextItem = items[index + 1]
            if nextItem.cid != nil {
                _ = controller(for: nextItem, autoplay: false)
            }
        }
    }

    private func appendPortraitCandidates(_ cards: [VideoCard]) {
        var seen = Set(items.map(\.bvid))
        let vertical = cards.filter { $0.isPortrait && seen.insert($0.bvid).inserted }
        if !vertical.isEmpty {
            items.append(contentsOf: vertical)
        }
    }

    /// Replenishes the swipe queue exclusively with verified vertical (portrait) videos.
    func fetchMorePortraitVideos() async {
        guard !fetchingMore, !closed else { return }
        fetchingMore = true
        defer { fetchingMore = false }

        var added = 0
        for _ in 0..<4 where added < 5 && !closed {
            fetchRound += 1
            var batch: [VideoCard] = []
            // Prefer mobile app feed when authorized (higher vertical video density), else web recommend + popular
            if AppSettings.shared.appFeed, AppFeedAuth.shared.authorized,
               let token = try? await AppFeedAuth.shared.validToken(),
               let res = try? await AppAPI.feed(token: token, idx: 0, pull: true, flush: fetchRound) {
                batch = res.cards
            }
            if batch.isEmpty {
                let wp = FeedIntelligenceStore.shared.nextWebParams()
                if let rcmd = try? await BiliAPI.shared.homeRecommend(
                    freshIdx: wp.freshIdx,
                    freshIdx1h: wp.freshIdx1h,
                    brush: wp.brush,
                    lastShowlist: wp.lastShowlist
                ) {
                    batch += rcmd
                }
            }
            if batch.filter(\.isPortrait).isEmpty {
                if let pop = try? await BiliAPI.shared.popular(page: popularPage) {
                    popularPage += 1
                    batch += pop.items
                }
            }
            let before = items.count
            appendPortraitCandidates(batch)
            added += items.count - before
        }
        preloadNeighbors()
    }

    func toggleFollow() {
        let mid = currentDetail?.ownerMid ?? currentItem?.ownerMid ?? 0
        guard mid > 0 else { return }
        guard AppModel.shared.account.loggedIn else {
            AppModel.shared.showLogin = true
            return
        }
        let target = !(ownerFollowing ?? false)
        Task {
            do {
                try await BiliAPI.shared.follow(mid: mid, target)
                ownerFollowing = target
                if var d = currentDetail {
                    d.following = target
                    currentDetail = d
                    details[d.bvid] = d
                }
                AppModel.shared.notify(target ? L("已关注") : L("已取消关注"))
            } catch {
                AppModel.shared.notify(error.localizedDescription)
            }
        }
    }

    /// Exit back to original page and stop playback cleanly (TikTok / Bilibili Story behavior).
    func stopAllForExit() {
        closed = true
        for p in players.values {
            p.onEnd = nil
            p.stop()
        }
        players.removeAll()
        AppModel.shared.closeNowPlaying()
    }

    /// Hand off the currently playing controller to the floating mini-player and stop preloaded neighbors.
    func detachForMiniPlayer() {
        closed = true
        let keep = current
        keep?.onEnd = nil
        for p in players.values where p !== keep {
            p.onEnd = nil
            p.stop()
        }
        players.removeAll()
    }
}

// MARK: - Dedicated Full-Screen Portrait Video View (TikTok / Bilibili Story Style)

struct PhonePortraitVideoView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var actions: VideoActions
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @StateObject private var model: PhonePortraitFeedModel
    @StateObject private var comments = CommentsModel()

    let onSwitchToClassicDetail: ((VideoCard) -> Void)?

    @State private var aspectFill = false
    @State private var swipeOffset: CGFloat = 0
    @State private var zoomBanner: String?
    @State private var expandTitle = false
    @State private var longPressFastForward = false
    @State private var likeBurstVisible = false
    @State private var likeBurstLocation: CGPoint = .zero

    @State private var showCommentsSheet = false
    @State private var showCoinSheet = false
    @State private var showFavSheet = false
    @State private var showDownloadSheet = false
    @State private var activeModal: PortraitModal?

    private enum PortraitModal: String, Identifiable {
        case quality, speed, danmakuSettings, composeDanmaku, more
        var id: String { rawValue }
    }

    init(
        seedCard: VideoCard,
        adoptedPlayer: PlayerController? = nil,
        adoptedDetail: VideoDetail? = nil,
        actions: VideoActions,
        onSwitchToClassicDetail: ((VideoCard) -> Void)? = nil
    ) {
        self.actions = actions
        self.onSwitchToClassicDetail = onSwitchToClassicDetail
        _model = StateObject(wrappedValue: PhonePortraitFeedModel(
            seedCard: seedCard,
            adoptedPlayer: adoptedPlayer,
            adoptedDetail: adoptedDetail
        ))
    }

    private func exitAndStop() {
        Haptics.impact(.light)
        model.stopAllForExit()
        app.leaveVideos()
    }

    private func minimizeToDock() {
        Haptics.impact(.light)
        model.detachForMiniPlayer()
        app.leaveVideos()
    }

    private var activeCoverURL: URL? {
        model.currentDetail?.cover ?? model.currentItem?.cover
    }

    var body: some View {
        ZStack {
            // Layer 1: Full-bleed dark video stage (extends edge-to-edge under Dynamic Island & Home Indicator)
            GeometryReader { g in
                let w = g.size.width
                let h = g.size.height

                ZStack {
                    Color.black
                    if let cover = activeCoverURL {
                        RemoteImage(url: thumbnail(cover, width: 320))
                            .frame(width: w, height: h)
                            .scaleEffect(1.25)
                            .blur(radius: 56)
                            .opacity(0.28)
                            .clipped()
                            .allowsHitTesting(false)
                    }

                    if let player = model.current {
                        let externalActive = player.isExternalPlaybackActive || extDisplay.isExternalDirectActive

                        // Video layer: default full-width aspect-fit (zero horizontal black bars, zero subtitle crop),
                        // pinch toggles edge-to-edge aspect-fill.
                        ZStack {
                            if let cover = activeCoverURL {
                                PhonePortraitPosterBackdrop(controller: player, cover: cover, aspectFill: aspectFill)
                                    .frame(width: w, height: h)
                                    .clipped()
                            }

                            PlayerPicture(controller: player, mode: .normal, aspectFill: aspectFill)
                                .frame(width: w, height: h)
                                .clipped()

                            if !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku && settings.danmakuOn {
                                DanmakuOverlay(
                                    controller: player,
                                    topInset: 112,
                                    bottomInset: 230
                                )
                                .frame(width: w, height: h)
                            }

                            if externalActive {
                                Color.black
                                ExternalPlaybackOverlay(qualityText: player.badge)
                            }

                            InteractiveOverlay(controller: player)
                            PhaseOverlay(controller: player)
                            FlashView(controller: player)

                            // Subtle centered Play icon when paused
                            PhonePortraitPausedOverlay(player: player)
                        }
                        .frame(width: w, height: h)
                        .offset(y: swipeOffset * 0.52)
                        .scaleEffect(1 - min(abs(swipeOffset) / max(h, 600), 0.06))
                        .contentShape(Rectangle())
                        // Single tap = Play/Pause, Double tap = Like burst, Long press = 2x speed, Pinch = Fit/Fill
                        .onTapGesture(count: 2) {
                            Haptics.impact(.medium)
                            if !actions.relation.like { actions.toggleLike() }
                            triggerLikeBurst(at: CGPoint(x: w / 2, y: h / 2))
                        }
                        .onTapGesture(count: 1) {
                            Haptics.impact(.light)
                            player.togglePlay()
                        }
                        .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                            if pressing {
                                if !longPressFastForward {
                                    longPressFastForward = true
                                    player.setTransientFastForward(true)
                                    Haptics.impact(.light)
                                }
                            } else if longPressFastForward {
                                longPressFastForward = false
                                player.setTransientFastForward(false)
                            }
                        }, perform: {})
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
                        // Vertical swipe to switch to next/previous portrait video (avoids left 26pt back edge)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 20)
                                .onChanged { v in
                                    guard v.startLocation.x > 26 else { return }
                                    guard abs(v.translation.height) > abs(v.translation.width) * 1.25 else { return }
                                    swipeOffset = v.translation.height * 0.65
                                }
                                .onEnded { v in
                                    guard abs(swipeOffset) > 0.5 else { return }
                                    let dy = v.translation.height
                                    let pred = v.predictedEndTranslation.height
                                    withAnimation(Motion.smooth) { swipeOffset = 0 }
                                    guard abs(dy) > abs(v.translation.width) * 1.2 else { return }
                                    if pred < -115 || dy < -60 {
                                        Haptics.impact(.light)
                                        expandTitle = false
                                        model.next()
                                    } else if (pred > 115 || dy > 60), model.canGoPrevious {
                                        Haptics.impact(.light)
                                        expandTitle = false
                                        model.previous()
                                    }
                                }
                        )

                        // Top & Bottom subtle legibility scrims
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 124)
                            Spacer()
                            LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                                .frame(height: 250)
                        }
                        .allowsHitTesting(false)

                        // Double-tap heart burst
                        if likeBurstVisible {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 84, weight: .bold))
                                .foregroundStyle(Theme.pink)
                                .shadow(color: .black.opacity(0.4), radius: 12)
                                .position(likeBurstLocation)
                                .transition(.scale(scale: 0.4).combined(with: .opacity))
                                .allowsHitTesting(false)
                        }
                    } else {
                        ProgressView().controlSize(.large).tint(.white)
                    }
                }
                .frame(width: w, height: h)
                .clipped()
            }
            .ignoresSafeArea()

            // Layer 2: Safe-area respecting chrome (guaranteed below Dynamic Island & above Home Indicator)
            if let player = model.current, let item = model.currentItem {
                ZStack {
                    if longPressFastForward {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill").font(.system(size: 12, weight: .bold))
                            Text(L("2.0× 快进中")).font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(.top, 52)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                    } else if let zoomBanner {
                        Text(zoomBanner)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.72), in: Capsule())
                            .allowsHitTesting(false)
                    }

                    VStack(spacing: 8) {
                        topBar

                        Spacer(minLength: 0)

                        HStack(alignment: .bottom, spacing: 12) {
                            bottomMetaBlock(item: item)
                            rightActionRail(item: item)
                        }
                        .padding(.horizontal, 14)

                        PhonePortraitBottomControlsBar(
                            controller: player,
                            onComposeDanmaku: {
                                Haptics.impact(.light)
                                activeModal = .composeDanmaku
                            },
                            onOpenQuality: {
                                Haptics.selection()
                                activeModal = .quality
                            },
                            onOpenSpeed: {
                                Haptics.selection()
                                activeModal = .speed
                            }
                        )
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                    }
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        // Native iOS left-edge swipe-right back gesture (exits portrait mode & stops playback)
        .overlay(alignment: .leading) {
            iPadEdgeBackOverlay(enabled: !showCommentsSheet && !showCoinSheet && !showFavSheet && !showDownloadSheet && activeModal == nil) {
                exitAndStop()
            }
            .ignoresSafeArea()
        }
        .task { await model.start() }
        .onDisappear {
            if longPressFastForward {
                longPressFastForward = false
                model.current?.setTransientFastForward(false)
            }
        }
        .task(id: showCommentsSheet ? (model.currentDetail?.aid ?? model.currentItem?.aid) : nil) {
            guard showCommentsSheet, let aid = model.currentDetail?.aid ?? model.currentItem?.aid else { return }
            let upMid = model.currentDetail?.ownerMid ?? model.currentItem?.ownerMid
            let total = model.currentDetail?.stat.reply
            comments.reset(aid: aid, upMid: upMid, total: total)
            if comments.comments.isEmpty && !comments.end {
                await comments.reload()
            }
        }
        // Comments Half/Full Sheet (video keeps playing cleanly!)
        .sheet(isPresented: $showCommentsSheet) {
            NavigationStack {
                ScrollView {
                    CommentsSection(model: comments)
                        .padding(14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(model.currentDetail.map { "\(L("评论")) \(formatCount($0.stat.reply))" } ?? L("评论"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("完成")) { showCommentsSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle(forceDark: true)
        }
        .sheet(isPresented: $showCoinSheet) {
            NavigationStack {
                VStack(spacing: 14) {
                    Text(actions.relation.coin > 0
                         ? Lf("已投 %@ 枚硬币", "\(actions.relation.coin)")
                         : L("选择投币数量（同时点赞）"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                    HStack(spacing: 14) {
                        portraitCoinButton(count: 1, enabled: actions.relation.coin < 2)
                        portraitCoinButton(count: 2, enabled: actions.relation.coin < 1)
                    }
                    Spacer()
                }
                .padding(20)
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("投币"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("取消")) { showCoinSheet = false }
                    }
                }
            }
            .presentationDetents([.height(220)])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle(forceDark: true)
        }
        .sheet(isPresented: $showFavSheet) {
            NavigationStack {
                ScrollView {
                    FavPopover(actions: actions) { showFavSheet = false }
                        .padding(14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("收藏到"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle(forceDark: true)
        }
        .sheet(isPresented: $showDownloadSheet) {
            if let d = model.currentDetail, let player = model.current {
                NavigationStack {
                    ScrollView {
                        DownloadPanel(
                            bvid: d.bvid,
                            cid: player.cid,
                            title: d.title,
                            owner: d.ownerName,
                            cover: d.cover,
                            duration: d.duration
                        ) {
                            showDownloadSheet = false
                        }
                        .padding(12)
                    }
                    .background(Theme.panel.ignoresSafeArea())
                    .navigationTitle(L("离线缓存"))
                    .navigationBarTitleDisplayMode(.inline)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .phoneSheetStyle(forceDark: true)
            }
        }
        .sheet(item: $activeModal) { modal in
            if let player = model.current {
                portraitModalContent(modal, player: player)
                    .phoneSheetStyle(forceDark: true)
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Button { exitAndStop() } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.32), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            if model.items.count > 1 {
                Text("\(model.index + 1) / \(model.items.count)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.32), in: Capsule())
            }

            Spacer()

            // Optional minimize to bottom mini-player (A2: user can keep playing in background dock)
            Button { minimizeToDock() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.32), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(L("收到底栏继续播"))

            Button {
                Haptics.selection()
                settings.danmakuOn.toggle()
            } label: {
                Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(settings.danmakuOn ? Theme.pink : .white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.32), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            Button {
                Haptics.impact(.light)
                activeModal = .more
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.32), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .background {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture {}
        }
    }

    // MARK: - Bottom Left Metadata Block

    private func bottomMetaBlock(item: VideoCard) -> some View {
        let ownerName = (model.currentDetail?.ownerName.isEmpty == false ? model.currentDetail?.ownerName : nil) ?? item.owner
        let ownerMid = model.currentDetail?.ownerMid ?? item.ownerMid ?? 0
        let title = (model.currentDetail?.title.isEmpty == false ? model.currentDetail?.title : nil) ?? item.title
        let desc = model.currentDetail?.desc.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageCount = model.currentDetail?.pages.count ?? 0

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Button {
                    if ownerMid > 0 {
                        model.detachForMiniPlayer()
                        app.go(.space(ownerMid))
                    }
                } label: {
                    Text("@\(ownerName.isEmpty ? L("UP 主") : ownerName)")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                }
                .buttonStyle(.plain)

                if model.ownerFollowing == false && ownerMid > 0 {
                    Button {
                        Haptics.impact(.light)
                        model.toggleFollow()
                    } label: {
                        Text(L("+ 关注"))
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Theme.pink, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }

                if pageCount > 1, let onSwitch = onSwitchToClassicDetail {
                    Button {
                        Haptics.impact(.light)
                        model.detachForMiniPlayer()
                        onSwitch(item)
                    } label: {
                        Text(Lf("选集 %@P ›", "\(pageCount)"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }
            }

            Button {
                withAnimation(Motion.snappy) { expandTitle.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(expandTitle ? 6 : 2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                    if expandTitle && !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
    }

    // MARK: - Right Vertical Action Rail

    private func rightActionRail(item: VideoCard) -> some View {
        let face = model.currentDetail?.ownerFace ?? item.ownerFace
        let ownerMid = model.currentDetail?.ownerMid ?? item.ownerMid ?? 0
        let likeCount = actions.detail.map { formatCount($0.stat.like) } ?? L("赞")
        let coinCount = actions.detail.map { formatCount($0.stat.coin) } ?? L("投币")
        let favCount = actions.detail.map { formatCount($0.stat.favorite) } ?? L("收藏")
        let replyCount = actions.detail.map { formatCount($0.stat.reply) } ?? L("评论")

        return VStack(spacing: 14) {
            // Avatar + quick follow badge
            ZStack(alignment: .bottom) {
                Button {
                    if ownerMid > 0 {
                        model.detachForMiniPlayer()
                        app.go(.space(ownerMid))
                    }
                } label: {
                    Avatar(url: face, size: 46)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                }
                .buttonStyle(.pressable)

                if model.ownerFollowing == false && ownerMid > 0 {
                    Button {
                        Haptics.impact(.light)
                        model.toggleFollow()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .black))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Theme.pink, in: Circle())
                            .overlay(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.pressable)
                    .offset(y: 9)
                }
            }
            .padding(.bottom, 6)

            railAction(
                icon: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup.fill",
                label: likeCount,
                active: actions.relation.like
            ) {
                Haptics.impact(.light)
                actions.toggleLike()
            }

            railAction(
                icon: "bitcoinsign.circle.fill",
                label: coinCount,
                active: actions.relation.coin > 0
            ) {
                Haptics.impact(.light)
                showCoinSheet = true
            }

            railAction(
                icon: "star.fill",
                label: favCount,
                active: actions.relation.favorite
            ) {
                Haptics.impact(.light)
                showFavSheet = true
            }

            railAction(
                icon: "bubble.right.fill",
                label: replyCount,
                active: false
            ) {
                Haptics.impact(.light)
                showCommentsSheet = true
            }

            railAction(
                icon: "arrowshape.turn.up.right.fill",
                label: L("分享"),
                active: false
            ) {
                Haptics.impact(.light)
                app.copyLink(item)
            }
        }
        .padding(.bottom, 2)
    }

    private func railAction(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : .white)
                    .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                    .frame(width: 44, height: 34)
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : .white.opacity(0.92))
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                    .lineLimit(1)
            }
            .frame(minWidth: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    // MARK: - Modals

    @ViewBuilder private func portraitModalContent(_ modal: PortraitModal, player: PlayerController) -> some View {
        switch modal {
        case .quality:
            PhonePlayerModalRouter(sheet: .quality, controller: player, onDismiss: { activeModal = nil }, onDownload: nil)
        case .speed:
            PhonePlayerModalRouter(sheet: .speed, controller: player, onDismiss: { activeModal = nil }, onDownload: nil)
        case .danmakuSettings:
            PhonePlayerModalRouter(sheet: .danmakuSettings, controller: player, onDismiss: { activeModal = nil }, onDownload: nil)
        case .composeDanmaku:
            PhonePlayerModalRouter(sheet: .composeDanmaku, controller: player, onDismiss: { activeModal = nil }, onDownload: nil)
        case .more:
            portraitMoreSheet(player: player)
        }
    }

    private func portraitMoreSheet(player: PlayerController) -> some View {
        let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        return NavigationStack {
            List {
                Section(L("画面与倍速")) {
                    Picker(L("画面填充"), selection: $aspectFill) {
                        Text(L("原始比例（不裁字幕）")).tag(false)
                        Text(L("铺满全屏（无黑边）")).tag(true)
                    }
                    .listRowBackground(Theme.raised)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(speeds, id: \.self) { sp in
                                PhoneFilterChip(title: String(format: "%gx", sp), selected: abs(player.rate - sp) < 0.01) {
                                    player.setRate(sp)
                                }
                            }
                        }
                    }
                    .listRowBackground(Theme.raised)
                }

                Section(L("播放与弹幕")) {
                    Button {
                        activeModal = .quality
                    } label: {
                        HStack {
                            Label(L("切换画质"), systemImage: "tv")
                            Spacer()
                            let qn = player.video?.id ?? player.clipQuality ?? 0
                            Text(qn > 0 ? shortQuality(qn) : L("自动"))
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.pink)
                        }
                    }
                    .listRowBackground(Theme.raised)

                    Button {
                        activeModal = .danmakuSettings
                    } label: {
                        Label(L("弹幕设置与屏蔽"), systemImage: "slider.horizontal.3")
                    }
                    .listRowBackground(Theme.raised)

                    Toggle(L("画质增强（超分辨率）"), isOn: $settings.superResolution)
                        .tint(Theme.pink)
                        .listRowBackground(Theme.raised)
                    Toggle(L("响度均衡"), isOn: $settings.audioLoudness)
                        .tint(Theme.pink)
                        .listRowBackground(Theme.raised)
                    Toggle(L("播完自动切下一个"), isOn: $settings.featuredAutoNext)
                        .tint(Theme.pink)
                        .listRowBackground(Theme.raised)
                }

                Section(L("操作")) {
                    Button {
                        activeModal = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { minimizeToDock() }
                    } label: {
                        Label(L("收到底栏继续播放"), systemImage: "chevron.down.circle")
                    }
                    .listRowBackground(Theme.raised)

                    if let item = model.currentItem, let onSwitch = onSwitchToClassicDetail {
                        Button {
                            activeModal = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                model.detachForMiniPlayer()
                                onSwitch(item)
                            }
                        } label: {
                            Label(L("查看完整详情与分 P"), systemImage: "doc.text.magnifyingglass")
                        }
                        .listRowBackground(Theme.raised)
                    }

                    if model.currentDetail != nil {
                        Button {
                            activeModal = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showDownloadSheet = true }
                        } label: {
                            Label(L("离线缓存视频"), systemImage: "arrow.down.circle")
                        }
                        .listRowBackground(Theme.raised)
                    }

                    if let item = model.currentItem {
                        Button {
                            app.copyLink(item)
                            activeModal = nil
                        } label: {
                            Label(L("复制视频链接"), systemImage: "link")
                        }
                        .listRowBackground(Theme.raised)

                        Button {
                            Platform.openURL(item.url)
                            activeModal = nil
                        } label: {
                            Label(L("在浏览器中打开"), systemImage: "safari")
                        }
                        .listRowBackground(Theme.raised)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("更多选项"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("完成")) { activeModal = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func portraitCoinButton(count: Int, enabled: Bool) -> some View {
        Button {
            Haptics.success()
            actions.coin(count)
            showCoinSheet = false
        } label: {
            VStack(spacing: 8) {
                Image(systemName: count == 1 ? "bitcoinsign.circle" : "bitcoinsign.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(enabled ? Theme.pink : Theme.text3)
                Text(Lf("投 %@ 枚硬币", "\(count)"))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(enabled ? Theme.text : Theme.text3)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 100)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
    }

    private func triggerLikeBurst(at pt: CGPoint) {
        likeBurstLocation = pt
        withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
            likeBurstVisible = true
        }
        Task {
            try? await Task.sleep(for: .seconds(0.65))
            withAnimation(.easeOut(duration: 0.22)) { likeBurstVisible = false }
        }
    }

    private func showZoomBanner(_ text: String) {
        withAnimation(Motion.snappy) { zoomBanner = text }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if zoomBanner == text {
                withAnimation(.easeOut(duration: 0.25)) { zoomBanner = nil }
            }
        }
    }
}

// MARK: - Isolated Player & Clock Observers

private struct PhonePortraitPosterBackdrop: View {
    @ObservedObject var controller: PlayerController
    let cover: URL
    let aspectFill: Bool

    var body: some View {
        if controller.phase != .ready {
            RemoteImage(url: thumbnail(cover, width: 720), contentMode: aspectFill ? .fill : .fit, showPlaceholder: false)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

private struct PhonePortraitBottomControlsBar: View {
    @ObservedObject var controller: PlayerController
    let onComposeDanmaku: () -> Void
    let onOpenQuality: () -> Void
    let onOpenSpeed: () -> Void

    private var qualityText: String {
        let qn = controller.video?.id ?? controller.clipQuality ?? 0
        return qn > 0 ? shortQuality(qn) : L("画质")
    }

    var body: some View {
        VStack(spacing: 6) {
            PhonePortraitScrubberBar(controller: controller)

            HStack(spacing: 8) {
                Button(action: onComposeDanmaku) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 12, weight: .semibold))
                        Text(L("发条弹幕…"))
                            .font(.system(size: 12.5))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.pressable)

                Button(action: onOpenQuality) {
                    Text(qualityText)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Theme.pink)
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .background(.black.opacity(0.45), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                }
                .buttonStyle(.pressable)
                .fixedSize()

                Button(action: onOpenSpeed) {
                    Text(controller.rate == 1 ? L("倍速") : String(format: "%gx", controller.rate))
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(controller.rate == 1 ? .white : Theme.pink)
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .background(.black.opacity(0.45), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                }
                .buttonStyle(.pressable)
                .fixedSize()
            }
        }
        .background {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture {}
        }
    }
}

private struct PhonePortraitPausedOverlay: View {
    @ObservedObject var player: PlayerController
    @ObservedObject var clock: PlaybackClock
    init(player: PlayerController) {
        self.player = player
        self.clock = player.clock
    }
    var body: some View {
        if !clock.playing && !clock.waiting && player.phase == .ready {
            Image(systemName: "play.fill")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .shadow(color: .black.opacity(0.45), radius: 14)
                .allowsHitTesting(false)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }
}

private struct PhonePortraitScrubberBar: View {
    @ObservedObject var controller: PlayerController
    @ObservedObject var clock: PlaybackClock
    init(controller: PlayerController) {
        self.controller = controller
        self.clock = controller.clock
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(formatTime(clock.time))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize()
            Scrubber(
                time: clock.time,
                duration: clock.duration,
                buffered: clock.buffered,
                style: .bar,
                compactInline: true
            ) { t in
                controller.seek(to: t)
            }
            Text(formatTime(clock.duration))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize()
        }
    }
}
#endif
