#if os(iOS)
import SwiftUI

/// Dedicated portrait-first immersive 精选 feed for iPhone.
/// Clean vertical swipe between videos, zero Dynamic Island overlap, native Comments & UpNext sheets,
/// and 1-tap transition to the dedicated landscape `PhoneFullscreenPlayer`.
struct PhoneFeaturedView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var feed: FeaturedModel
    @ObservedObject var actions: VideoActions
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var comments = CommentsModel()

    @State private var swipeOffset: CGFloat = 0
    @State private var showCommentsSheet = false
    @State private var showUpNextSheet = false
    @State private var showCoinSheet = false
    @State private var showFavSheet = false

    var body: some View {
        GeometryReader { g in
            let safe = g.safeAreaInsets
            let videoH = g.size.width * 9 / 16
            ZStack {
                if let player = feed.current, let item = feed.currentItem {
                    let isVertical = item.isPortrait || player.isPortraitVideo || actions.detail?.isPortrait == true
                    let mediaH = isVertical ? g.size.height : videoH
                    ZStack {
                        // Video + danmaku + tap-to-play/pause (adapts cleanly for both 16:9 landscape and 9:16 portrait videos)
                        ZStack {
                            Color.black
                            PlayerPicture(controller: player, mode: .normal, aspectFill: false)
                                .frame(width: g.size.width, height: mediaH)
                            if settings.danmakuOn {
                                DanmakuOverlay(controller: player, topInset: isVertical ? safe.top + 48 : 6, bottomInset: isVertical ? 180 : 6)
                                    .frame(width: g.size.width, height: mediaH)
                            }
                            PhaseOverlay(controller: player)
                            FlashView(controller: player)
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    Haptics.impact(.medium)
                                    if !actions.relation.like { actions.toggleLike() }
                                }
                                .onTapGesture(count: 1) {
                                    Haptics.impact(.light)
                                    player.togglePlay()
                                }
                        }
                        .frame(width: g.size.width, height: mediaH)
                        .clipped()
                        .offset(y: (isVertical ? 0 : -48) + swipeOffset * 0.45)

                        // Top header (strictly below Dynamic Island safe area)
                        HStack(spacing: 10) {
                            Text(L("精选"))
                                .font(.system(size: 18, weight: .black))
                                .foregroundStyle(.white)
                            if !feed.items.isEmpty {
                                Text("\(feed.index + 1) / \(feed.items.count)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            Spacer()
                            Button {
                                Haptics.selection()
                                settings.danmakuOn.toggle()
                            } label: {
                                Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(settings.danmakuOn ? Theme.pink : .white.opacity(0.85))
                                    .frame(width: 34, height: 34)
                                    .background(.white.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.pressable)

                            if !isVertical {
                                Button {
                                    Haptics.impact(.light)
                                    app.toggleAppFull()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                                            .font(.system(size: 11.5, weight: .bold))
                                        Text(L("横屏"))
                                            .font(.system(size: 12, weight: .bold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .frame(height: 32)
                                    .background(.white.opacity(0.15), in: Capsule())
                                }
                                .buttonStyle(.pressable)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, max(safe.top, 8) + 4)
                        .frame(width: g.size.width, height: g.size.height, alignment: .top)

                        // Bottom info + right action rail (cleanly above the floating Tab Bar)
                        VStack(spacing: 10) {
                            Spacer()
                            HStack(alignment: .bottom, spacing: 12) {
                                // Left: UP + Title + Play hint
                                VStack(alignment: .leading, spacing: 8) {
                                    if settings.showFeaturedInfo {
                                        Button {
                                            if let mid = item.ownerMid ?? actions.detail?.ownerMid, mid > 0 {
                                                app.go(.space(mid))
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Avatar(url: actions.detail?.ownerFace ?? item.ownerFace, size: 32)
                                                    .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                                                Text(item.owner)
                                                    .font(.system(size: 14, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            app.open(item)
                                        } label: {
                                            Text(item.title)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(.white.opacity(0.95))
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                        .buttonStyle(.plain)

                                        HStack(spacing: 10) {
                                            if let v = item.views {
                                                Text(Lf("%@ 播放", formatCount(v)))
                                            }
                                            if let dm = item.danmaku {
                                                Text(Lf("%@ 弹幕", formatCount(dm)))
                                            }
                                            Text(L("上下滑切换"))
                                                .foregroundStyle(.white.opacity(0.45))
                                        }
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.white.opacity(0.68))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                // Right: Vertical action rail
                                VStack(spacing: 14) {
                                    railButton(
                                        icon: actions.relation.like ? "hand.thumbsup.fill" : "hand.thumbsup",
                                        count: actions.detail.map { formatCount($0.stat.like) } ?? L("赞"),
                                        active: actions.relation.like
                                    ) {
                                        Haptics.impact(.light)
                                        actions.toggleLike()
                                    }

                                    railButton(
                                        icon: actions.relation.coin > 0 ? "bitcoinsign.circle.fill" : "bitcoinsign.circle",
                                        count: actions.detail.map { formatCount($0.stat.coin) } ?? L("投币"),
                                        active: actions.relation.coin > 0
                                    ) {
                                        showCoinSheet = true
                                    }

                                    railButton(
                                        icon: actions.relation.favorite ? "star.fill" : "star",
                                        count: actions.detail.map { formatCount($0.stat.favorite) } ?? L("收藏"),
                                        active: actions.relation.favorite
                                    ) {
                                        showFavSheet = true
                                    }

                                    railButton(
                                        icon: "bubble.right",
                                        count: actions.detail.map { formatCount($0.stat.reply) } ?? L("评论"),
                                        active: false
                                    ) {
                                        showCommentsSheet = true
                                    }

                                    railButton(
                                        icon: "list.bullet",
                                        count: L("队列"),
                                        active: false
                                    ) {
                                        showUpNextSheet = true
                                    }
                                }
                            }
                            .padding(.horizontal, 16)

                            // Compact interactive progress scrubber
                            PhoneFeaturedScrubber(controller: player)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 10)
                        }
                        .frame(width: g.size.width, height: g.size.height)
                    }
                    .frame(width: g.size.width, height: g.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 18)
                            .onChanged { v in
                                guard abs(v.translation.height) > abs(v.translation.width) * 1.15 else { return }
                                swipeOffset = v.translation.height * 0.65
                            }
                            .onEnded { v in
                                let dy = v.translation.height
                                let pred = v.predictedEndTranslation.height
                                withAnimation(Motion.smooth) { swipeOffset = 0 }
                                guard abs(dy) > abs(v.translation.width) * 1.15 else { return }
                                if pred < -110 || dy < -56 {
                                    Haptics.impact(.light)
                                    feed.next()
                                } else if (pred > 110 || dy > 56), feed.index > 0 {
                                    Haptics.impact(.light)
                                    feed.previous()
                                }
                            }
                    )
                } else if let err = feed.error {
                    VStack(spacing: 12) {
                        Text(err).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.8))
                        PillButton(title: L("重试"), filled: true) { Task { await feed.take() } }
                    }
                    .padding(24)
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .background {
            ZStack {
                Color.black
                if let cover = feed.currentItem?.cover {
                    GeometryReader { bg in
                        RemoteImage(url: thumbnail(cover, width: 320))
                            .frame(width: bg.size.width, height: bg.size.height)
                            .scaleEffect(1.25)
                            .blur(radius: 56)
                            .opacity(0.34)
                            .clipped()
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .task { await feed.take() }
        .onChange(of: feed.currentItem?.bvid, initial: true) { _, _ in
            if let item = feed.currentItem {
                Task { await loadDetail(for: item) }
            }
        }
        .task(id: showCommentsSheet ? actions.detail?.aid : nil) {
            guard showCommentsSheet, let d = actions.detail else { return }
            comments.reset(aid: d.aid, upMid: d.ownerMid, total: d.stat.reply)
            if comments.comments.isEmpty && !comments.end { await comments.reload() }
        }
        .sheet(isPresented: $showCommentsSheet) {
            NavigationStack {
                ScrollView {
                    CommentsSection(model: comments)
                        .padding(14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("评论"))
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
        .sheet(isPresented: $showUpNextSheet) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(feed.upNext) { card in
                            Button {
                                showUpNextSheet = false
                                feed.jump(to: card)
                            } label: {
                                PhoneVideoRow(card: card)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("接下来播放"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("完成")) { showUpNextSheet = false }
                    }
                }
            }
            .presentationDetents([.medium])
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
        .sheet(isPresented: $showCoinSheet) {
            NavigationStack {
                HStack(spacing: 14) {
                    Button { actions.coin(1); showCoinSheet = false } label: {
                        Text(L("投 1 枚")).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(Theme.pink, in: RoundedRectangle(cornerRadius: 12))
                    }
                    Button { actions.coin(2); showCoinSheet = false } label: {
                        Text(L("投 2 枚")).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(20)
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("投币"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.height(180)])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle(forceDark: true)
        }
    }

    private func loadDetail(for item: VideoCard) async {
        guard actions.detail?.bvid != item.bvid else { return }
        if let d = try? await BiliAPI.shared.detail(bvid: item.bvid), feed.currentItem?.bvid == item.bvid {
            actions.detail = d
        }
    }

    private func railButton(icon: String, count: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : .white)
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.14), in: Circle())
                Text(count)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(active ? Theme.pink : .white.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.pressable)
    }
}

private struct PhoneFeaturedScrubber: View {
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
                .foregroundStyle(.white.opacity(0.72))
            Scrubber(time: clock.time, duration: clock.duration, buffered: clock.buffered, style: .bar, compactInline: true) { t in
                controller.seek(to: t)
            }
            Text(formatTime(clock.duration))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.72))
        }
    }
}
#endif
