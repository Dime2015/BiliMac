#if os(iOS)
import SwiftUI

/// Dedicated iPhone Portrait Video & Bangumi Detail Page.
struct PhoneVideoDetailView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var detailDrag = DetailDragCoordinator.shared
    @ObservedObject private var hero = HeroTransitionCoordinator.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @StateObject private var model: DetailModel

    @State private var selectedTab: Tab = .overview
    @State private var expandDesc = false
    @State private var showCoinSheet = false
    @State private var showFavSheet = false
    @State private var showDownloadSheet = false
    @State private var playerHeroAnchor = HeroAnchorRef()
    @State private var playerFrameInPage: CGRect = .zero

    private enum Tab: String, CaseIterable {
        case overview, comments, episodes
    }

    init(card: VideoCard) {
        _model = StateObject(wrappedValue: DetailModel(card: card))
    }

    private var hasEpisodes: Bool {
        if let s = model.season, !s.episodes.isEmpty { return true }
        if let d = model.detail, d.pages.count > 1 { return true }
        return false
    }

    var body: some View {
        GeometryReader { g in
            let dragActive = detailDrag.isDragging || detailDrag.isDismissing || detailDrag.dragOffset > 0.5
            let p = detailDrag.progress(for: max(360, g.size.height))

            VStack(spacing: 0) {
                TopPullGrabberBar(dragOffset: detailDrag.dragOffset, isDarkSurface: true)
                    .background(Color.black)

                PhoneInlinePlayer(
                    controller: model.player,
                    onBack: {
                        Haptics.impact(.light)
                        app.leaveVideos()
                    },
                    onMinimize: {
                        Haptics.impact(.light)
                        app.leaveVideos()
                    },
                    onFullscreen: {
                        app.toggleAppFull()
                    },
                    onOpenDownload: model.detail != nil ? { showDownloadSheet = true } : nil
                )
                .background(HeroAnchorView(ref: playerHeroAnchor))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("phone-detail-space")) } action: {
                    playerFrameInPage = $0
                }

                // Tinted content area below player
                PhoneTintedCanvas(tint: model.tint, tintHeight: 210) {
                    VStack(spacing: 0) {
                        detailTabBar
                        ScrollView {
                            switch selectedTab {
                            case .overview:
                                overviewBody
                            case .comments:
                                CommentsSection(model: model.comments)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PhoneMetrics.pagePadH)
                                    .padding(.vertical, 12)
                            case .episodes:
                                episodesBody
                            }
                        }
                    }
                }
            }
            .coordinateSpace(name: "phone-detail-space")
            .frame(width: g.size.width, height: g.size.height)
            .overlay(alignment: .top) {
                TopPullHintPill(text: L("松手缩到底栏"), isVisible: detailDrag.isDragging, crossed: detailDrag.crossedDetent)
            }
            .background {
                if !dragActive {
                    VStack(spacing: 0) {
                        Color.black.frame(height: 120)
                        Theme.panel
                    }
                    .ignoresSafeArea()
                }
            }
            .modifier(ConditionalCornerClip(active: dragActive, radius: max(12, p * 26)))
            .scaleEffect(detailDrag.isDismissing ? 0.76 : (1 - p * 0.12), anchor: .bottom)
            .offset(y: detailDrag.dragOffset)
            .opacity((hero.active?.bvid == model.card.bvid ? hero.detailOpacity : 1) * (detailDrag.isDismissing ? 0 : Double(1 - p * 0.15)))
            .background {
                // Keep gesture anchor stationary (not shifted by dragOffset) by hosting at the outer GeometryReader level below.
                Color.clear
            }
        }
        .background {
            let isCurrentOuter: Bool = {
                if case .video(let c) = app.route { return c.bvid == model.card.bvid }
                return false
            }()
            TopPullGestureInstaller(
                contextKind: .detailPage,
                enabled: isCurrentOuter
                    && !app.immersive
                    && !extDisplay.isCinemaRemoteVisible
                    && !extDisplay.isZeroBrightnessDimActive
                    && !app.showLogin
                    && !detailDrag.isDismissing,
                playerRectInAnchor: playerFrameInPage,
                onDrag: { dy in detailDrag.updateDrag(dy) },
                onEnd: { dy, vy in
                    if TopPullArbitration.shouldCommit(dy: Double(dy), vy: Double(vy)) {
                        Haptics.impact(.soft)
                        detailDrag.reset()
                        app.leaveVideos()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            detailDrag.reset()
                        }
                    }
                }
            )
        }
        .task { await model.start() }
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
        .onDisappear { detailDrag.reset() }
        .sheet(isPresented: $showCoinSheet) {
            NavigationStack {
                VStack(spacing: 14) {
                    Text(model.actions.relation.coin > 0
                         ? Lf("已投 %@ 枚硬币", "\(model.actions.relation.coin)")
                         : L("选择投币数量（同时点赞）"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                    HStack(spacing: 14) {
                        coinOptionButton(count: 1, enabled: model.actions.relation.coin < 2)
                        coinOptionButton(count: 2, enabled: model.actions.relation.coin < 1)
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
            .phoneSheetStyle()
        }
        .sheet(isPresented: $showFavSheet) {
            NavigationStack {
                ScrollView {
                    FavPopover(actions: model.actions) { showFavSheet = false }
                        .padding(14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("收藏到"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle()
        }
        .sheet(isPresented: $showDownloadSheet) {
            if let d = model.detail {
                NavigationStack {
                    ScrollView {
                        DownloadPanel(
                            bvid: d.bvid,
                            cid: model.player.cid,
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
                .phoneSheetStyle()
            }
        }
    }

    // MARK: - Sticky Tab Bar

    private var detailTabBar: some View {
        HStack(spacing: 0) {
            tabButton(.overview, title: L("简介"))
            let replyCount = model.detail?.stat.reply ?? model.comments.total
            tabButton(.comments, title: replyCount > 0 ? "\(L("评论")) \(formatCount(replyCount))" : L("评论"))
            if hasEpisodes {
                let epCount = model.season?.episodes.count ?? model.detail?.pages.count ?? 0
                tabButton(.episodes, title: epCount > 0 ? "\(L("选集")) \(epCount)" : L("选集"))
            }
        }
        .frame(height: 42)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line.opacity(0.2)).frame(height: 0.5)
        }
    }

    private func tabButton(_ tab: Tab, title: String) -> some View {
        let on = selectedTab == tab
        return Button {
            Haptics.selection()
            withAnimation(Motion.snappy) { selectedTab = tab }
        } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(title)
                    .font(.system(size: 14.5, weight: on ? .bold : .medium))
                    .foregroundStyle(on ? Theme.pink : Theme.text2)
                Spacer(minLength: 0)
                Capsule()
                    .fill(on ? Theme.pink : .clear)
                    .frame(width: 28, height: 2.5)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Overview Tab

    private var overviewBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let err = model.error, model.detail == nil {
                VStack(spacing: 10) {
                    Text(err).font(.system(size: 13)).foregroundStyle(Theme.pink)
                    PillButton(title: L("重试"), filled: true) {
                        Task { await model.start() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                upCard
                titleAndMetaBlock
                PhoneActionRow(
                    actions: model.actions,
                    canDownload: model.detail != nil,
                    onCoin: { showCoinSheet = true },
                    onFav: { showFavSheet = true },
                    onDownload: { showDownloadSheet = true },
                    onShare: { app.copyLink(model.card) }
                )

                if hasEpisodes {
                    episodesPreviewStrip
                }

                if let d = model.detail, !d.tags.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(d.tags.prefix(10), id: \.self) { tag in
                            Button {
                                app.submitSearch(tag)
                            } label: {
                                Text(tag)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.text2)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Theme.text.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                }

                // Hot comment teaser
                if let topComment = model.comments.comments.first {
                    Button {
                        withAnimation(Motion.snappy) { selectedTab = .comments }
                    } label: {
                        HStack(spacing: 10) {
                            Avatar(url: topComment.avatar, size: 24)
                            Text(topComment.message)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.text)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.text3)
                        }
                        .padding(11)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }

                // Related videos (2-col compact)
                if let rel = model.detail?.related, !rel.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L("相关推荐"))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Button {
                                Haptics.selection()
                                settings.detailAutoNext.toggle()
                            } label: {
                                Text(settings.detailAutoNext ? L("自动连播 开") : L("自动连播 关"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(settings.detailAutoNext ? Theme.pink : Theme.text3)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Theme.text.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.pressable)
                        }

                        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                        LazyVGrid(columns: cols, spacing: 14) {
                            ForEach(rel) { r in
                                PhoneCompactVideoCard(card: r)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.top, 12)
        .padding(.bottom, 28)
    }

    private var upCard: some View {
        let name = model.detail?.ownerName ?? model.card.owner
        let face = model.detail?.ownerFace ?? model.card.ownerFace
        let mid = model.detail?.ownerMid ?? model.card.ownerMid
        return HStack(spacing: 10) {
            Button {
                if let mid, mid > 0 { app.go(.space(mid)) }
            } label: {
                HStack(spacing: 10) {
                    Avatar(url: face, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name.isEmpty ? L("UP 主") : name)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if let sp = model.ownerSpace {
                            Text(Lf("%@ 粉丝 · %@ 投稿", formatCount(sp.fans), "\(sp.archives)"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            if let mid, mid > 0 {
                let followed = model.ownerSpace?.following == true
                Button {
                    Haptics.impact(.light)
                    guard app.account.loggedIn else { app.showLogin = true; return }
                    let on = !followed
                    Task {
                        do {
                            try await BiliAPI.shared.follow(mid: mid, on)
                            model.ownerSpace?.following = on
                            app.notify(on ? L("已关注") : L("已取消关注"))
                        } catch {
                            app.notify(error.localizedDescription)
                        }
                    }
                } label: {
                    Text(followed ? L("已关注") : L("+ 关注"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(followed ? Theme.text2 : .white)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(followed ? Theme.text.opacity(0.08) : Theme.pink, in: Capsule())
                }
                .buttonStyle(.pressable)
                .fixedSize()
            }
        }
        .padding(11)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var titleAndMetaBlock: some View {
        let title = model.detail?.title ?? model.card.title
        let desc = model.detail?.desc.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Motion.snappy) { expandDesc.toggle() }
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    Text(title)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(expandDesc ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expandDesc ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.text3)
                        .padding(.top, 4)
                }
            }
            .buttonStyle(.plain)

            if let d = model.detail {
                HStack(spacing: 10) {
                    Label(formatCount(d.stat.view), systemImage: "play.rectangle")
                    Label(formatCount(d.stat.danmaku), systemImage: "text.bubble")
                    Text(formatRelativeDate(d.pubdate))
                    Text(d.bvid).textSelection(.enabled)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.meta)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            if !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(expandDesc ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 2)
            }
        }
    }

    private var episodesPreviewStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.season?.title ?? L("选集"))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                Button {
                    withAnimation(Motion.snappy) { selectedTab = .episodes }
                } label: {
                    HStack(spacing: 2) {
                        Text(L("全部"))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text2)
                }
                .buttonStyle(.pressable)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let season = model.season {
                        ForEach(season.episodes) { ep in
                            let current = model.episode?.id == ep.id
                            Button { model.select(ep) } label: {
                                Text(ep.title)
                                    .font(.system(size: 12.5, weight: current ? .bold : .medium))
                                    .foregroundStyle(current ? Theme.pink : Theme.text)
                                    .lineLimit(1)
                                    .frame(maxWidth: 160)
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .background(current ? Theme.pink.opacity(0.16) : Theme.raised,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(current ? Theme.pink.opacity(0.5) : .clear, lineWidth: 1))
                            }
                            .buttonStyle(.pressable)
                        }
                    } else if let pages = model.detail?.pages {
                        ForEach(pages) { pg in
                            let current = model.player.cid == pg.cid
                            Button { model.select(pg) } label: {
                                Text("P\(pg.page) \(pg.part)")
                                    .font(.system(size: 12.5, weight: current ? .bold : .medium))
                                    .foregroundStyle(current ? Theme.pink : Theme.text)
                                    .lineLimit(1)
                                    .frame(maxWidth: 180)
                                    .padding(.horizontal, 11)
                                    .frame(height: 36)
                                    .background(current ? Theme.pink.opacity(0.16) : Theme.raised,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                }
            }
        }
    }

    private var episodesBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let season = model.season {
                Text(season.title)
                    .font(.system(size: 16, weight: .bold))
                let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(season.episodes) { ep in
                        let current = model.episode?.id == ep.id
                        Button { model.select(ep) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ep.title)
                                    .font(.system(size: 12.5, weight: current ? .bold : .semibold))
                                    .foregroundStyle(current ? Theme.pink : Theme.text)
                                    .lineLimit(2)
                                if let badge = ep.badge, !badge.isEmpty {
                                    Text(badge)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Theme.pink)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(current ? Theme.pink.opacity(0.16) : Theme.raised,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.pressable)
                    }
                }
            } else if let pages = model.detail?.pages {
                ForEach(pages) { pg in
                    let current = model.player.cid == pg.cid
                    Button { model.select(pg) } label: {
                        HStack(spacing: 10) {
                            Text("P\(pg.page)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(current ? Theme.pink : Theme.text3)
                                .frame(width: 32, alignment: .leading)
                            Text(pg.part)
                                .font(.system(size: 14, weight: current ? .bold : .regular))
                                .foregroundStyle(current ? Theme.pink : Theme.text)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Text(formatTime(Double(pg.duration)))
                                .font(Theme.mono)
                                .foregroundStyle(Theme.text3)
                        }
                        .padding(12)
                        .background(current ? Theme.pink.opacity(0.14) : Theme.raised,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.vertical, 14)
    }

    private func coinOptionButton(count: Int, enabled: Bool) -> some View {
        Button {
            Haptics.success()
            model.actions.coin(count)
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
}

private struct ConditionalCornerClip: ViewModifier {
    let active: Bool
    let radius: CGFloat
    func body(content: Content) -> some View {
        if active {
            content.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            content
        }
    }
}

private struct PhoneActionRow: View {
    @ObservedObject var actions: VideoActions
    let canDownload: Bool
    let onCoin: () -> Void
    let onFav: () -> Void
    let onDownload: () -> Void
    let onShare: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            actionBtn(
                icon: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup",
                label: actions.detail.map { formatCount($0.stat.like) } ?? L("点赞"),
                active: actions.relation.like
            ) {
                Haptics.impact(.light)
                actions.toggleLike()
            }
            actionBtn(
                icon: actions.relation.coin > 0 ? "bitcoinsign.circle.fill" : "bitcoinsign.circle",
                label: actions.detail.map { formatCount($0.stat.coin) } ?? L("投币"),
                active: actions.relation.coin > 0,
                action: onCoin
            )
            actionBtn(
                icon: actions.relation.favorite ? "star.fill" : "star",
                label: actions.detail.map { formatCount($0.stat.favorite) } ?? L("收藏"),
                active: actions.relation.favorite,
                action: onFav
            )
            actionBtn(
                icon: "arrow.down.circle",
                label: L("缓存"),
                active: false,
                enabled: canDownload,
                action: onDownload
            )
            actionBtn(
                icon: "square.and.arrow.up",
                label: L("复制链接"),
                active: false,
                action: onShare
            )
        }
        .padding(.vertical, 10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func actionBtn(icon: String, label: String, active: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : (enabled ? Theme.text : Theme.text3))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? Theme.pink : Theme.text2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
    }
}
#endif
