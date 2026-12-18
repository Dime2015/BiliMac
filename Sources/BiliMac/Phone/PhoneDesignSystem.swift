#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Phone Design Tokens & Surfaces

enum PhoneMetrics {
    static let pagePadH: CGFloat = 14
    static let cardRadius: CGFloat = 10
    static let panelRadius: CGFloat = 14
    static let gridSpacing: CGFloat = 10
    static let tabBarHeight: CGFloat = 54
    static let miniPlayerHeight: CGFloat = 52
}

/// Full-bleed iPhone page canvas: solid `Theme.panel` edge-to-edge plus a subtle cover/page
/// tint wash that extends seamlessly behind the Dynamic Island and status bar.
struct PhoneTintedCanvas<Content: View>: View {
    var tint: Color = Theme.defaultTint
    var tintHeight: CGFloat = 280
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                ZStack(alignment: .top) {
                    Theme.panel.ignoresSafeArea()
                    LinearGradient(
                        colors: [tint.opacity(0.92), tint.opacity(0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: tintHeight + 100)
                    .animation(.easeOut(duration: 0.45), value: tint)
                    .ignoresSafeArea(edges: .top)
                }
            }
    }
}

/// Reusable iPhone top navigation bar for pushed sub-pages (Regions, History, Space, Messages, etc.).
struct PhoneNavHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var onBack: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.impact(.light)
                onBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 36, height: 36)
                    .background(Theme.text.opacity(0.07), in: Circle())
                    .touchHitTarget(44)
            }
            .buttonStyle(.pressable)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.vertical, 8)
    }
}

extension PhoneNavHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, onBack: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, onBack: onBack) { EmptyView() }
    }
}

/// Right-edge soft fade mask for horizontal pill / tab scrolls.
struct PhoneHorizontalFadeMask: ViewModifier {
    var width: CGFloat = 24
    func body(content: Content) -> some View {
        content.mask(
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        )
    }
}

extension View {
    func phoneRightFadeMask(width: CGFloat = 24) -> some View {
        modifier(PhoneHorizontalFadeMask(width: width))
    }

    /// Standardizes theme & tint on iPhone modal sheets so Dark/Light appearance always propagates.
    func phoneSheetStyle(forceDark: Bool = false) -> some View {
        self
            .preferredColorScheme(forceDark ? .dark : AppSettings.shared.appearance.colorScheme)
            .tint(Theme.pink)
            .foregroundStyle(Theme.text)
    }
}

/// Compact pill chip for horizontal filter/tab strips.
struct PhoneFilterChip: View {
    let title: String
    var icon: String? = nil
    let selected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .bold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? Theme.onPrimary : Theme.text2)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(
                selected ? Theme.primary : Theme.text.opacity(0.07),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .fixedSize()
    }
}

// MARK: - Video Cards (2-Column Compact, 1-Column Wide, Horizontal List Row, Continue Tile)

/// Clean 2-column discovery card for iPhone feeds (Home, Region, Related, Search).
struct PhoneCompactVideoCard: View {
    let card: VideoCard
    var rank: Int? = nil
    var showDislike = false
    var removeAction: ((VideoCard) -> Void)? = nil
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        Button {
            if card.isPortrait {
                Haptics.impact(.light)
                AppModel.shared.open(card)
            } else {
                HeroTransitionCoordinator.shared.openWithHero(
                    card: card,
                    sourceAnchor: heroAnchor,
                    sourceRadius: PhoneMetrics.cardRadius,
                    app: AppModel.shared
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                // Exact 16:9 thumbnail
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(RemoteImage(url: thumbnail(card.cover, width: 480)))
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.72)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 30)
                    }
                    .overlay(alignment: .topLeading) {
                        if let rank {
                            Text(verbatim: "\(rank)")
                                .font(.system(size: 11, weight: .black, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .frame(minWidth: 20, minHeight: 18)
                                .padding(.horizontal, 4)
                                .background(rank <= 3 ? Theme.pink : Color.black.opacity(0.68),
                                            in: UnevenRoundedRectangle(topLeadingRadius: PhoneMetrics.cardRadius, bottomTrailingRadius: 7))
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let views = card.views {
                            HStack(spacing: 3) {
                                Image(systemName: "play.rectangle")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(formatCount(views))
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.leading, 6)
                            .padding(.bottom, 5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let dur = card.duration, dur > 0 {
                            Text(formatTime(Double(dur)))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        ProgressLine(card: card)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PhoneMetrics.cardRadius, style: .continuous))
                    .background(HeroAnchorView(ref: heroAnchor))
                    .modifier(HeroSourceMaskModifier(bvid: card.bvid))

                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)

                    HStack(spacing: 4) {
                        if !card.owner.isEmpty {
                            Text(card.owner)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.meta)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if let reason = card.reason, !reason.isEmpty {
                            Text(reason)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.pink)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Theme.pink.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressableCard)
        .contextMenu {
            CardMenu(card: card, removeAction: removeAction, showDislike: showDislike)
        }
    }
}

/// Single-column rich card for users who toggle Home/Discovery to 1-column mode.
struct PhoneWideVideoCard: View {
    let card: VideoCard
    var rank: Int? = nil
    var showDislike = false
    var removeAction: ((VideoCard) -> Void)? = nil
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        Button {
            if card.isPortrait {
                Haptics.impact(.light)
                AppModel.shared.open(card)
            } else {
                HeroTransitionCoordinator.shared.openWithHero(
                    card: card,
                    sourceAnchor: heroAnchor,
                    sourceRadius: 12,
                    app: AppModel.shared
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(RemoteImage(url: thumbnail(card.cover, width: 720)))
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                    }
                    .overlay(alignment: .topLeading) {
                        if let rank {
                            Text(verbatim: "#\(rank)")
                                .font(.system(size: 12, weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(rank <= 3 ? Theme.pink : Color.black.opacity(0.7),
                                            in: UnevenRoundedRectangle(topLeadingRadius: 12, bottomTrailingRadius: 8))
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 8) {
                            if let views = card.views {
                                Label(formatCount(views), systemImage: "play.rectangle")
                            }
                            if let dm = card.danmaku {
                                Label(formatCount(dm), systemImage: "text.bubble")
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.leading, 10)
                        .padding(.bottom, 7)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let dur = card.duration, dur > 0 {
                            Text(formatTime(Double(dur)))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .padding(7)
                        }
                    }
                    .overlay(alignment: .bottom) { ProgressLine(card: card) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .background(HeroAnchorView(ref: heroAnchor))
                    .modifier(HeroSourceMaskModifier(bvid: card.bvid))

                HStack(alignment: .top, spacing: 10) {
                    if let face = card.ownerFace {
                        Avatar(url: face, size: 34)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if !card.owner.isEmpty {
                                Text(card.owner)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.meta)
                                    .lineLimit(1)
                            }
                            if let date = card.pubdate {
                                Text("· \(formatRelativeDate(date))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.text3)
                                    .lineLimit(1)
                            }
                            if let reason = card.reason, !reason.isEmpty {
                                Text(reason)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.pink)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Theme.pink.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressableCard)
        .contextMenu {
            CardMenu(card: card, removeAction: removeAction, showDislike: showDislike)
        }
    }
}

/// High-density horizontal list row (History, Watch Later, Favorites, Space Videos, Search list).
struct PhoneVideoRow: View {
    let card: VideoCard
    var removeAction: ((VideoCard) -> Void)? = nil
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if card.isPortrait {
                    Haptics.impact(.light)
                    AppModel.shared.open(card)
                } else {
                    HeroTransitionCoordinator.shared.openWithHero(
                        card: card,
                        sourceAnchor: heroAnchor,
                        sourceRadius: 8,
                        app: AppModel.shared
                    )
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Color.clear
                        .frame(width: 136, height: 76)
                        .overlay(RemoteImage(url: thumbnail(card.cover, width: 320)))
                        .clipped()
                        .overlay(alignment: .bottomTrailing) {
                            if let dur = card.duration, dur > 0 {
                                Text(formatTime(Double(dur)))
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .padding(4)
                            }
                        }
                        .overlay(alignment: .bottom) { ProgressLine(card: card) }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .background(HeroAnchorView(ref: heroAnchor))
                        .modifier(HeroSourceMaskModifier(bvid: card.bvid))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 2)
                        if !card.owner.isEmpty {
                            Text(card.owner)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                        }
                        if let meta = metaLine {
                            Text(meta)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.meta)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressableCard)

            if let removeAction {
                Button {
                    Haptics.impact(.light)
                    removeAction(card)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 28, height: 28)
                        .touchHitTarget(40)
                }
                .buttonStyle(.pressable)
            }
        }
        .contextMenu {
            CardMenu(card: card, removeAction: removeAction)
        }
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let v = card.views { parts.append(Lf("%@ 播放", formatCount(v))) }
        if let p = card.progress, let d = card.duration, d > 0 {
            if p < 0 { parts.append(L("已看完")) }
            else if p > 0 { parts.append(Lf("已看 %@", formatTime(Double(p)))) }
        } else if let dt = card.pubdate {
            parts.append(formatRelativeDate(dt))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Paged video grid dedicated to iPhone (supports 2-col compact, 1-col wide, and list rows).
struct PhonePagedVideoGrid: View {
    enum Style { case feed, list }
    @ObservedObject var list: PagedList
    var style: Style = .feed
    var ranked = false
    var isHomeRecommend = false
    var emptyText = L("这里还没有内容")
    var removeAction: ((VideoCard) -> Void)? = nil
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let isList = style == .list
        let isTwoCol = !isList && settings.phoneFeedLayout == .twoColumn
        let cols: [GridItem] = isTwoCol
            ? [GridItem(.flexible(), spacing: PhoneMetrics.gridSpacing), GridItem(.flexible(), spacing: PhoneMetrics.gridSpacing)]
            : [GridItem(.flexible())]

        VStack(alignment: .leading, spacing: 12) {
            if list.items.isEmpty && list.loading {
                LazyVGrid(columns: cols, spacing: isTwoCol ? 14 : 12) {
                    ForEach(0..<(isTwoCol ? 6 : 4), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: PhoneMetrics.cardRadius, style: .continuous)
                            .fill(Theme.raised)
                            .frame(height: isList ? 76 : (isTwoCol ? 156 : 240))
                    }
                }
            } else if list.items.isEmpty, let err = list.error {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.text3)
                    Text(err)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text2)
                        .multilineTextAlignment(.center)
                    PillButton(title: L("重试"), filled: true) {
                        Task { await list.reload() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else if list.items.isEmpty && list.exhausted {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 30))
                        .foregroundStyle(Theme.text3)
                    Text(emptyText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.text2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 52)
            } else {
                LazyVGrid(columns: cols, spacing: isList ? 12 : (isTwoCol ? 14 : 18)) {
                    ForEach(Array(list.items.enumerated()), id: \.element.id) { idx, card in
                        Group {
                            if isList {
                                PhoneVideoRow(card: card, removeAction: removeAction)
                            } else if isTwoCol {
                                PhoneCompactVideoCard(
                                    card: card,
                                    rank: ranked ? idx + 1 : nil,
                                    showDislike: isHomeRecommend,
                                    removeAction: removeAction
                                )
                            } else {
                                PhoneWideVideoCard(
                                    card: card,
                                    rank: ranked ? idx + 1 : nil,
                                    showDislike: isHomeRecommend,
                                    removeAction: removeAction
                                )
                            }
                        }
                        .onAppear {
                            if isHomeRecommend {
                                FeedIntelligenceStore.shared.recordExposure(bvid: card.bvid)
                            }
                            if idx >= list.items.count - 4, !list.loading, !list.exhausted {
                                Task { await list.loadMore() }
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    if list.loading {
                        ProgressView().controlSize(.small)
                    } else if let err = list.error {
                        Button(L("加载失败，点此重试")) {
                            Task { await list.loadMore() }
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                    } else if list.exhausted && !list.items.isEmpty {
                        Text(L("已经到底了"))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text3)
                    }
                    Spacer()
                }
                .padding(.vertical, 12)
            }
        }
        .task {
            if list.isEmptyAndIdle {
                await list.loadMore()
            }
        }
    }
}

/// Reusable empty/login prompt styled specifically for iPhone.
struct PhoneLoginPrompt: View {
    let what: String
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 46))
                .foregroundStyle(Theme.pink.opacity(0.85))
            Text(Lf("登录后查看%@", what))
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.text)
            Text(L("支持内置网页登录或保存二维码扫码登录"))
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            PillButton(title: L("登录账号"), filled: true, tint: Theme.primary) {
                AppModel.shared.showLogin = true
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
