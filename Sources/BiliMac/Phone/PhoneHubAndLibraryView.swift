#if os(iOS)
import SwiftUI

// MARK: - Phone My Hub Page

struct PhoneMyHubView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var messages = MessageCenter.shared
    @ObservedObject private var downloads = DownloadCenter.shared

    private let bentoCols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        PhoneTintedCanvas(tint: Theme.defaultTint, tintHeight: 240) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    accountCard

                    VStack(spacing: 10) {
                        LazyVGrid(columns: bentoCols, spacing: 10) {
                            hubTile(icon: "clock", title: L("历史记录"), color: Theme.blue) { app.go(.history) }
                            hubTile(icon: "rectangle.stack.badge.play", title: L("稍后再看"), color: Theme.pink) { app.go(.watchLater) }
                            hubTile(icon: "star", title: L("收藏夹"), color: Color(hex: 0xF0A24A)) { app.go(.favorites(nil)) }
                            hubTile(icon: "arrow.down.circle", title: L("离线下载"), color: Color(hex: 0x8B7CFF), badge: downloads.activeCount) {
                                app.go(.downloads)
                            }
                        }

                        Button { app.go(.messages) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bell.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x4CC38A))
                                    .frame(width: 28)
                                Text(L("消息中心"))
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                Spacer()
                                UnreadBadge(count: messages.unread.total)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(Theme.text3)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 52)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: PhoneMetrics.panelRadius, style: .continuous))
                        }
                        .buttonStyle(.pressable)
                    }

                    quickSettingsCard

                    if app.account.loggedIn && !app.favFolders.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("我的收藏夹"))
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Theme.text2)
                            VStack(spacing: 0) {
                                ForEach(Array(app.favFolders.enumerated()), id: \.element.id) { idx, f in
                                    Button { app.go(.favorites(f.id)) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "star.fill").foregroundStyle(Theme.pink)
                                            Text(f.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                            Spacer()
                                            Text(verbatim: "\(f.count)").font(.system(size: 12.5)).foregroundStyle(Theme.text3)
                                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text3)
                                        }
                                        .padding(.horizontal, 14)
                                        .frame(height: 48)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.pressable)
                                    if idx < app.favFolders.count - 1 {
                                        Divider().overlay(Theme.line.opacity(0.18)).padding(.leading, 44)
                                    }
                                }
                            }
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: PhoneMetrics.panelRadius, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal, PhoneMetrics.pagePadH)
                .padding(.top, 10)
                .padding(.bottom, 26)
            }
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if app.account.loggedIn {
                Button {
                    if let mid = app.account.mid { app.go(.space(mid)) }
                } label: {
                    HStack(spacing: 12) {
                        Avatar(url: app.account.face, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.account.name ?? "")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(app.account.isVip ? Theme.pink : Theme.text)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(verbatim: "LV\(app.account.level)")
                                    .font(.system(size: 10, weight: .heavy))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(hex: 0xF0A24A), in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.black)
                                if let v = app.account.vipLabel {
                                    Text(v)
                                        .font(.system(size: 10, weight: .heavy))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Theme.pink, in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(Theme.onPrimary)
                                        .lineLimit(1)
                                }
                                Text(Lf("硬币 %@", "\(Int(app.account.coins))"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.text2)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.text3)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 40))
                            .foregroundStyle(Theme.text2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("未登录")).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
                            Text(L("登录后解锁个性推荐、历史记录与 1080P+ 画质"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(2)
                        }
                    }
                    Button {
                        app.showLogin = true
                    } label: {
                        Text(L("登录账号"))
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(Theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(Theme.primary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }

            Divider().overlay(Theme.line.opacity(0.18))

            HStack {
                Label(L("外观"), systemImage: "circle.lefthalf.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                AppearanceSwitch()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: PhoneMetrics.panelRadius, style: .continuous))
    }

    private var quickSettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("快捷设置"))
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.text2)
            VStack(spacing: 0) {
                quickNavRow(icon: "square.grid.2x2", color: Theme.pink, title: L("首页视频布局"), detail: settings.phoneFeedLayout.label) {
                    Haptics.selection()
                    settings.phoneFeedLayout = settings.phoneFeedLayout == .twoColumn ? .singleColumn : .twoColumn
                }
                rowSep
                quickToggleRow(icon: "sparkles", color: Color(hex: 0xF0A24A), title: L("画质增强（超分辨率）"), isOn: $settings.superResolution)
                rowSep
                quickToggleRow(icon: "speaker.wave.2.fill", color: Color(hex: 0x4CC38A), title: L("响度均衡"), isOn: $settings.audioLoudness)
                rowSep
                quickToggleRow(icon: "person.wave.2.fill", color: Color(hex: 0x8B7CFF), title: L("人声增强"), isOn: $settings.audioVoice)
                rowSep
                quickToggleRow(icon: "person.fill.viewfinder", color: Theme.pink, title: L("防挡人物"), isOn: $settings.danmakuAvoidPeople)
                rowSep
                quickNavRow(icon: "gearshape.fill", color: Theme.text2, title: L("全部设置"), detail: nil) {
                    app.go(.settings)
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: PhoneMetrics.panelRadius, style: .continuous))
        }
    }

    private var rowSep: some View {
        Divider().overlay(Theme.line.opacity(0.18)).padding(.leading, 52)
    }

    private func hubTile(icon: String, title: String, color: Color, badge: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 28)
                Text(title)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 2)
                UnreadBadge(count: badge)
            }
            .padding(.horizontal, 13)
            .frame(height: 54)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: PhoneMetrics.panelRadius, style: .continuous))
        }
        .buttonStyle(.pressable)
    }

    private func quickToggleRow(icon: String, color: Color, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn).labelsHidden().tint(Theme.pink)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }

    private func quickNavRow(icon: String, color: Color, title: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 28, height: 28)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.system(size: 13)).foregroundStyle(Theme.text2)
                }
                Image(systemName: "chevron.right").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

// MARK: - Phone Dynamics Page

struct PhoneDynamicsView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x1F3B5C, light: 0xDDE6F0), tintHeight: 220) {
            if !app.account.loggedIn {
                PhoneLoginPrompt(what: L("动态"))
            } else {
                let list = app.list(for: "dynamics")
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(L("动态"))
                                .font(.system(size: 24, weight: .black))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Button {
                                Haptics.impact(.light)
                                Task { await list.reload() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Theme.text2)
                                    .frame(width: 34, height: 34)
                                    .background(Theme.text.opacity(0.07), in: Circle())
                            }
                            .buttonStyle(.pressable)
                        }
                        .padding(.top, 4)

                        LiveNowStrip()
                        PhonePagedVideoGrid(list: list, style: .feed, emptyText: L("关注的 UP 主最近还没有新投稿"))
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.bottom, 24)
                }
                .refreshable { await list.reload() }
            }
        }
    }
}

// MARK: - Phone Library Pages (History / Watch Later / Favorites)

struct PhoneLibraryView: View {
    enum Kind { case history, watchLater, favorites(Int?) }
    @EnvironmentObject var app: AppModel
    let kind: Kind

    var body: some View {
        switch kind {
        case .history:
            libraryList(
                title: L("历史记录"),
                key: "history",
                tint: Theme.tint(hex: 0x2B3D4F, light: 0xDCE8F2),
                empty: L("还没有观看历史"),
                remove: nil
            )
        case .watchLater:
            libraryList(
                title: L("稍后再看"),
                key: "watchLater",
                tint: Theme.tint(hex: 0x4A2A3D, light: 0xF6DCE6),
                empty: L("稍后再看列表是空的"),
                remove: { card in app.removeFromWatchLater(card) }
            )
        case .favorites(let folderId):
            favoritesBody(folderId: folderId)
        }
    }

    @ViewBuilder private func libraryList(title: String, key: String, tint: Color, empty: String, remove: ((VideoCard) -> Void)?) -> some View {
        PhoneTintedCanvas(tint: tint, tintHeight: 200) {
            VStack(spacing: 0) {
                PhoneNavHeader(title: title, onBack: { app.goBack() }) {
                    if app.account.loggedIn {
                        Button {
                            Task { await app.list(for: key).reload() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text2)
                                .touchHitTarget(44)
                        }
                        .buttonStyle(.pressable)
                    }
                }
                if !app.account.loggedIn {
                    PhoneLoginPrompt(what: title)
                } else {
                    let list = app.list(for: key)
                    ScrollView {
                        PhonePagedVideoGrid(list: list, style: .list, emptyText: empty, removeAction: remove)
                            .padding(.horizontal, PhoneMetrics.pagePadH)
                            .padding(.top, 6)
                            .padding(.bottom, 24)
                    }
                    .refreshable { await list.reload() }
                    .id(key)
                }
            }
        }
    }

    @ViewBuilder private func favoritesBody(folderId: Int?) -> some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x3D2A5C, light: 0xE6DDF3), tintHeight: 200) {
            VStack(spacing: 0) {
                PhoneNavHeader(title: L("收藏夹"), onBack: { app.goBack() })
                if !app.account.loggedIn {
                    PhoneLoginPrompt(what: L("收藏夹"))
                } else if let folder = app.favFolders.first(where: { $0.id == folderId }) ?? app.favFolders.first {
                    let list = app.list(for: "fav:\(folder.id)")
                    VStack(spacing: 0) {
                        if app.favFolders.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(app.favFolders) { f in
                                        PhoneFilterChip(title: "\(f.title) (\(f.count))", selected: f.id == folder.id) {
                                            app.go(.favorites(f.id))
                                        }
                                    }
                                }
                                .padding(.horizontal, PhoneMetrics.pagePadH)
                                .padding(.trailing, 16)
                            }
                            .phoneRightFadeMask(width: 24)
                            .padding(.bottom, 8)
                        }
                        ScrollView {
                            PhonePagedVideoGrid(list: list, style: .list, emptyText: L("收藏夹是空的"))
                                .padding(.horizontal, PhoneMetrics.pagePadH)
                                .padding(.top, 4)
                                .padding(.bottom, 24)
                        }
                        .refreshable { await list.reload() }
                        .id(folder.id)
                    }
                } else {
                    Spacer()
                    Text(L("暂无收藏夹")).foregroundStyle(Theme.text2)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - Phone Downloads Page

struct PhoneDownloadsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var center = DownloadCenter.shared

    var body: some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x23413A, light: 0xDCEEE8), tintHeight: 200) {
            VStack(spacing: 0) {
                PhoneNavHeader(
                    title: L("离线下载"),
                    subtitle: Lf("文件 App › 我的 %@ › BiliMac", Platform.deviceDisplayName),
                    onBack: { app.goBack() }
                ) {
                    if center.tasks.contains(where: { !$0.isActive }) {
                        Button(L("清除已结束")) { center.clearFinished() }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.pink)
                            .buttonStyle(.pressable)
                    }
                }

                ScrollView {
                    if center.tasks.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 40))
                                .foregroundStyle(Theme.text3)
                            Text(L("还没有离线缓存"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text2)
                            Text(L("在视频详情页点击「缓存」即可离线观看"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.text3)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(center.tasks) { task in
                                PhoneDownloadRow(task: task)
                            }
                        }
                        .padding(.horizontal, PhoneMetrics.pagePadH)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
    }
}

private struct PhoneDownloadRow: View {
    @ObservedObject var task: DownloadTask
    var body: some View {
        HStack(spacing: 10) {
            Color.clear
                .frame(width: 104, height: 58)
                .overlay(RemoteImage(url: task.job.cover))
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(task.job.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Text("\(task.job.owner) · \(task.job.summary)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                stateLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if task.isActive {
                Button { task.cancel() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.text3)
                }
                .buttonStyle(.pressable)
            } else {
                Button { DownloadCenter.shared.remove(task) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text3)
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            AppModel.shared.open(VideoCard(bvid: task.job.bvid, title: task.job.title, cover: task.job.cover, owner: task.job.owner))
        }
    }

    @ViewBuilder private var stateLabel: some View {
        switch task.state {
        case .queued:
            Text(L("等待下载…")).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
        case .downloading:
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: task.fraction).tint(Theme.pink)
                Text("\(formatBytes(task.received)) / \(formatBytes(task.total))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
            }
        case .processing:
            Text(L("正在封装音视频…")).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
        case .done:
            Label(L("已完成"), systemImage: "checkmark.circle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0x4CC38A))
        case .failed(let msg):
            Text(msg).font(.system(size: 11.5)).foregroundStyle(Theme.pink).lineLimit(1)
        case .cancelled:
            Text(L("已取消")).font(.system(size: 11.5)).foregroundStyle(Theme.text3)
        }
    }
}

// MARK: - Phone Space & Collection Pages

struct PhoneSpaceView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var model: SpaceModel

    init(mid: Int) {
        _model = StateObject(wrappedValue: SpaceModel(mid: mid))
    }

    var body: some View {
        PhoneTintedCanvas(tint: model.tint, tintHeight: 260) {
            VStack(spacing: 0) {
                PhoneNavHeader(title: model.info?.name ?? L("UP 主主页"), onBack: { app.goBack() }) {
                    Menu {
                        Button {
                            Platform.copyString("https://space.bilibili.com/\(model.mid)")
                            app.notify(L("已复制链接"))
                        } label: {
                            Label(L("复制主页链接"), systemImage: "link")
                        }
                        Button {
                            if let u = URL(string: "https://space.bilibili.com/\(model.mid)") {
                                Platform.openURL(u)
                            }
                        } label: {
                            Label(L("在浏览器中打开"), systemImage: "safari")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                            .frame(width: 34, height: 34)
                            .background(Theme.text.opacity(0.07), in: Circle())
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        spaceProfileHeader
                        spaceTabsRow
                        spaceTabContent
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
            }
        }
        .task { await model.load() }
    }

    private var spaceProfileHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Avatar(url: model.info?.face, size: 64)
                    .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 2))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.info?.name ?? " ")
                            .font(.system(size: 20, weight: .black))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if let lv = model.info?.level, lv > 0 {
                            Text("LV\(lv)")
                                .font(.system(size: 9.5, weight: .heavy))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color(hex: 0xF0A24A), in: RoundedRectangle(cornerRadius: 3))
                                .foregroundStyle(.black)
                        }
                    }
                    if let official = model.info?.official, !official.isEmpty {
                        Label(official, systemImage: "checkmark.seal.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.blue)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let info = model.info {
                    Button {
                        Haptics.impact(.light)
                        model.toggleFollow()
                    } label: {
                        Text(info.following ? L("已关注") : L("+ 关注"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(info.following ? Theme.text2 : Theme.onPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(info.following ? Theme.text.opacity(0.08) : Theme.primary, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .fixedSize()
                }
            }

            if let info = model.info {
                HStack(spacing: 0) {
                    statItem(info.fans, L("粉丝"))
                    statItem(info.followingCount, L("关注"))
                    statItem(info.likes, L("获赞"))
                    statItem(info.archives, L("投稿"))
                }
                .padding(.vertical, 10)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !info.sign.isEmpty {
                    Text(info.sign)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text2)
                        .lineSpacing(3)
                }
            }
        }
    }

    private func statItem(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(formatCount(n))
                .font(.system(size: 16, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity)
    }

    private var spaceTabsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                PhoneFilterChip(title: L("投稿"), selected: model.tab == .home || model.tab == .videos) {
                    model.select(.videos)
                }
                PhoneFilterChip(title: L("动态"), selected: model.tab == .dynamics) {
                    model.select(.dynamics)
                }
                if !model.collections.isEmpty {
                    PhoneFilterChip(title: "\(L("合集")) \(model.collections.count)", selected: model.tab == .collections) {
                        model.select(.collections)
                    }
                }
            }
        }
    }

    @ViewBuilder private var spaceTabContent: some View {
        switch model.tab {
        case .home, .videos:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    PhoneFilterChip(title: L("最新发布"), selected: model.order == "pubdate") { model.order = "pubdate" }
                    PhoneFilterChip(title: L("最多播放"), selected: model.order == "click") { model.order = "click" }
                    PhoneFilterChip(title: L("最多收藏"), selected: model.order == "stow") { model.order = "stow" }
                }
                PhonePagedVideoGrid(list: app.list(for: "space:\(model.mid):\(model.order)"), style: .list)
                    .id(model.order)
            }
        case .dynamics:
            DynamicList(feed: model.dynamics, emptyText: L("还没有动态"))
        case .collections:
            VStack(spacing: 10) {
                ForEach(model.collections) { col in
                    Button { app.go(.collection(col)) } label: {
                        HStack(spacing: 12) {
                            Color.clear
                                .frame(width: 92, height: 54)
                                .overlay(RemoteImage(url: thumbnail(col.cover, width: 240)))
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(col.name)
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(2)
                                Text(Lf("共 %@ 个视频", "\(col.total)"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.text2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text3)
                        }
                        .padding(10)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }
}

struct PhoneCollectionView: View {
    @EnvironmentObject var app: AppModel
    let collection: SpaceCollection

    var body: some View {
        PhoneTintedCanvas(tint: Theme.defaultTint, tintHeight: 200) {
            VStack(spacing: 0) {
                PhoneNavHeader(
                    title: collection.name,
                    subtitle: Lf("共 %@ 个视频", "\(collection.total)"),
                    onBack: { app.goBack() }
                )
                ScrollView {
                    PhonePagedVideoGrid(list: app.list(for: collection.listKey), style: .list)
                        .padding(.horizontal, PhoneMetrics.pagePadH)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                }
            }
        }
    }
}

// MARK: - Phone Messages Page

struct PhoneMessagesView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var center = MessageCenter.shared

    var body: some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x253B38, light: 0xDCEEEB), tintHeight: 200) {
            VStack(spacing: 0) {
                if !app.account.loggedIn {
                    PhoneNavHeader(title: L("消息中心"), onBack: { app.goBack() })
                    PhoneLoginPrompt(what: L("消息"))
                } else if let pane = center.pane {
                    // Detail conversation or system notices
                    switch pane {
                    case .system:
                        PhoneNavHeader(title: L("系统通知"), onBack: {
                            withAnimation(Motion.snappy) { center.pane = nil }
                        })
                        systemNoticesList
                    case .chat(let id):
                        if let session = center.session(id) {
                            ConversationView(session: session, onBack: {
                                withAnimation(Motion.snappy) { center.pane = nil }
                            })
                            .id(session.id)
                        } else {
                            PhoneNavHeader(title: L("私信"), onBack: { center.pane = nil })
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    }
                } else {
                    PhoneNavHeader(title: L("消息中心"), onBack: { app.goBack() })
                    messageTabs
                    ScrollView {
                        VStack(spacing: 8) {
                            switch center.tab {
                            case .chat:
                                chatListBody
                            case .reply, .at, .like:
                                noticeFeedBody(tab: center.tab)
                            }
                        }
                        .padding(.horizontal, PhoneMetrics.pagePadH)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    }
                    .refreshable {
                        if center.tab == .chat { await center.loadSessions(reset: true) }
                        else { await center.loadFeed(center.tab, more: false) }
                    }
                }
            }
        }
        .task {
            guard app.account.loggedIn else { return }
            await center.loadSessions()
        }
        .onChange(of: center.tab) { _, tab in
            guard app.account.loggedIn else { return }
            Task {
                if tab == .chat { await center.loadSessions() }
                else { await center.loadFeed(tab) }
            }
        }
    }

    private var messageTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                tabChip(.chat, title: L("私信"), badge: center.unread.chat + center.unread.system)
                tabChip(.reply, title: L("回复我的"), badge: center.unread.reply)
                tabChip(.at, title: L("@我的"), badge: center.unread.at)
                tabChip(.like, title: L("收到的赞"), badge: center.unread.like)
            }
            .padding(.horizontal, PhoneMetrics.pagePadH)
            .padding(.bottom, 8)
        }
    }

    private func tabChip(_ tab: MessageCenter.Tab, title: String, badge: Int) -> some View {
        let label = badge > 0 ? "\(title) \(badge > 99 ? "99+" : "\(badge)")" : title
        return PhoneFilterChip(title: label, selected: center.tab == tab) {
            withAnimation(Motion.snappy) { center.tab = tab }
        }
    }

    private var chatListBody: some View {
        VStack(spacing: 6) {
            // System notices entry
            Button {
                withAnimation(Motion.snappy) { center.pane = .system }
                Task { await center.loadSystem() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.blue, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("系统通知")).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
                        Text(L("官方通知与活动消息")).font(.system(size: 12.5)).foregroundStyle(Theme.text3).lineLimit(1)
                    }
                    Spacer()
                    UnreadBadge(count: center.unread.system)
                    Image(systemName: "chevron.right").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Theme.text3)
                }
                .padding(10)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.pressable)

            ForEach(center.sessions) { s in
                Button {
                    withAnimation(Motion.snappy) { center.pane = .chat(s.id) }
                } label: {
                    HStack(spacing: 12) {
                        Avatar(url: s.face, size: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(s.name.isEmpty ? " " : s.name)
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let t = s.time {
                                    Text(formatRelativeDate(t))
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.text3)
                                }
                            }
                            HStack {
                                Text(s.preview)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.text2)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                UnreadBadge(count: s.unread)
                            }
                        }
                    }
                    .padding(10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.pressable)
            }

            if center.loadingSessions {
                ProgressView().controlSize(.small).padding(.vertical, 12)
            }
        }
    }

    private func noticeFeedBody(tab: MessageCenter.Tab) -> some View {
        let items = center.feeds[tab] ?? []
        return VStack(spacing: 8) {
            if items.isEmpty && center.loadingFeed.contains(tab) {
                ProgressView().padding(.vertical, 40)
            } else if items.isEmpty {
                Text(L("暂无消息")).font(.system(size: 13.5)).foregroundStyle(Theme.text3).padding(.vertical, 48)
            } else {
                ForEach(items) { n in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if let p = n.people.first {
                                Avatar(url: p.face, size: 32)
                                Text(p.name).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.text)
                            }
                            Text(n.action).font(.system(size: 12.5)).foregroundStyle(Theme.text2).lineLimit(1)
                            Spacer()
                            if let t = n.time {
                                Text(formatRelativeDate(t)).font(.system(size: 11)).foregroundStyle(Theme.text3)
                            }
                        }
                        if !n.body.isEmpty {
                            Text(n.body).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                        }
                        if !n.quote.isEmpty {
                            Text(n.quote)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(2)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    private var systemNoticesList: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let list = center.system {
                    if list.isEmpty {
                        Text(L("暂无系统通知")).font(.system(size: 13.5)).foregroundStyle(Theme.text3).padding(.vertical, 48)
                    } else {
                        ForEach(list) { n in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(n.title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text)
                                    Spacer()
                                    if let t = n.time {
                                        Text(formatRelativeDate(t)).font(.system(size: 11)).foregroundStyle(Theme.text3)
                                    }
                                }
                                Text(n.body).font(.system(size: 13)).foregroundStyle(Theme.text2)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                } else {
                    ProgressView().padding(.vertical, 48)
                }
            }
            .padding(.horizontal, PhoneMetrics.pagePadH)
            .padding(.vertical, 10)
        }
    }
}
#endif
