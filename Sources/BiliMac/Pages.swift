import SwiftUI

struct HomePage: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif

    private var pagePadH: CGFloat {
        #if os(iOS)
        return Platform.isPhone ? 12 : (tier == .landscape ? 24 : 16)
        #else
        return 24
        #endif
    }

    var body: some View {
        let list = app.list(for: app.homeTab.key)
        MainPanel {
            #if os(macOS)
            MacFeedScrollView(list: list, ranked: app.homeTab == .ranking, isHomeRecommend: app.homeTab == .recommend, pagePadH: pagePadH, topPad: 4, bottomPad: 28, headerSpacing: 12, headerKey: AnyHashable("\(app.homeTab.rawValue)|\(app.account.loggedIn)|\(app.greeting)")) {
                VStack(alignment: .leading, spacing: 22) {
                    SlidingChips(options: HomeTab.allCases.map { ($0, L($0.rawValue)) }, selection: $app.homeTab)
                    Text(app.greeting).font(.system(size: 30, weight: .black))
                    RegionTags()
                    if app.account.loggedIn {
                        ContinueGrid(list: app.list(for: "history"))
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(sectionTitle).font(.system(size: 22, weight: .bold))
                        Spacer()
                        Button(app.homeTab == .recommend ? L("换一换") : L("刷新")) { Task { await list.reload() } }
                            .buttonStyle(.pressable)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Theme.text2)
                    }
                }
            }
            .id(app.homeTab)
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: Platform.isPhone ? 14 : 22) {
                    HStack(spacing: 8) {
                        SlidingChips(options: HomeTab.allCases.map { ($0, L($0.rawValue)) }, selection: $app.homeTab)
                        if Platform.isPhone {
                            Spacer(minLength: 4)
                            Button {
                                Haptics.impact(.light)
                                withAnimation(Motion.snappy) {
                                    settings.phoneFeedLayout = settings.phoneFeedLayout == .twoColumn ? .singleColumn : .twoColumn
                                }
                            } label: {
                                Image(systemName: settings.phoneFeedLayout == .twoColumn ? "rectangle.grid.1x2" : "square.grid.2x2")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.text2)
                                    .frame(width: 34, height: 34)
                                    .background(Theme.text.opacity(0.07), in: Circle())
                                    .touchHitTarget(44)
                            }
                            .buttonStyle(.pressable)
                            .accessibilityLabel(L("切换单列/双列布局"))
                        }
                    }
                    if !Platform.isPhone {
                        Text(app.greeting).font(.system(size: 30, weight: .black))
                    }
                    RegionTags()
                    if app.account.loggedIn {
                        ContinueGrid(list: app.list(for: "history"))
                    }
                    VStack(alignment: .leading, spacing: Platform.isPhone ? 10 : 12) {
                        HStack(alignment: .center) {
                            Text(sectionTitle).font(.system(size: Platform.isPhone ? 18 : 22, weight: .bold))
                            Spacer()
                            Button {
                                Task { await list.reload() }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                                    Text(app.homeTab == .recommend ? L("换一换") : L("刷新"))
                                }
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(Theme.text2)
                                .padding(.horizontal, 6)
                                .touchHitTarget(44)
                            }
                            .buttonStyle(.pressable)
                        }
                        .padding(.horizontal, Platform.isIOS ? 0 : 10)
                        ShelfGrid(list: list, ranked: app.homeTab == .ranking, isHomeRecommend: app.homeTab == .recommend)
                    }
                    .padding(.horizontal, Platform.isIOS ? 0 : -10)
                }
                .padding(.horizontal, pagePadH)
                .padding(.top, Platform.isPhone ? 2 : 4)
                .padding(.bottom, 28)
            }
            .refreshable { await list.reload() }
            .id(app.homeTab)
            #endif
        }
    }

    private var sectionTitle: String {
        switch app.homeTab {
        case .recommend: return L("为你推荐")
        case .popular: return L("当下热门")
        case .ranking: return L("全站排行")
        }
    }
}

private struct ContinueGrid: View {
    /// Not observed: grids should redraw only when their own list changes, not on every app-state change.
    private var app: AppModel { AppModel.shared }
    @ObservedObject var list: PagedList
    @ObservedObject private var feedIntel = FeedIntelligenceStore.shared
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif
    var body: some View {
        let items = Array(list.items.filter { ($0.progress ?? 0) > 0 && !feedIntel.isCompletedCard($0) }.prefix(6))
        #if os(iOS)
        let colCount = tier == .landscape ? 3 : (tier == .narrow ? 1 : 2)
        let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: colCount)
        #else
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        #endif
        Group {
            if !items.isEmpty {
                #if os(iOS)
                if Platform.isPhone {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("继续观看"))
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Theme.text2)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(items) { c in
                                    PhoneContinueTile(card: c)
                                        .contextMenu { CardMenu(card: c) }
                                }
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(items) { c in
                            HeroQuickTileButton(card: c)
                                .contextMenu { CardMenu(card: c) }
                        }
                    }
                }
                #else
                LazyVGrid(columns: cols, spacing: 10) {
                    ForEach(items) { c in
                        Button { app.open(c) } label: { QuickTile(card: c) }
                            .buttonStyle(.pressableCard)
                            .contextMenu { CardMenu(card: c) }
                    }
                }
                #endif
            }
        }
        .task { if list.isEmptyAndIdle { await list.loadMore() } }
    }
}

#if os(iOS)
private struct HeroQuickTileButton: View {
    let card: VideoCard
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        Button {
            HeroTransitionCoordinator.shared.openWithHero(card: card, sourceAnchor: heroAnchor, sourceRadius: 10, app: AppModel.shared)
        } label: {
            QuickTile(card: card, heroAnchor: heroAnchor)
        }
        .buttonStyle(.pressableCard)
    }
}
#endif

enum PhoneGridStyle: Equatable {
    /// Discovery feed: respects settings.phoneFeedLayout (default 2-col compact, optional 1-col large).
    case feed
    /// High-density single-column left-thumb right-text list (History, Watch Later, Favorites).
    case list
}

struct ShelfGrid: View {
    let list: PagedList
    var ranked = false
    var isHomeRecommend = false
    var emptyText = L("这里还没有内容")
    var removeAction: ((VideoCard) -> Void)? = nil
    var phoneStyle: PhoneGridStyle = .feed
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif

    /// The grid redraws when its own list changes, not each time the page around it does: a page re-renders
    /// on every app-state change, and each time the grid re-diffed every card it had.
    var body: some View {
        #if os(iOS)
        let phoneList = Platform.isPhone && phoneStyle == .list
        let phoneCompact2Col = Platform.isPhone && phoneStyle == .feed && settings.phoneFeedLayout == .twoColumn
        let cols: Int = {
            if Platform.isPhone {
                if phoneList { return 1 }
                return phoneCompact2Col ? 2 : 1
            }
            return tier == .landscape ? 3 : (tier == .narrow ? 1 : 2)
        }()
        #else
        let phoneList = false
        let phoneCompact2Col = false
        let cols = 3
        #endif
        ShelfGridContent(list: list, ranked: ranked, isHomeRecommend: isHomeRecommend, emptyText: emptyText,
                         removeAction: removeAction, iOSColumns: cols,
                         usePhoneCompactCard: phoneCompact2Col, usePhoneListRow: phoneList).equatable()
    }
}

private struct ShelfGridContent: View, Equatable {
    /// Not observed: grids should redraw only when their own list changes, not on every app-state change.
    private var app: AppModel { AppModel.shared }
    @ObservedObject var list: PagedList
    let ranked: Bool
    let isHomeRecommend: Bool
    let emptyText: String
    let removeAction: ((VideoCard) -> Void)?
    let iOSColumns: Int
    let usePhoneCompactCard: Bool
    let usePhoneListRow: Bool

    /// The remove action is always the same call for a given page, so only whether there is one matters.
    static func == (a: Self, b: Self) -> Bool {
        a.list === b.list && a.ranked == b.ranked && a.isHomeRecommend == b.isHomeRecommend && a.emptyText == b.emptyText
            && (a.removeAction == nil) == (b.removeAction == nil)
            && a.iOSColumns == b.iOSColumns
            && a.usePhoneCompactCard == b.usePhoneCompactCard
            && a.usePhoneListRow == b.usePhoneListRow
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if usePhoneListRow {
                LazyVStack(spacing: 10) {
                    ForEach(Array(list.items.enumerated()), id: \.element.id) { i, card in
                        VideoListRow(card: card, removeAction: removeAction, showDislike: isHomeRecommend)
                            .entrance(i, id: card.id, list: list)
                            .contextMenu { CardMenu(card: card, removeAction: removeAction, showDislike: isHomeRecommend) }
                            .onAppear { if i >= list.items.count - 8 { Task { await list.loadMore() } } }
                    }
                }
            } else {
                let gap: CGFloat = usePhoneCompactCard ? 10 : (iOSColumns >= 3 ? 18 : 16)
                let vGap: CGFloat = usePhoneCompactCard ? 14 : 20
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: iOSColumns), alignment: .leading, spacing: vGap) {
                    ForEach(Array(list.items.enumerated()), id: \.element.id) { i, card in
                        ShelfCard(card: card, rank: ranked ? i + 1 : nil, removeAction: removeAction, showDislike: isHomeRecommend, compactPhone: usePhoneCompactCard)
                            .entrance(i, id: card.id, list: list)
                            .contextMenu { CardMenu(card: card, removeAction: removeAction, showDislike: isHomeRecommend) }
                            .modifier(FeedExposureDwellModifier(bvid: card.bvid, enabled: isHomeRecommend))
                            .onAppear { if i >= list.items.count - 8 { Task { await list.loadMore() } } }
                    }
                }
            }
            #else
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 214, maximum: 330), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                ForEach(Array(list.items.enumerated()), id: \.element.id) { i, card in
                    Button { app.open(card) } label: {
                        ShelfCard(card: card, rank: ranked ? i + 1 : nil)
                    }
                    .buttonStyle(.pressableCard)
                    .entrance(i, id: card.id, list: list)
                    .contextMenu { CardMenu(card: card, removeAction: removeAction, showDislike: isHomeRecommend) }
                    .modifier(FeedExposureDwellModifier(bvid: card.bvid, enabled: isHomeRecommend))
                    .onAppear { if i >= list.items.count - 8 { Task { await list.loadMore() } } }
                }
            }
            #endif
            HStack {
                Spacer()
                if list.loading {
                    ProgressView().controlSize(.small)
                } else if let e = list.error {
                    VStack(spacing: 10) {
                        Text(e).foregroundStyle(Theme.text2)
                        PillButton(title: L("重试")) { Task { await list.loadMore() } }
                    }
                } else if list.exhausted {
                    Text(list.items.isEmpty ? emptyText : L("没有更多了")).font(.system(size: 13)).foregroundStyle(Theme.text3)
                }
                Spacer()
            }
            .padding(.vertical, 20)
        }
        .task { if list.isEmptyAndIdle { await list.loadMore() } }
    }
}

private struct FeedExposureDwellModifier: ViewModifier {
    let bvid: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.task(id: bvid) {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                FeedIntelligenceStore.shared.recordExposure(bvid: bvid)
            }
        } else {
            content
        }
    }
}

/// Playlist-style page: kicker, huge title, grid.
struct ListPage: View {
    /// Not observed: grids should redraw only when their own list changes, not on every app-state change.
    private var app: AppModel { AppModel.shared }
    let kicker: String
    let title: String
    let subtitle: String?
    let key: String
    var emptyText = L("这里还没有内容")
    var removeAction: ((VideoCard) -> Void)? = nil
    var tint: Color = Theme.tint(hex: 0x2B3D4F, light: 0xDCE8F2)
    /// Between the title and the grid (动态: who's live).
    var accessory: AnyView? = nil
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif

    private var pagePadH: CGFloat {
        #if os(iOS)
        return Platform.isPhone ? 12 : (tier == .landscape ? 24 : 16)
        #else
        return 24
        #endif
    }

    private var phoneGridStyle: PhoneGridStyle {
        (key == "history" || key == "later") ? .list : .feed
    }

    var body: some View {
        let list = app.list(for: key)
        MainPanel(tint: tint) {
            #if os(macOS)
            MacFeedScrollView(list: list, emptyText: emptyText, removeAction: removeAction, pagePadH: pagePadH, topPad: 0, bottomPad: 28, headerSpacing: 18, headerKey: AnyHashable("\(key)|\(kicker)|\(title)|\(subtitle ?? "")|\(accessory != nil)")) {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeader(kicker: kicker, title: title, subtitle: subtitle, list: list)
                    if let accessory { accessory }
                }
            }
            .id(key)
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: Platform.isPhone ? 12 : 18) {
                    PageHeader(kicker: kicker, title: title, subtitle: subtitle, list: list)
                    if let accessory { accessory }
                    ShelfGrid(list: list, emptyText: emptyText, removeAction: removeAction, phoneStyle: phoneGridStyle)
                        .padding(.horizontal, Platform.isIOS ? 0 : -10)
                }
                .padding(.horizontal, pagePadH)
                .padding(.bottom, 28)
            }
            .refreshable { await list.reload() }
            .id(key)
            #endif
        }
    }
}

struct PageHeader: View {
    let kicker: String
    let title: String
    let subtitle: String?
    @ObservedObject var list: PagedList
    var body: some View {
        VStack(alignment: .leading, spacing: Platform.isPhone ? 4 : 8) {
            if !Platform.isPhone {
                Text(kicker).font(.system(size: 13, weight: .bold))
            }
            Text(title).font(.system(size: Platform.isPhone ? 24 : (Platform.isIOS ? 32 : 48), weight: .black)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if let subtitle { Text(subtitle).lineLimit(1) }
                if !list.items.isEmpty {
                    if subtitle != nil { Text("·") }
                    Text(Lf("%@%@ 个视频", "\(list.items.count)", "\(list.exhausted ? "" : "+")")).lineLimit(1)
                }
                Spacer()
                Button { Task { await list.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                        .touchHitTarget(44)
                }
                    .buttonStyle(.pressable)
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L("刷新 ⌘R"))
            }
            .font(.system(size: 13.5))
            .foregroundStyle(Theme.text2)
        }
        .padding(.top, Platform.isPhone ? 8 : 18)
        .padding(.bottom, 4)
    }
}

struct FavoritesPage: View {
    @EnvironmentObject var app: AppModel
    let folderID: Int?
    #if os(iOS)
    @Environment(\.iPadLayoutTier) private var tier
    #endif

    private var pagePadH: CGFloat {
        #if os(iOS)
        return Platform.isPhone ? 12 : (tier == .landscape ? 24 : 16)
        #else
        return 24
        #endif
    }

    var body: some View {
        if let id = folderID, let folder = app.favFolders.first(where: { $0.id == id }) ?? app.favFolders.first {
            let list = app.list(for: "fav:\(folder.id)")
            MainPanel(tint: Theme.tint(hex: 0x3D2A5C, light: 0xE6DDF3)) {
                #if os(macOS)
                MacFeedScrollView(list: list, emptyText: L("收藏夹是空的"), pagePadH: pagePadH, topPad: 0, bottomPad: 28, headerSpacing: 18, headerKey: AnyHashable("\(folder.id)|\(folder.title)|\(folder.count)|\(app.favFolders.map(\.id))")) {
                    VStack(alignment: .leading, spacing: 18) {
                        PageHeader(kicker: L("收藏夹"), title: folder.title, subtitle: Lf("共 %@ 个视频", "\(folder.count)"), list: list)
                        if app.favFolders.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                SlidingChips(options: app.favFolders.map { ($0.id, $0.title) },
                                             selection: Binding(get: { folder.id }, set: { app.go(.favorites($0)) }), style: .white)
                            }
                        }
                    }
                }
                .id(folder.id)
                #else
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        PageHeader(kicker: L("收藏夹"), title: folder.title, subtitle: Lf("共 %@ 个视频", "\(folder.count)"), list: list)
                        if app.favFolders.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                SlidingChips(options: app.favFolders.map { ($0.id, $0.title) },
                                             selection: Binding(get: { folder.id }, set: { app.go(.favorites($0)) }), style: .white)
                            }
                        }
                        ShelfGrid(list: list, emptyText: L("收藏夹是空的"), phoneStyle: .list).padding(.horizontal, Platform.isIOS ? 0 : -10)
                    }
                    .padding(.horizontal, pagePadH)
                    .padding(.bottom, 28)
                }
                .refreshable { await list.reload() }
                .id(folder.id)
                #endif
            }
        } else {
            MainPanel { LoginPromptView(what: L("收藏夹")) }
        }
    }
}
