#if os(iOS)
import SwiftUI

// MARK: - Full-Screen Native iPhone Search Overlay

struct PhoneSearchOverlay: View {
    @StateObject private var model = SearchModel()
    @State private var text: String
    @FocusState private var isFocused: Bool
    let onSubmit: (String) -> Void
    let onDismiss: () -> Void

    init(initialQuery: String, onSubmit: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        _text = State(initialValue: initialQuery)
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
    }

    private func runSearch(_ q: String) {
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.record(trimmed)
        isFocused = false
        onSubmit(trimmed)
    }

    var body: some View {
        PhoneTintedCanvas(tint: Theme.defaultTint, tintHeight: 200) {
            VStack(spacing: 0) {
                // Top search bar
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                        TextField(model.placeholder, text: $text)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.text)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .focused($isFocused)
                            .onSubmit {
                                if let q = model.query(for: text) {
                                    runSearch(q)
                                }
                            }
                        if !text.isEmpty {
                            Button {
                                text = ""
                                model.textChanged("")
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Theme.text3)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(Theme.text.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.pink.opacity(0.45), lineWidth: 1))

                    Button(L("取消")) {
                        isFocused = false
                        onDismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                    .buttonStyle(.pressable)
                    .fixedSize()
                }
                .padding(.horizontal, PhoneMetrics.pagePadH)
                .padding(.top, 8)
                .padding(.bottom, 10)

                ScrollView {
                    let q = text.trimmingCharacters(in: .whitespaces)
                    VStack(alignment: .leading, spacing: 18) {
                        if q.isEmpty {
                            if !model.history.isEmpty {
                                historySection
                            }
                            hotSearchSection
                        } else {
                            suggestionsSection(query: q)
                        }
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .task {
            await model.loadIfNeeded()
            if !text.isEmpty { model.textChanged(text) }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isFocused = true
            }
        }
        .onChange(of: text) { _, v in
            model.textChanged(v)
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("最近搜索"))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text2)
                Spacer()
                Button(L("清空")) {
                    Haptics.impact(.light)
                    withAnimation(Motion.snappy) { model.clearHistory() }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.text3)
                .buttonStyle(.pressable)
            }
            FlowLayout(spacing: 8) {
                ForEach(model.history, id: \.self) { item in
                    Button {
                        runSearch(item)
                    } label: {
                        Text(item)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Theme.raised, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }

    private var hotSearchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("bilibili 热搜"))
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.text2)

            VStack(spacing: 2) {
                ForEach(Array(model.hot.enumerated()), id: \.element) { idx, word in
                    Button {
                        runSearch(word.keyword)
                    } label: {
                        HStack(spacing: 12) {
                            Text(verbatim: "\(idx + 1)")
                                .font(.system(size: 14, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(idx < 3 ? Theme.pink : Theme.text3)
                                .frame(width: 24, alignment: .center)
                                .fixedSize()

                            Text(word.keyword)
                                .font(.system(size: 14.5, weight: idx < 3 ? .semibold : .regular))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)

                            if let icon = word.icon {
                                RemoteImage(url: icon, contentMode: .fit, showPlaceholder: false)
                                    .frame(height: 15)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 44)
                        .background(Theme.text.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }

    private func suggestionsSection(query: String) -> some View {
        VStack(spacing: 2) {
            Button { runSearch(query) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                        .frame(width: 22)
                    Text(Lf("搜索「%@」", query))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            ForEach(model.suggestions, id: \.self) { sug in
                Button { runSearch(sug) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.text3)
                            .frame(width: 22)
                        Text(sug)
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                Divider().overlay(Theme.line.opacity(0.15)).padding(.leading, 42)
            }
        }
    }
}

// MARK: - Native iPhone Search Results Page

struct PhoneSearchResultsView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var model: SearchPageModel
    let onEditSearch: (String) -> Void

    init(query: String, onEditSearch: @escaping (String) -> Void) {
        _model = StateObject(wrappedValue: SearchPageModel(query: query))
        self.onEditSearch = onEditSearch
    }

    var body: some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x2B3D4F, light: 0xDCE8F2), tintHeight: 220) {
            VStack(spacing: 0) {
                searchTopBar
                kindStrip
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        filterRow
                        resultsBody
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .id("\(model.kind.rawValue)-\(model.order.rawValue)-\(model.duration.rawValue)")
            }
        }
        .task { await model.loadOverview() }
    }

    private var searchTopBar: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.impact(.light)
                app.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 36, height: 36)
                    .background(Theme.text.opacity(0.07), in: Circle())
                    .touchHitTarget(44)
            }
            .buttonStyle(.pressable)

            Button {
                onEditSearch(model.query)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.text2)
                    Text(model.query)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Theme.text.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var kindStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SearchKind.allCases) { k in
                    let cnt = model.counts[k]
                    let title: String = {
                        if let cnt, cnt > 0, k != .all {
                            return "\(k.label) \(cnt > 99 ? "99+" : "\(cnt)")"
                        }
                        return k.label
                    }()
                    PhoneFilterChip(title: title, selected: model.kind == k) {
                        withAnimation(Motion.snappy) { model.select(k) }
                    }
                }
            }
            .padding(.horizontal, PhoneMetrics.pagePadH)
            .padding(.trailing, 16)
        }
        .phoneRightFadeMask(width: 24)
        .padding(.bottom, 6)
    }

    @ViewBuilder private var filterRow: some View {
        if model.kind == .all || model.kind == .video {
            HStack(spacing: 8) {
                Menu {
                    ForEach(SearchOrder.allCases) { o in
                        Button {
                            model.order = o
                        } label: {
                            if model.order == o {
                                Label(o.label, systemImage: "checkmark")
                            } else {
                                Text(o.label)
                            }
                        }
                    }
                } label: {
                    filterMenuPill(model.order.label)
                }

                Menu {
                    ForEach(SearchDuration.allCases) { d in
                        Button {
                            model.duration = d
                        } label: {
                            if model.duration == d {
                                Label(d.label, systemImage: "checkmark")
                            } else {
                                Text(d.label)
                            }
                        }
                    }
                } label: {
                    filterMenuPill(model.duration.label)
                }
                Spacer()
            }
        } else if !model.kind.sorts.isEmpty {
            let current = model.sort(for: model.kind)
            HStack {
                Menu {
                    ForEach(model.kind.sorts) { s in
                        Button {
                            model.setSort(s, for: model.kind)
                        } label: {
                            if current == s {
                                Label(s.label, systemImage: "checkmark")
                            } else {
                                Text(s.label)
                            }
                        }
                    }
                } label: {
                    filterMenuPill(current?.label ?? L("排序"))
                }
                Spacer()
            }
        }
    }

    private func filterMenuPill(_ label: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 12.5, weight: .semibold))
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Theme.text2)
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Theme.text.opacity(0.07), in: Capsule())
    }

    @ViewBuilder private var resultsBody: some View {
        switch model.kind {
        case .all:
            if let user = model.user {
                matchedUserCard(user)
            }
            PhonePagedVideoGrid(list: app.list(for: model.videoKey), style: .list)
                .id(model.videoKey)
        case .video:
            PhonePagedVideoGrid(list: app.list(for: model.videoKey), style: .list)
                .id(model.videoKey)
        case .user:
            usersList
        case .live:
            liveGrid
        case .bangumi, .film:
            mediaGrid
        case .article:
            articlesList
        }
    }

    private func matchedUserCard(_ u: SearchUser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { app.go(.space(u.mid)) } label: {
                    HStack(spacing: 10) {
                        Avatar(url: u.face, size: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(u.name)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(verbatim: "LV\(u.level)")
                                    .font(.system(size: 9.5, weight: .heavy))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color(hex: 0xF0A24A), in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.black)
                            }
                            Text(Lf("%@ 粉丝 · %@ 投稿", formatCount(u.fans), "\(u.videos)"))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                            if !u.sign.isEmpty {
                                Text(u.sign)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.text3)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)

                PillButton(
                    title: model.userFollowing == true ? L("已关注") : L("+ 关注"),
                    filled: model.userFollowing != true,
                    tint: Theme.pink
                ) {
                    model.toggleFollow()
                }
                .fixedSize()
            }

            if !u.recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(u.recent.prefix(6)) { card in
                            Button { app.open(card) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Color.clear
                                        .frame(width: 138, height: 78)
                                        .overlay(RemoteImage(url: thumbnail(card.cover, width: 320)))
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    Text(card.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                        .frame(width: 138, alignment: .leading)
                                }
                            }
                            .buttonStyle(.pressableCard)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var usersList: some View {
        VStack(spacing: 10) {
            ForEach(Array(model.users.enumerated()), id: \.element.id) { idx, u in
                Button { app.go(.space(u.mid)) } label: {
                    HStack(spacing: 12) {
                        Avatar(url: u.face, size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(u.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
                                if u.liveRoom != nil {
                                    Text("LIVE")
                                        .font(.system(size: 9, weight: .black))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Theme.pink, in: Capsule())
                                }
                            }
                            Text(Lf("%@ 粉丝 · %@ 投稿", formatCount(u.fans), "\(u.videos)"))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                            if !u.sign.isEmpty {
                                Text(u.sign).font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text3)
                    }
                    .padding(12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .onAppear {
                    if idx >= model.users.count - 4, !model.loading, model.more {
                        Task { await model.loadRows(.user) }
                    }
                }
            }
            loadMoreFooter(kind: .user, isEmpty: model.users.isEmpty)
        }
    }

    private var liveGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return VStack(spacing: 12) {
            LazyVGrid(columns: cols, spacing: 14) {
                ForEach(Array(model.rooms.enumerated()), id: \.element.id) { idx, room in
                    PhoneLiveRoomCardView(room: room)
                        .onAppear {
                            if idx >= model.rooms.count - 4, !model.loading, model.more {
                                Task { await model.loadRows(.live) }
                            }
                        }
                }
            }
            loadMoreFooter(kind: .live, isEmpty: model.rooms.isEmpty)
        }
    }

    private var mediaGrid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        return VStack(spacing: 12) {
            LazyVGrid(columns: cols, spacing: 14) {
                ForEach(Array(model.media.enumerated()), id: \.element.id) { idx, m in
                    Button {
                        if let sid = m.seasonId { app.openSeason(sid) }
                        else if let url = m.url { Platform.openURL(url) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Color.clear
                                .aspectRatio(3 / 4, contentMode: .fit)
                                .overlay(RemoteImage(url: thumbnail(m.cover, width: 320)))
                                .clipped()
                                .overlay(alignment: .bottomTrailing) {
                                    if let sc = m.score {
                                        Text(String(format: "%.1f", sc))
                                            .font(.system(size: 11, weight: .black, design: .rounded))
                                            .foregroundStyle(Color(hex: 0xFFB833))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                                            .padding(4)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(m.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(2)
                            if !m.meta.isEmpty {
                                Text(m.meta)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.meta)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.pressableCard)
                    .onAppear {
                        if idx >= model.media.count - 6, !model.loading, model.more {
                            Task { await model.loadRows(model.kind) }
                        }
                    }
                }
            }
            loadMoreFooter(kind: model.kind, isEmpty: model.media.isEmpty)
        }
    }

    private var articlesList: some View {
        VStack(spacing: 10) {
            ForEach(Array(model.articles.enumerated()), id: \.element.id) { idx, a in
                Button {
                    if let url = URL(string: "https://www.bilibili.com/read/cv\(a.id)") {
                        Platform.openURL(url)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(a.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if !a.desc.isEmpty {
                                Text(a.desc)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.text2)
                                    .lineLimit(2)
                            }
                            Text("\(a.author) · \(formatCount(a.views)) 阅读")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.meta)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let img = a.image {
                            Color.clear
                                .frame(width: 96, height: 64)
                                .overlay(RemoteImage(url: thumbnail(img, width: 240)))
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .padding(12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.pressable)
                .onAppear {
                    if idx >= model.articles.count - 4, !model.loading, model.more {
                        Task { await model.loadRows(.article) }
                    }
                }
            }
            loadMoreFooter(kind: .article, isEmpty: model.articles.isEmpty)
        }
    }

    @ViewBuilder private func loadMoreFooter(kind: SearchKind, isEmpty: Bool) -> some View {
        HStack {
            Spacer()
            if model.loading {
                ProgressView().controlSize(.small)
            } else if isEmpty {
                Text(L("没有找到相关结果"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text3)
                    .padding(.vertical, 36)
            }
            Spacer()
        }
        .padding(.vertical, 10)
    }
}
#endif
