#if os(iOS)
import SwiftUI

// MARK: - Phone Home Page

struct PhoneHomeView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var search = SearchModel()
    @State private var showAllRegions = false
    let onOpenSearch: () -> Void

    var body: some View {
        let list = app.list(for: app.homeTab.key)
        PhoneTintedCanvas(tint: Theme.defaultTint, tintHeight: 260) {
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        homeTabsRow
                        regionPillStrip
                        if app.account.loggedIn {
                            PhoneContinueWatchingStrip(list: app.list(for: "history"))
                        }
                        feedHeader(list: list)
                        PhonePagedVideoGrid(
                            list: list,
                            style: .feed,
                            ranked: app.homeTab == .ranking,
                            isHomeRecommend: app.homeTab == .recommend
                        )
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
                .refreshable {
                    await list.reload()
                }
                .id(app.homeTab)
            }
        }
        .task { await search.loadIfNeeded() }
        .sheet(isPresented: $showAllRegions) {
            PhoneAllRegionsSheet(isPresented: $showAllRegions)
                .phoneSheetStyle()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.impact(.light)
                onOpenSearch()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                    Text(search.placeholder)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background(Theme.text.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.text.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.pressable)

            Button {
                Haptics.impact(.light)
                if app.account.loggedIn {
                    app.go(.myHub)
                } else {
                    app.showLogin = true
                }
            } label: {
                if app.account.loggedIn {
                    Avatar(url: app.account.face, size: 34)
                        .overlay(Circle().strokeBorder(Theme.pink.opacity(0.35), lineWidth: 1))
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .frame(width: 34, height: 34)
                }
            }
            .buttonStyle(.pressable)
            .touchHitTarget(44)
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var homeTabsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(HomeTab.allCases) { tab in
                    PhoneFilterChip(title: L(tab.rawValue), selected: app.homeTab == tab) {
                        withAnimation(Motion.snappy) { app.homeTab = tab }
                    }
                }
            }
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
                    .background(Theme.text.opacity(0.08), in: Circle())
                    .touchHitTarget(44)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(L("切换单列/双列布局"))
        }
    }

    private var regionPillStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(Region.main.prefix(12))) { r in
                        Button {
                            Haptics.selection()
                            app.go(.region(r.id))
                        } label: {
                            Text(r.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text2)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Theme.text.opacity(0.065), in: Capsule())
                        }
                        .buttonStyle(.pressable)
                        .fixedSize()
                    }
                }
                .padding(.trailing, 20)
            }
            .phoneRightFadeMask(width: 24)

            Button {
                Haptics.impact(.light)
                showAllRegions = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 11.5, weight: .bold))
                    Text(L("全部"))
                        .font(.system(size: 12.5, weight: .bold))
                }
                .foregroundStyle(Theme.pink)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(Theme.pink.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.pressable)
            .fixedSize()
        }
    }

    private func feedHeader(list: PagedList) -> some View {
        HStack(alignment: .center) {
            Text(sectionTitle)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.text)
            Spacer()
            Button {
                Haptics.impact(.light)
                Task { await list.reload() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .bold))
                    Text(app.homeTab == .recommend ? L("换一换") : L("刷新"))
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Theme.text2)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(Theme.text.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.pressable)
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

// MARK: - Continue Watching Strip

private struct PhoneContinueWatchingStrip: View {
    @ObservedObject var list: PagedList
    @ObservedObject private var feedIntel = FeedIntelligenceStore.shared

    var body: some View {
        let items = Array(list.items.filter { ($0.progress ?? 0) > 0 && !feedIntel.isCompletedCard($0) }.prefix(6))
        Group {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("继续观看"))
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Theme.text2)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(items) { card in
                                PhoneContinueTile(card: card)
                                    .contextMenu { CardMenu(card: card) }
                            }
                        }
                        .padding(.trailing, 16)
                    }
                    .phoneRightFadeMask(width: 20)
                }
            }
        }
        .task {
            if list.isEmptyAndIdle { await list.loadMore() }
        }
    }
}

// MARK: - All Regions Native Sheet

struct PhoneAllRegionsSheet: View {
    @Binding var isPresented: Bool
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    regionGroup(title: L("热门分区"), regions: Region.main)
                    regionGroup(title: L("更多分区"), regions: Region.more)
                }
                .padding(16)
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("全部分区"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("完成")) { isPresented = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func regionGroup(title: String, regions: [Region]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.text3)
            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(regions) { r in
                    Button {
                        Haptics.selection()
                        isPresented = false
                        AppModel.shared.go(.region(r.id))
                    } label: {
                        Text(r.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }
}

// MARK: - Phone Region Page (UGC Video & PGC Bangumi/Film)

struct PhoneRegionView: View {
    @EnvironmentObject var app: AppModel
    let regionId: Int

    var body: some View {
        if let region = Region.find(regionId) {
            switch region.kind {
            case .ugc(let tid, let ranked):
                PhoneUGCRegionView(region: region, tid: tid, ranked: ranked)
            case .pgc(let seasonType):
                PhonePGCRegionView(region: region, seasonType: seasonType)
            }
        } else {
            PhoneTintedCanvas {
                VStack {
                    PhoneNavHeader(title: L("分区"), onBack: { app.goBack() })
                    Spacer()
                    Text(L("未找到该分区")).foregroundStyle(Theme.text2)
                    Spacer()
                }
            }
        }
    }
}

private struct PhoneUGCRegionView: View {
    @EnvironmentObject var app: AppModel
    let region: Region
    let tid: Int
    let ranked: Bool
    @State private var mode: RegionMode = .recommend

    var body: some View {
        let key = "region:\(tid):\(mode.rawValue)"
        let list = app.list(for: key)

        PhoneTintedCanvas(tint: region.tint, tintHeight: 240) {
            VStack(spacing: 0) {
                PhoneNavHeader(title: region.name, onBack: { app.goBack() }) {
                    Button {
                        Platform.openURL(region.webURL)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                            .touchHitTarget(44)
                    }
                    .buttonStyle(.pressable)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if ranked {
                            HStack(spacing: 6) {
                                ForEach(RegionMode.allCases, id: \.self) { m in
                                    PhoneFilterChip(title: m.title, selected: mode == m) {
                                        withAnimation(Motion.snappy) { mode = m }
                                    }
                                }
                            }
                        }
                        PhonePagedVideoGrid(list: list, style: .feed, ranked: mode == .ranking)
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
                .refreshable { await list.reload() }
                .id(key)
            }
        }
    }
}

private struct PhonePGCRegionView: View {
    @EnvironmentObject var app: AppModel
    let region: Region
    let seasonType: Int
    @State private var order: SeasonOrder = .ranking

    var body: some View {
        let list = SeasonList.shared(type: seasonType, order: order)
        PhonePGCRegionBody(region: region, order: $order, list: list)
    }
}

private struct PhonePGCRegionBody: View {
    @EnvironmentObject var app: AppModel
    let region: Region
    @Binding var order: SeasonOrder
    @ObservedObject var list: SeasonList
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        PhoneTintedCanvas(tint: region.tint, tintHeight: 240) {
            VStack(spacing: 0) {
                PhoneNavHeader(title: region.name, onBack: { app.goBack() }) {
                    Button { Platform.openURL(region.webURL) } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                            .touchHitTarget(44)
                    }
                    .buttonStyle(.pressable)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(SeasonOrder.allCases, id: \.self) { o in
                                    PhoneFilterChip(title: o.title, selected: order == o) {
                                        withAnimation(Motion.snappy) { order = o }
                                    }
                                }
                            }
                            .padding(.trailing, 16)
                        }
                        .phoneRightFadeMask(width: 20)

                        if list.items.isEmpty && list.loading {
                            LazyVGrid(columns: cols, spacing: 12) {
                                ForEach(0..<9, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Theme.raised)
                                        .aspectRatio(3 / 4, contentMode: .fit)
                                }
                            }
                        } else if list.items.isEmpty, let err = list.error {
                            VStack(spacing: 10) {
                                Text(err).font(.system(size: 13)).foregroundStyle(Theme.text2)
                                PillButton(title: L("重试"), filled: true) { Task { await list.reload() } }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else {
                            LazyVGrid(columns: cols, spacing: 14) {
                                ForEach(Array(list.items.enumerated()), id: \.element.id) { idx, season in
                                    Button {
                                        app.openSeason(season.id)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            Color.clear
                                                .aspectRatio(3 / 4, contentMode: .fit)
                                                .overlay(RemoteImage(url: thumbnail(season.cover, width: 320)))
                                                .clipped()
                                                .overlay(alignment: .topTrailing) {
                                                    if let badge = season.badge {
                                                        Text(badge)
                                                            .font(.system(size: 9.5, weight: .bold))
                                                            .foregroundStyle(.white)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 2)
                                                            .background(Theme.pink, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                                            .padding(5)
                                                    }
                                                }
                                                .overlay(alignment: .bottomTrailing) {
                                                    if let rating = season.rating {
                                                        Text(rating)
                                                            .font(.system(size: 11, weight: .black, design: .rounded))
                                                            .foregroundStyle(Color(hex: 0xFFB833))
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 2)
                                                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                                            .padding(5)
                                                    }
                                                }
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                            Text(season.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(Theme.text)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)

                                            if let sub = season.progress ?? season.meta {
                                                Text(sub)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.meta)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.pressableCard)
                                    .onAppear {
                                        if idx >= list.items.count - 6, !list.loading, !list.exhausted {
                                            Task { await list.loadMore() }
                                        }
                                    }
                                }
                            }
                            if list.loading {
                                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
                            }
                        }
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
                .refreshable { await list.reload() }
            }
        }
        .task(id: order) {
            if list.items.isEmpty && !list.loading {
                await list.loadMore()
            }
        }
    }
}
#endif
