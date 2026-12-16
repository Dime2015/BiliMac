import SwiftUI
import VideoToolbox

/// Settings speak through controls and small previews; anything longer than a few words lives in a tooltip.
private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用", route = "线路", quality = "画质", sound = "声音", play = "播放", display = "外接显示器与后台", info = "界面", danmaku = "弹幕", account = "账号", keys = "快捷键"
    var id: String { rawValue }
    static var visibleCases: [SettingsSection] {
        #if os(iOS)
        [.general, .route, .quality, .sound, .play, .display, .info, .danmaku, .account]
        #else
        [.general, .route, .quality, .sound, .play, .info, .danmaku, .account, .keys]
        #endif
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .route: return "antenna.radiowaves.left.and.right"
        case .quality: return "sparkles.tv"
        case .sound: return "speaker.wave.2"
        case .play: return "play.circle"
        case .display: return "tv.and.mediabox"
        case .info: return "rectangle.inset.filled"
        case .danmaku: return "text.bubble"
        case .account: return "person.crop.circle"
        case .keys: return "keyboard"
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @State private var selected: SettingsSection = .general
    #if os(iOS)
    @State private var phonePath: [SettingsSection] = []
    #endif

    var body: some View {
        #if os(iOS)
        if Platform.isPhone {
            phoneSettingsBody
        } else {
            standardSettingsBody
        }
        #else
        standardSettingsBody
        #endif
    }

    #if os(iOS)
    private var phoneSettingsBody: some View {
        NavigationStack(path: $phonePath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    phoneCategoryCard(items: [.account, .general, .info])
                    phoneCategoryCard(items: [.play, .quality, .sound, .route, .danmaku])
                    phoneCategoryCard(items: [.display])
                    VersionFooter()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("设置"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.canBack ? app.goBack() : app.go(.home)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                            Text(L("返回"))
                        }
                    }
                }
            }
            .navigationDestination(for: SettingsSection.self) { section in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        phoneSectionView(section)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                }
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(phoneTitle(for: section))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            guard let f = app.settingsFocus, let s = SettingsSection(rawValue: f) else { return }
            app.settingsFocus = nil
            phonePath = [s]
        }
    }

    private func phoneTitle(for section: SettingsSection) -> String {
        switch section {
        case .display: return L("外接显示器（高级）")
        case .play: return L("播放与后台")
        case .quality: return L("画质与网络")
        case .info: return L("界面与布局")
        default: return L(section.rawValue)
        }
    }

    private func phoneSummary(for section: SettingsSection) -> String {
        switch section {
        case .general: return settings.appearance.label
        case .route: return settings.cdnNode.short
        case .quality: return settings.qualityPreset.label
        case .sound: return settings.audioPref.label
        case .play: return settings.backgroundAudio ? L("后台播放开") : ""
        case .display: return settings.externalDisplayNativeStream ? L("已开启") : L("已关闭")
        case .info: return settings.phoneFeedLayout.label
        case .danmaku: return settings.danmakuOn ? L("已开启") : L("已关闭")
        case .account: return app.account.loggedIn ? (app.account.name ?? L("已登录")) : L("未登录")
        case .keys: return ""
        }
    }

    private func phoneCategoryCard(items: [SettingsSection]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, section in
                NavigationLink(value: section) {
                    HStack(spacing: 12) {
                        RowIcon(name: section.icon)
                        Text(phoneTitle(for: section))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        Text(phoneSummary(for: section))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.text3)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.text3)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if idx < items.count - 1 {
                    Rectangle().fill(Theme.text.opacity(0.07)).frame(height: 1).padding(.leading, 54)
                }
            }
        }
        .background(Theme.text.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private func phoneSectionView(_ section: SettingsSection) -> some View {
        switch section {
        case .general: GeneralSection()
        case .route: RouteSection()
        case .quality: QualitySection()
        case .sound: SoundSection()
        case .play: PlaybackSection()
        case .display: ExternalDisplaySection()
        case .info: InfoSection()
        case .danmaku: DanmakuSection()
        case .account: AccountSection()
        case .keys: EmptyView()
        }
    }
    #endif

    private var standardSettingsBody: some View {
        GeometryReader { g in
            let wide = g.size.width >= 820
            ScrollViewReader { proxy in
                Group {
                    if wide {
                        HStack(spacing: Platform.isIOS ? 0 : 8) {
                            sidebar(proxy: proxy)
                                .frame(width: Platform.isIOS ? 210 : 240)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Platform.isIOS ? 0 : 10, style: .continuous))
                            #if os(iOS)
                            Rectangle().fill(Theme.line.opacity(0.22)).frame(width: 1)
                            #endif
                            contentScroll(proxy: proxy, padH: Platform.isIOS ? 24 : 40)
                        }
                    } else {
                        VStack(spacing: Platform.isIOS ? 0 : 8) {
                            compactHeader(proxy: proxy)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Platform.isIOS ? 0 : 10, style: .continuous))
                            #if os(iOS)
                            Rectangle().fill(Theme.line.opacity(0.22)).frame(height: 1)
                            #endif
                            contentScroll(proxy: proxy, padH: 16)
                        }
                    }
                }
                .onAppear {
                    // Opened from a toast (e.g. the phone-feed fallback): go straight to that section.
                    guard let f = app.settingsFocus, let s = SettingsSection(rawValue: f) else { return }
                    app.settingsFocus = nil
                    selected = s
                    DispatchQueue.main.async { proxy.scrollTo(s, anchor: .top) }
                }
            }
        }
    }

    private func sidebar(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { app.canBack ? app.goBack() : app.go(.home) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    Text(L("返回")).font(.system(size: 13))
                }
                .foregroundStyle(Theme.text2)
                .touchHitTarget(40)
            }
            .buttonStyle(.pressable)
            .padding(.horizontal, 12)
            .padding(.top, Platform.isIOS ? 18 : 34)
            .padding(.bottom, 18)
            Text(L("设置")).font(.system(size: 24, weight: .black)).padding(.horizontal, 12).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(SettingsSection.visibleCases) { s in
                        Button {
                            selected = s
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(s, anchor: .top) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: s.icon).font(.system(size: 13, weight: .semibold)).frame(width: 18)
                                Text(L(s.rawValue)).font(.system(size: 14, weight: .bold))
                            }
                            .foregroundStyle(selected == s ? Theme.text : Theme.text2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 38)
                            .background(selected == s ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }

    private func compactHeader(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { app.canBack ? app.goBack() : app.go(.home) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                        Text(L("返回")).font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.text2)
                    .touchHitTarget(44)
                }
                .buttonStyle(.pressable)
                Text(L("设置")).font(.system(size: 22, weight: .black))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SettingsSection.visibleCases) { s in
                        Button {
                            selected = s
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(s, anchor: .top) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: s.icon).font(.system(size: 12, weight: .semibold))
                                Text(L(s.rawValue)).font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(selected == s ? Theme.text : Theme.text2)
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(selected == s ? Theme.raised : Theme.text.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    private func contentScroll(proxy: ScrollViewProxy, padH: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                GeneralSection().id(SettingsSection.general)
                RouteSection().id(SettingsSection.route)
                QualitySection().id(SettingsSection.quality)
                SoundSection().id(SettingsSection.sound)
                PlaybackSection().id(SettingsSection.play)
                #if os(iOS)
                ExternalDisplaySection().id(SettingsSection.display)
                #endif
                InfoSection().id(SettingsSection.info)
                DanmakuSection().id(SettingsSection.danmaku)
                AccountSection().id(SettingsSection.account)
                #if os(macOS)
                KeysSection().id(SettingsSection.keys)
                #endif
                VersionFooter()
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(.horizontal, padH)
            .padding(.vertical, Platform.isIOS ? 20 : 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Platform.isIOS ? 0 : 10, style: .continuous))
    }
}

// MARK: - Building blocks

private extension View {
    @ViewBuilder func tip(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
    func rowDivider() -> some View {
        overlay(alignment: .bottom) { Rectangle().fill(Theme.text.opacity(0.07)).frame(height: 1).padding(.leading, 40) }
    }
}

/// A section: its title and one card of rows.
private struct SettingsGroup<Content: View>: View {
    let section: SettingsSection
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !Platform.isPhone {
                Text(L(section.rawValue)).font(.system(size: 22, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, Platform.isPhone ? 14 : 16)
                .padding(.bottom, -1)        // hides the last row's divider under the card's edge
                .background(Theme.text.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// The glyph in front of a row. nil marks a row that belongs to the one above it.
private struct RowIcon: View {
    let name: String?
    var body: some View {
        if let name {
            Image(systemName: name).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text2)
                .frame(width: 28, height: 28)
                .background(Theme.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.text3)
                .frame(width: 28, height: 28)
        }
    }
}

/// Live data under a title (a path, a host); never an explanation.
private struct Detail: View {
    let text: String
    var mono = false
    var body: some View {
        Text(text).font(.system(size: 12, design: mono ? .monospaced : .default)).foregroundStyle(Theme.meta)
            .lineLimit(mono ? 1 : (Platform.isPhone ? 2 : 1))
            .truncationMode(mono ? .middle : .tail)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Row<Info: View, Trailing: View>: View {
    let icon: String?
    let title: String
    var help: String? = nil
    @ViewBuilder var info: () -> Info
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                RowIcon(name: icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14)).fixedSize(horizontal: true, vertical: false)
                    info()
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) { trailing() }.fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    RowIcon(name: icon)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 14))
                        info()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { trailing() }
                }
                .padding(.leading, Platform.isPhone ? 0 : 40)
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .tip(help)
        .rowDivider()
    }
}

extension Row where Info == EmptyView {
    init(icon: String?, title: String, help: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(icon: icon, title: title, help: help, info: { EmptyView() }, trailing: trailing)
    }
}

private struct ToggleRow<Extra: View>: View {
    let icon: String?
    let title: String
    var help: String? = nil
    @Binding var isOn: Bool
    @ViewBuilder var extra: () -> Extra
    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                RowIcon(name: icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14))
                    extra()
                }
            }
        }
        .toggleStyle(PinkToggleStyle())
        .padding(.vertical, 11)
        .tip(help)
        .rowDivider()
    }
}

extension ToggleRow where Extra == EmptyView {
    init(icon: String?, title: String, help: String? = nil, isOn: Binding<Bool>) {
        self.init(icon: icon, title: title, help: help, isOn: isOn) { EmptyView() }
    }
}

private struct SliderRow: View {
    let icon: String
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var width: CGFloat = 180
    let format: (Double) -> String
    var body: some View {
        Row(icon: icon, title: title) {
            ThinSlider(value: Binding(get: { (value - range.lowerBound) / (range.upperBound - range.lowerBound) },
                                      set: { value = range.lowerBound + $0 * (range.upperBound - range.lowerBound) }))
                .frame(width: width)
            Text(format(value)).font(Theme.mono).foregroundStyle(Theme.text2).frame(width: 44, alignment: .trailing)
        }
    }
}

/// A small capsule: a glyph and one or two words.
private struct Tag: View {
    let icon: String
    let text: String
    var tint: Color = Theme.text2
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .bold))
            Text(text)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Theme.text.opacity(0.06), in: Capsule())
    }
}

// MARK: - Sections

private struct GeneralSection: View {
    @State private var language = AppLanguage.override
    @State private var cacheSizeBytes = ImageCache.shared.diskUsageBytes
    @ObservedObject private var s = AppSettings.shared
    var body: some View {
        SettingsGroup(section: .general) {
            Row(icon: "circle.lefthalf.filled", title: L("外观"), help: L("播放器始终保持深色")) {
                SlidingChips(options: AppAppearance.allCases.map { ($0, $0.label) },
                             selection: Binding(get: { s.appearance },
                                                set: { v in AppearanceTransition.crossfade { s.appearance = v } }))
            }
            Row(icon: "globe", title: L("语言")) {
                if language != AppLanguage.override || AppLanguage.pendingRestart {
                    PillButton(title: Platform.isIOS ? L("前往系统设置") : L("立即重新启动"), icon: Platform.isIOS ? "gear" : "arrow.clockwise", filled: true) { AppLanguage.relaunch() }
                        .transition(.scale.combined(with: .opacity))
                }
                Dropdown(options: AppLanguage.choices, selection: $language)
            }
            #if os(macOS)
            Row(icon: "folder", title: L("下载位置"),
                info: { Detail(text: (s.downloadFolder.path as NSString).abbreviatingWithTildeInPath) }) {
                PillButton(title: L("在访达中显示"), icon: "arrow.up.forward.app") { Platform.openURL(s.downloadFolder) }
                PillButton(title: L("更改…")) { _ = AppSettings.chooseDownloadFolder() }
            }
            #else
            Row(icon: "folder", title: L("下载位置"),
                info: { Detail(text: Lf("文件 App · 我的 %@ › BiliMac", Platform.deviceDisplayName)) }) {
                EmptyView()
            }
            Row(icon: "internaldrive", title: L("图片缓存"),
                info: { Detail(text: formatBytes(cacheSizeBytes)) }) {
                PillButton(title: L("清理缓存")) {
                    ImageCache.shared.clearAllCaches()
                    cacheSizeBytes = ImageCache.shared.diskUsageBytes
                    AppModel.shared.notify(L("已清理图片缓存"))
                }
            }
            #endif
        }
        .animation(Motion.pop, value: language)
        .onChange(of: language) { _, v in AppLanguage.set(v) }
        .onAppear { cacheSizeBytes = ImageCache.shared.diskUsageBytes }
    }
}

private struct RouteSection: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    @StateObject private var test = SpeedTest()

    var body: some View {
        SettingsGroup(section: .route) {
            if Platform.isPhone {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        RowIcon(name: "antenna.radiowaves.left.and.right")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("视频线路")).font(.system(size: 14))
                            if let e = test.error {
                                Text(e).font(.system(size: 12)).foregroundStyle(Theme.pink).lineLimit(2)
                            } else {
                                HStack(spacing: 5) {
                                    Circle().fill(Color(hex: 0x4CC38A)).frame(width: 6, height: 6)
                                    Detail(text: currentHost, mono: true)
                                }
                            }
                        }
                        Spacer()
                        PillButton(title: L("测速"), icon: "speedometer", filled: true) { Task { await test.run() } }
                            .disabled(test.running != nil)
                            .opacity(test.running != nil ? 0.5 : 1)
                            .fixedSize()
                    }
                    HStack(spacing: 3) {
                        ForEach(CDNNode.allCases) { n in
                            Button {
                                s.cdnNode = n
                                app.nowPlaying?.reloadStream()
                            } label: {
                                VStack(spacing: 2) {
                                    Text(n.short).font(.system(size: 13, weight: .bold))
                                    Group {
                                        if n == .auto { Text(LinePicker.shared.recentBest.map(LinePicker.short) ?? "—") }
                                        else if test.running == n { ProgressView().controlSize(.mini).frame(height: 12) }
                                        else if let v = test.results[n] { Text(String(format: "%.1fM", v)) }
                                        else if test.failed.contains(n) { Image(systemName: "xmark") }
                                        else { Text("—") }
                                    }
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .opacity(0.8)
                                }
                                .foregroundStyle(s.cdnNode == n ? Theme.onPrimary : Theme.text2)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .padding(.vertical, 4).padding(.horizontal, 2)
                                .background(s.cdnNode == n ? Theme.pink : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    .padding(3)
                    .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }
                .padding(.vertical, 12)
                .rowDivider()
            } else {
                Row(icon: "antenna.radiowaves.left.and.right", title: L("视频线路"), help: L("把海外节点改写到所选节点"), info: {
                    if let e = test.error {
                        Text(e).font(.system(size: 12)).foregroundStyle(Theme.pink).lineLimit(1)
                    } else {
                        HStack(spacing: 5) {
                            Circle().fill(Color(hex: 0x4CC38A)).frame(width: 6, height: 6)
                            Detail(text: currentHost, mono: true)
                        }
                    }
                }) {
                    HStack(spacing: 4) {
                        ForEach(CDNNode.allCases) { n in
                            Button {
                                s.cdnNode = n
                                app.nowPlaying?.reloadStream()
                            } label: {
                                VStack(spacing: 1) {
                                    Text(n.short).font(.system(size: 13, weight: .bold))
                                    Group {
                                        if n == .auto { Text(LinePicker.shared.recentBest.map(LinePicker.short) ?? "—") }
                                        else if test.running == n { ProgressView().controlSize(.mini).frame(height: 12) }
                                        else if let v = test.results[n] { Text(String(format: "%.1fM", v)) }
                                        else if test.failed.contains(n) { Image(systemName: "xmark") }
                                        else { Text("—") }
                                    }
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .opacity(0.8)
                                }
                                .foregroundStyle(s.cdnNode == n ? Theme.onPrimary : Theme.text2)
                                .frame(minWidth: 56)
                                .padding(.vertical, 6).padding(.horizontal, 6)
                                .background(s.cdnNode == n ? Theme.pink : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressable)
                            .help(n.label)
                        }
                    }
                    .padding(3)
                    .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    PillButton(title: L("测速"), icon: "speedometer") { Task { await test.run() } }
                        .disabled(test.running != nil)
                        .opacity(test.running != nil ? 0.5 : 1)
                        .help(L("用同一个热门视频分段分别测试四条线路约 6 秒"))
                }
            }
        }
        .task { if autoTest, test.results.isEmpty { await test.run() } }
    }

    private var autoTest: Bool { ProcessInfo.processInfo.environment["BILIMAC_SPEEDTEST"] != nil }

    private var currentHost: String {
        if let h = app.nowPlaying?.stream?.stats.lastHost ?? app.nowPlaying?.stream?.video.urls.first?.host {
            return h.replacingOccurrences(of: ".bilivideo.com", with: "")
        }
        if s.cdnNode == .auto, let h = LinePicker.shared.recentBest { return h.replacingOccurrences(of: ".bilivideo.com", with: "") }
        return (s.cdnNode.host ?? L("接口默认节点")).replacingOccurrences(of: ".bilivideo.com", with: "")
    }
}

private struct QualitySection: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    var body: some View {
        SettingsGroup(section: .quality) {
            Row(icon: "dial.medium", title: L("画质策略"), help: s.qualityPreset.detail, info: {
                QualityChain(order: s.qualityOrder, vip: app.account.isVip || Env.demo, loggedIn: app.account.loggedIn || Env.demo)
                    .padding(.top, 4)
            }) {
                SlidingChips(options: QualityPreset.allCases.map { ($0, $0.label) }, selection: $s.qualityPreset)
            }
            if s.qualityPreset == .max {
                ToggleRow(icon: nil, title: L("HDR / 杜比视界优先"), help: L("排在 4K 前面。需要支持 HDR 的屏幕，普通屏幕上画面会发灰"), isOn: $s.preferHDR)
            }
            Row(icon: "sun.max", title: L("HDR 亮度"), help: L("自动：窗口里柔和、全屏时完整")) {
                SlidingChips(options: HDRBrightness.allCases.map { ($0, $0.label) }, selection: $s.hdrBrightness)
            }
            ToggleRow(icon: "circle.hexagongrid", title: L("杜比视界：按官方方式播放"),
                      help: L("按 HLG / HDR10 基础层播放，更亮，和官方客户端一致"), isOn: $s.dolbyVisionOfficial)
            ToggleRow(icon: "arrow.down.right.and.arrow.up.left", title: L("卡顿时自动降档，恢复后升回"),
                      help: L("反复卡顿时降一档，网速恢复后升回；手动选的画质不受影响"), isOn: $s.autoDowngrade)
            Row(icon: "cpu", title: L("视频编码"), help: L("硬件解码")) {
                HWBadge(name: "HEVC", ok: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC))
                HWBadge(name: "AV1", ok: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
                Dropdown(options: CodecPref.allCases.map { ($0, $0.label) }, selection: $s.codec)
            }
            if Platform.isPhone {
                Row(icon: "antenna.radiowaves.left.and.right", title: L("移动网络画质上限")) {
                    Dropdown(options: CellularQualityCap.allCases.map { ($0, $0.label) }, selection: $s.cellularQualityCap)
                }
                ToggleRow(icon: "wifi", title: L("仅 Wi-Fi 下离线缓存"), isOn: $s.wifiOnlyDownload)
            }
            ToggleRow(icon: "wand.and.stars", title: L("画质增强（超分辨率）"),
                      help: L("画面比视频本身大时，在本机放大补细节；HDR 视频不处理"), isOn: $s.superResolution)
        }
    }
}

/// HEVC ✓ / AV1 ✗: whether this Mac decodes the codec in hardware.
private struct HWBadge: View {
    let name: String
    let ok: Bool
    var body: some View {
        Tag(icon: ok ? "checkmark" : "xmark", text: name, tint: ok ? Theme.text2 : Theme.text3)
            .strikethrough(!ok, color: Theme.text3)
    }
}

private struct SoundSection: View {
    @ObservedObject private var s = AppSettings.shared
    private var effectNote: String { L("开启后起播可能慢 1–2 秒；无损和杜比音轨保持原声") }
    var body: some View {
        SettingsGroup(section: .sound) {
            if Platform.isPhone {
                Row(icon: "hifispeaker", title: L("首选音质")) {
                    Dropdown(options: AudioPref.allCases.map { ($0, $0.label) }, selection: $s.audioPref)
                }
            } else {
                Row(icon: "hifispeaker", title: L("音质"), help: L("需要大会员。也可以点播放器底栏的音质标记临时切换")) {
                    SlidingChips(options: AudioPref.allCases.map { ($0, $0.label) }, selection: $s.audioPref)
                }
            }
            ToggleRow(icon: "waveform.path.ecg", title: L("响度均衡"), help: L("每个视频音量相近，切换视频不用再调音量") + "\n" + effectNote,
                      isOn: $s.audioLoudness) {
                if Platform.isPhone {
                    Text(effectNote).font(.system(size: 11.5)).foregroundStyle(Theme.meta)
                }
            }
            ToggleRow(icon: "person.wave.2", title: L("人声增强"), help: L("突出对白、压低背景声，适合口播、访谈和 Vlog") + "\n" + effectNote,
                      isOn: $s.audioVoice)
        }
    }
}

private struct PlaybackSection: View {
    @ObservedObject private var s = AppSettings.shared
    var body: some View {
        SettingsGroup(section: .play) {
            ToggleRow(icon: "cup.and.saucer", title: L("播放时不休眠"), help: L("暂停后按系统设置照常休眠"), isOn: $s.keepAwake)
            ToggleRow(icon: "clock.arrow.circlepath", title: L("从上次观看的位置继续播放"), isOn: $s.resumePlayback)
            ToggleRow(icon: "arrow.triangle.2.circlepath", title: L("同步观看历史到哔哩哔哩账号"), help: L("和官方客户端共用历史记录与续播进度"), isOn: $s.reportHistory)
            ToggleRow(icon: "forward.end", title: L("精选：播完自动下一个"), isOn: $s.featuredAutoNext)
            ToggleRow(icon: "forward.end.alt", title: L("视频页：播完自动播放相关推荐"), help: L("分 P 视频总是按顺序连播"), isOn: $s.detailAutoNext)
            #if os(iOS)
            if Platform.isPhone {
                ToggleRow(icon: "speaker.wave.2.circle", title: L("后台音频播放"), isOn: $s.backgroundAudio) {
                    Text(L("切到后台或锁屏后继续播放音频")).font(.system(size: 11.5)).foregroundStyle(Theme.meta)
                }
                ToggleRow(icon: "pip.enter", title: L("切后台自动画中画"), isOn: $s.autoPiP) {
                    Text(L("返回桌面时自动进入画中画")).font(.system(size: 11.5)).foregroundStyle(Theme.meta)
                }
            }
            #endif
        }
    }
}

#if os(iOS)
private struct ExternalDisplaySection: View {
    @ObservedObject private var s = AppSettings.shared
    @ObservedObject private var ext = ExternalDisplayManager.shared
    @ObservedObject private var audio = AudioSessionManager.shared
    var body: some View {
        SettingsGroup(section: .display) {
            ToggleRow(icon: "tv.and.mediabox", title: L("外接显示器独立视频流"),
                      help: Platform.isPhone
                        ? L("连接 USB-C 外接显示器时自动输出全屏原生视频流，锁屏仍可继续播放")
                        : L("镜像显示器下自动输出全屏原生视频流，锁屏或合盖可继续播放；台前调度扩展桌面可在播放器底栏点外接窗口图标独立播放"),
                      isOn: $s.externalDisplayNativeStream) {
                if Platform.isPhone {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("连接 USB-C 外接显示器时独立输出视频流，锁屏仍可继续播放（外接时自动停用弹幕与画质增强）"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.meta)
                            .fixedSize(horizontal: false, vertical: true)
                        if ext.isAnyExternalDisplayConnected || ext.isExternalDirectActive {
                            let resText = ext.externalScreenResolution.isEmpty ? "-" : ext.externalScreenResolution
                            Detail(text: Lf("已连接外接屏：%@", resText))
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Detail(text: L("单场景原生 AVKit 直出，镜像模式下将外接画面移交系统接管以测试锁屏/合盖播放（外接时自动停用弹幕与增强处理）"))
                        let resText = ext.externalScreenResolution.isEmpty ? "-" : ext.externalScreenResolution
                        Detail(text: Lf("外接状态：原生接管(%@) · 硬件信号(%@) · 镜像(%@) · 屏幕(%@)",
                                        ext.isExternalDirectActive ? L("已接管") : (ext.isHandshakingExternal ? L("协商中") : L("否")),
                                        ext.hasExternalDisplayHardwareSignal ? L("是") : L("否"),
                                        ext.isExternalScreenMirrored ? L("是") : L("否"),
                                        "\(ext.screenCount) · \(resText)"))
                        let outName = audio.currentOutputName.isEmpty ? "-" : audio.currentOutputName
                        Detail(text: Lf("当前音频：%@", outName))
                    }
                }
            }
            if !Platform.isPhone {
                ToggleRow(icon: "speaker.wave.2.circle", title: L("后台音频播放"),
                          help: L("切到后台或锁屏后继续播放音频"),
                          isOn: $s.backgroundAudio)
                ToggleRow(icon: "pip.enter", title: L("切后台自动画中画"),
                          help: L("返回桌面时自动进入画中画"),
                          isOn: $s.autoPiP)
            }
            displayAudioRoutingBlock
        }
        .onChange(of: s.externalDisplayNativeStream) { _, on in ExternalDisplayManager.shared.send(.nativeStreamSettingChanged(on)) }
        .onChange(of: s.autoPiP) { _, _ in PiPManager.shared.updateAutoPiP() }
    }

    private var displayAudioRoutingBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    RowIcon(name: "airplayaudio")
                    audioRoutingHeaderInfo
                    Spacer(minLength: 8)
                    AirPlayRouteButton(tint: Theme.text).frame(width: 36, height: 36)
                    PillButton(
                        title: ext.isAnyExternalDisplayConnected ? L("为当前显示器添加规则") : L("添加显示器规则"),
                        icon: "plus",
                        filled: true
                    ) { addCurrentDisplayProfile() }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        RowIcon(name: "airplayaudio")
                        audioRoutingHeaderInfo
                        Spacer(minLength: 4)
                        AirPlayRouteButton(tint: Theme.text).frame(width: 36, height: 36)
                    }
                    PillButton(
                        title: ext.isAnyExternalDisplayConnected ? L("为当前显示器添加规则") : L("添加显示器规则"),
                        icon: "plus",
                        filled: true
                    ) { addCurrentDisplayProfile() }
                    .padding(.leading, 40)
                }
            }

            if !s.displayAudioProfiles.isEmpty {
                VStack(spacing: 10) {
                    ForEach($s.displayAudioProfiles) { $profile in
                        DisplayAudioProfileCard(
                            profile: $profile,
                            isMatched: ext.matchingAudioProfile()?.id == profile.id,
                            onTest: { ext.runAirPlayShortcut(named: profile.shortcutName) },
                            onDelete: {
                                let targetID = profile.id
                                s.displayAudioProfiles.removeAll { $0.id == targetID }
                            }
                        )
                    }
                }
                .padding(.leading, Platform.isPhone ? 0 : 40)
            }

            Text(Platform.isPhone
                 ? L("iOS 不允许第三方 App 直接指定某台 HomePod，需配合系统「快捷指令」实现自动切换：在「快捷指令」App 新建 1 步指令，添加「更改播放目标」→ 选择你的 HomePod，并将指令名称填在上方，连上对应显示器后将自动切换并切回 BiliMac。")
                 : L("iPadOS 不允许第三方 App 直接指定某台 HomePod，需配合系统「快捷指令」实现自动切换：在「快捷指令」App 新建 1 步指令，添加「更改播放目标」→ 选择你的 HomePod，并将指令名称填在上方，连上对应显示器后将自动切换并切回 BiliMac。"))
                .font(.system(size: 12))
                .foregroundStyle(Theme.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Platform.isPhone ? 0 : 40)
        }
        .padding(.vertical, 12)
    }

    private var audioRoutingHeaderInfo: some View {
        let curOut = audio.currentOutputName.isEmpty ? "-" : audio.currentOutputName
        let dispParts = [
            ext.externalScreenResolution,
            audio.lastExternalHardwarePortName,
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            Text(L("按显示器自动连接 AirPlay 音频"))
                .font(.system(size: 14))
            Detail(text: dispParts.isEmpty
                ? Lf("当前音频：%@", curOut)
                : Lf("当前外接：%@ · 音频：%@", dispParts, curOut))
        }
    }

    private func addCurrentDisplayProfile() {
        let hw = audio.lastExternalHardwarePortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = ext.externalScreenResolution.trimmingCharacters(in: .whitespacesAndNewlines)
        let defName: String
        if !hw.isEmpty {
            defName = hw
        } else if res == "5120×2880" {
            defName = "Studio Display"
        } else {
            defName = L("外接显示器")
        }
        let target = (audio.isAirPlayAudioActive && !audio.currentOutputName.isEmpty) ? audio.currentOutputName : "HomePod"
        s.displayAudioProfiles.append(
            DisplayAudioProfile(
                displayName: defName,
                resolution: res,
                hardwarePortKeyword: hw,
                targetSpeakerName: target,
                shortcutName: "",
                autoRunOnConnect: true
            )
        )
    }
}

private struct DisplayAudioProfileCard: View {
    @Binding var profile: DisplayAudioProfile
    let isMatched: Bool
    let onTest: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let hasShortcut = !profile.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            if Platform.isPhone {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "display")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isMatched ? Theme.pink : Theme.text2)
                        TextField(L("显示器名称（如 Studio Display）"), text: $profile.displayName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .semibold))
                            .autocorrectionDisabled()
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(Theme.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    HStack(spacing: 8) {
                        Text(L("自动连接")).font(.system(size: 13)).foregroundStyle(Theme.text2)
                        Toggle("", isOn: $profile.autoRunOnConnect)
                            .toggleStyle(PinkToggleStyle())
                            .labelsHidden()
                            .fixedSize()
                        Spacer()
                        Button(action: onDelete) {
                            Label(L("删除"), systemImage: "trash")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.text3)
                                .touchHitTarget(40)
                        }
                        .buttonStyle(.pressable)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "display")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isMatched ? Theme.pink : Theme.text2)
                    TextField(L("显示器名称（如 Studio Display）"), text: $profile.displayName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .semibold))
                        .autocorrectionDisabled()
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(Theme.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text(L("自动连接"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text2)
                        .fixedSize()
                    Toggle("", isOn: $profile.autoRunOnConnect)
                        .toggleStyle(PinkToggleStyle())
                        .labelsHidden()
                        .fixedSize()
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text3)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.pressable)
                }
            }

            LazyVGrid(columns: Platform.isPhone ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                field(title: L("匹配分辨率"), placeholder: "5120×2880", text: $profile.resolution, mono: true)
                field(title: L("硬件音频特征"), placeholder: L("可选，如 Studio Display"), text: $profile.hardwarePortKeyword, mono: false)
                field(title: L("目标音箱名"), placeholder: "HomePod", text: $profile.targetSpeakerName, mono: false)
                field(title: L("快捷指令名"), placeholder: L("如：连客厅HomePod"), text: $profile.shortcutName, mono: false)
            }

            HStack(spacing: 8) {
                if isMatched {
                    Tag(icon: "checkmark.circle.fill", text: L("当前已匹配"), tint: Color(hex: 0x4CC38A))
                }
                Spacer()
                PillButton(title: L("测试运行"), icon: "play.fill", action: onTest)
                    .disabled(!hasShortcut)
                    .opacity(hasShortcut ? 1 : 0.45)
            }
        }
        .padding(12)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isMatched ? Theme.pink.opacity(0.45) : Theme.text.opacity(0.08), lineWidth: 1)
        )
    }

    private func field(title: String, placeholder: String, text: Binding<String>, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.text2)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: mono ? .monospaced : .default))
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Theme.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}
#endif

private struct InfoSection: View {
    @ObservedObject private var s = AppSettings.shared
    var body: some View {
        SettingsGroup(section: .info) {
            if Platform.isPhone {
                Row(icon: "square.grid.2x2", title: L("首页视频布局")) {
                    SlidingChips(options: PhoneFeedLayout.allCases.map { ($0, $0.label) }, selection: $s.phoneFeedLayout)
                }
            } else {
                Row(icon: "rectangle.split.1x2", title: L("播放控件位置")) {
                    ChromeLayoutPicker(selection: $s.chromeLayout)
                }
            }
            Row(icon: "info.square", title: L("画面上方信息条"), info: {
                InfoStripSample().opacity(s.infoOverlay == .off ? 0.3 : 1).padding(.top, 6)
            }) {
                SlidingChips(options: InfoOverlayMode.allCases.map { ($0, $0.label) }, selection: $s.infoOverlay)
            }
            Row(icon: "chart.xyaxis.line", title: L("进度条热度"), help: L("按弹幕密度画出视频里最热闹的片段")) {
                SlidingChips(options: HeatMode.allCases.map { ($0, $0.label) }, selection: $s.heatMode)
            }
            #if os(macOS)
            Row(icon: "cursorarrow.click.2", title: L("双击画面"), help: L("应用内全屏（T）铺满窗口；屏幕全屏（F）进入系统全屏。Esc 逐级退出")) {
                SlidingChips(options: [(false, L("应用内全屏")), (true, L("屏幕全屏"))], selection: $s.doubleClickScreenFull)
            }
            Row(icon: "sidebar.left", title: L("精选和视频页的侧栏"), help: L("鼠标移到窗口左边缘即可呼出")) {
                SlidingChips(options: [(false, L("固定")), (true, L("自动隐藏"))], selection: $s.railAutoHide)
            }
            #endif
            ToggleRow(icon: "gauge.with.dots.needle.67percent", title: Platform.isIOS ? L("统计信息浮层") : L("统计信息浮层（I）"), isOn: $s.showStats)
            ToggleRow(icon: "text.below.photo", title: L("精选：显示标题与 UP 主"), isOn: $s.showFeaturedInfo)
        }
    }
}

/// What the info strip above the picture looks like.
private struct InfoStripSample: View {
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach([(L("画质"), L("1080P 60帧"), true), ("HEVC", "2.84 Mbps", false), ("08c", "↓ 31.6 Mbps", true), (L("缓冲"), L("28 秒"), false)], id: \.0) { l, v, a in
                    HStack(spacing: 5) {
                        Text(l).foregroundStyle(.white.opacity(0.55))
                        Text(v).foregroundStyle(a ? Theme.pink : .white)
                    }
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(.black, in: Capsule())
                }
            }
            .padding(.trailing, Platform.isPhone ? 20 : 0)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        }
        .mask {
            if Platform.isPhone {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 22)
                }
            } else {
                Color.black
            }
        }
    }
}

/// Two thumbnails: bars above and below the picture, or laid over it.
private struct ChromeLayoutPicker: View {
    @Binding var selection: ChromeLayout
    var body: some View {
        HStack(spacing: 10) {
            option(.outside, L("画面外"))
            option(.overlay, L("叠加在画面上"))
        }
    }

    private func option(_ v: ChromeLayout, _ title: String) -> some View {
        let on = selection == v
        return Button { withAnimation(Motion.slide) { selection = v } } label: {
            VStack(spacing: 6) {
                PlayerThumb(overlay: v == .overlay)
                    .frame(width: 92, height: 58)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(on ? Theme.pink : Theme.text.opacity(0.12), lineWidth: on ? 2 : 1))
                Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.text : Theme.text2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

private struct PlayerThumb: View {
    let overlay: Bool
    var body: some View {
        VStack(spacing: 0) {
            if !overlay { top.frame(height: 10) }
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color(hex: 0x3B2D63), Color(hex: 0x8A3D66)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .top) { if overlay { top.frame(height: 10).background(.black.opacity(0.35)) } }
                .overlay(alignment: .bottom) { if overlay { bottom.frame(height: 12).background(.black.opacity(0.35)) } }
                .clipShape(RoundedRectangle(cornerRadius: 3))
            if !overlay { bottom.frame(height: 12) }
        }
        .padding(4)
        .background(Color(hex: 0x141414), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var top: some View {
        HStack { Capsule().fill(.white.opacity(0.7)).frame(width: 28, height: 3); Spacer() }.padding(.horizontal, 5)
    }

    private var bottom: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(Theme.pink).frame(width: 30)
            }
            .frame(height: 2)
            HStack(spacing: 3) {
                Circle().fill(.white.opacity(0.7)).frame(width: 3, height: 3)
                Circle().fill(.white.opacity(0.7)).frame(width: 3, height: 3)
                Spacer()
                Circle().fill(.white.opacity(0.7)).frame(width: 3, height: 3)
            }
        }
        .padding(.horizontal, 5)
    }
}

private struct DanmakuSection: View {
    @ObservedObject private var s = AppSettings.shared
    var body: some View {
        SettingsGroup(section: .danmaku) {
            // Preview beside the controls when there is room, above them when the window is narrow.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 20) {
                    controls.frame(minWidth: Platform.isIOS ? 360 : 440)
                    DanmakuPreview().frame(width: 240, height: 135)
                }
                VStack(alignment: .leading, spacing: 0) {
                    DanmakuPreview()
                        .frame(maxWidth: Platform.isPhone ? .infinity : 240)
                        .frame(height: 135)
                        .padding(.top, 14)
                        .padding(.leading, Platform.isIOS ? 0 : 40)
                    controls
                }
            }
            ToggleRow(icon: "person.fill.viewfinder", title: L("防挡人物"), help: L("弹幕从画面里的人身后穿过；播放时会多用一些 GPU"),
                      isOn: $s.danmakuAvoidPeople)
            ToggleRow(icon: "checklist", title: L("互动弹幕"), help: L("UP 主在视频里发起的投票和评分，出现时可以直接参与"),
                      isOn: $s.showInteractive)
            DanmakuFilterEditor(compact: Platform.isPhone)
                .padding(.vertical, 14)
        }
    }
}

private extension DanmakuSection {
    var controls: some View {
        let sw: CGFloat = Platform.isPhone ? 128 : (Platform.isIOS ? 110 : 140)
        return VStack(spacing: 0) {
            ToggleRow(icon: "text.bubble", title: Platform.isIOS ? L("显示弹幕") : L("显示弹幕（D）"), isOn: $s.danmakuOn)
            Group {
                SliderRow(icon: "circle.lefthalf.filled", title: L("不透明度"), value: $s.danmakuOpacity, range: 0.2...1, width: sw) { "\(Int($0 * 100))%" }
                SliderRow(icon: "plus.magnifyingglass", title: L("字号"), value: $s.danmakuScale, range: 0.6...1.6, width: sw) { "\(Int($0 * 100))%" }
                SliderRow(icon: "hare", title: L("速度"), value: $s.danmakuSpeed, range: 0.5...2, width: sw) { String(format: "%.1fx", $0) }
                Row(icon: "rectangle.tophalf.inset.filled", title: L("显示区域")) {
                    SlidingChips(options: [(0.25, "1/4"), (0.5, L("半屏")), (0.75, "3/4"), (1.0, L("全屏"))], selection: $s.danmakuArea)
                }
            }
            .disabled(!s.danmakuOn)
            .opacity(s.danmakuOn ? 1 : 0.4)
        }
    }
}

/// Sample danmaku drawn with the current opacity, size, speed and area, so each slider shows what it does.
struct DanmakuPreview: View {
    @ObservedObject private var s = AppSettings.shared
    @State private var visible = false
    private static let samples: [(String, UInt32)] = [
        ("前方高能", 0xFFFFFF), ("哈哈哈哈哈", 0xFFFFFF), ("awsl", 0xFB7299), ("名场面", 0xFFE14D),
        ("2333", 0xFFFFFF), ("泪目", 0x6CD3FF), ("来了来了", 0xFFFFFF), ("好耶", 0xFFFFFF),
    ]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x3B2D63), Color(hex: 0x8A3D66)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if s.danmakuOn {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !visible)) { tl in
                    Canvas { ctx, size in draw(&ctx, size, t: tl.date.timeIntervalSinceReferenceDate) }
                }
            } else {
                Image(systemName: "eye.slash").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(0.1)))
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, t: Double) {
        // The area the danmaku may use.
        ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: size.height * s.danmakuArea)), with: .color(.white.opacity(0.05)))
        // Same proportions as the player: 22 pt at 1080 px tall.
        let fontSize = size.height / 1080 * 22 * 3.2 * s.danmakuScale
        let line = fontSize * 1.35
        let rows = max(1, Int(size.height * s.danmakuArea / line))
        let period = size.width + 90
        let base = (size.width + 60) / (8 / max(s.danmakuSpeed, 0.25))   // like the player: 8 s across at 1×
        ctx.opacity = s.danmakuOpacity
        ctx.addFilter(.shadow(color: .black.opacity(0.8), radius: 1))
        for r in 0..<rows {
            let v = base * (1 + 0.12 * Double(r % 3))
            for j in 0..<2 {
                let (text, color) = Self.samples[(r * 2 + j) % Self.samples.count]
                let phase = Double(j) * period / 2 + Double(r) * 37
                let x = size.width - (t * v + phase).truncatingRemainder(dividingBy: period)
                let label = ctx.resolve(Text(text).font(.system(size: fontSize, weight: .bold)).foregroundColor(Color(hex: color)))
                ctx.draw(label, at: CGPoint(x: x, y: line * (Double(r) + 0.5)), anchor: .leading)
            }
        }
    }
}

private struct AccountSection: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    @ObservedObject private var feed = AppFeedAuth.shared
    @ObservedObject private var feedIntel = FeedIntelligenceStore.shared
    @State private var authorizing = false
    var body: some View {
        SettingsGroup(section: .account) {
            HStack(spacing: 14) {
                if app.account.loggedIn {
                    Avatar(url: app.account.face, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.account.name ?? "").font(.system(size: 16, weight: .bold))
                        Text(verbatim: "UID \(app.account.mid ?? 0) · LV\(app.account.level)\(app.account.vipLabel.map { " · \($0)" } ?? "")")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.text2)
                    }
                    Spacer()
                    PillButton(title: L("退出登录")) { Task { await app.logout() } }
                        .help(L("登录信息保存在 ~/Library/Application Support/BiliMac/cookies.json（仅本人可读），退出登录会删除其中的 SESSDATA。"))
                } else {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 34)).foregroundStyle(Theme.text3)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("未登录")).font(.system(size: 16, weight: .bold))
                        FlowLayout(spacing: 5) {
                            Tag(icon: "lock.fill", text: L("个性推荐"), tint: Theme.text3)
                            Tag(icon: "lock.fill", text: "1080P+", tint: Theme.text3)
                            Tag(icon: "lock.fill", text: L("历史与收藏"), tint: Theme.text3)
                        }
                    }
                    Spacer()
                    PillButton(title: Platform.isPhone ? L("登录") : L("扫码登录"), icon: Platform.isPhone ? "person.crop.circle" : "qrcode", filled: true) { app.showLogin = true }
                }
            }
            .padding(.vertical, 14)
            .rowDivider()
            ToggleRow(icon: "iphone", title: L("首页使用手机端推荐"),
                      help: L("跟着你最近的观看实时变化。需要用手机扫码授权一次；出错时自动改用网页推荐。非官方用法，有被风控的可能。"),
                      isOn: $s.appFeed) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(feedStatus).font(.system(size: 12)).foregroundStyle(feed.lastError == nil ? Theme.text2 : Theme.pink)
                            .tip(feed.lastError)
                    }
                    if Platform.isPhone, let err = feed.lastError, !err.isEmpty {
                        Text(err).font(.system(size: 11.5)).foregroundStyle(Theme.pink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if feed.authorized || s.appFeed {
                HStack(spacing: 8) {
                    Spacer()
                    if feed.authorized {
                        PillButton(title: L("取消授权")) { feed.clear(); reloadHome() }
                    }
                    PillButton(title: feed.authorized ? L("重新授权") : L("扫码授权"), icon: "qrcode", filled: !feed.authorized) { authorizing = true }
                }
                .padding(.vertical, 10)
                .rowDivider()
            }
            ToggleRow(icon: "sparkles.rectangle.stack",
                      title: L("推荐流智能去重与降噪"),
                      help: L("自动过滤已看完、短看即退及多次划过未点的视频，并在首页右键或长按提供「不感兴趣」反馈"),
                      isOn: $s.smartFeedFilter) {
                Detail(text: feedIntel.summaryText)
            }
            .onChange(of: s.smartFeedFilter) { _, _ in reloadHome() }
            HStack(spacing: 8) {
                Spacer()
                PillButton(title: L("重置过滤记录")) {
                    feedIntel.resetFilters()
                    app.notify(L("已重置推荐过滤记录"))
                    reloadHome()
                }
            }
            .padding(.vertical, 10)
            .rowDivider()
        }
        .sheet(isPresented: $authorizing) {
            LoginView(kind: .appFeed) { ok in
                authorizing = false
                if ok { reloadHome() }
            }
            #if os(iOS)
            .preferredColorScheme(s.appearance.colorScheme)
            .tint(Theme.pink)
            #endif
        }
    }

    private var statusColor: Color {
        if !feed.authorized { return Theme.text3 }
        if feed.lastError != nil { return Theme.pink }
        return s.appFeed ? Color(hex: 0x4CC38A) : Theme.text3
    }

    private var feedStatus: String {
        if !feed.authorized { return L("未授权") }
        if feed.lastError != nil { return L("已改用网页推荐") }
        return L("已授权")
    }

    private func reloadHome() { Task { await app.list(for: "home").reload() } }
}

private struct KeysSection: View {
    private let keys: [(String, String)] = [
        (L("空格"), L("播放 / 暂停")), ("← →", L("后退 / 前进 15 秒")), ("J L", L("后退 / 前进 10 秒")),
        ("↑ ↓", L("上一个 / 下一个 · 音量")), ("0 – 9", L("跳到 0% – 90% 的位置")), ("< >", L("减速 / 加速")),
        ("T", L("应用内全屏")), ("F", L("屏幕全屏")), ("Esc", L("逐级退出全屏")),
        ("D", L("弹幕")), ("I", L("统计信息")), ("M", L("静音")),
        ("⏎", L("发弹幕")), ("⌘R", L("刷新列表")), ("⌘,", L("打开设置")),
    ]
    var body: some View {
        SettingsGroup(section: .keys) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible())], alignment: .leading, spacing: 0) {
                ForEach(keys, id: \.0) { k, v in
                    HStack(spacing: 10) {
                        Text(k).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                            .frame(minWidth: 28)
                            .padding(.horizontal, 7).frame(height: 24)
                            .background(Theme.chip, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(alignment: .bottom) { RoundedRectangle(cornerRadius: 5).fill(Theme.text.opacity(0.12)).frame(height: 2) }
                        Text(v).font(.system(size: 13)).foregroundStyle(Theme.text2).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7)
                }
            }
            .padding(.vertical, 8)
        }
    }
}

/// 「4K › 1080P 高码率 › …」: the fallback order, with what this account can't play struck through.
private struct QualityChain: View {
    let order: [Int]
    let vip: Bool
    let loggedIn: Bool

    private func usable(_ qn: Int) -> Bool {
        if qn > 80 { return vip }          // 1080P+ / 1080P60 / 4K / HDR / 杜比视界 are 大会员
        if qn > 32 { return loggedIn }     // 720P and 1080P need login
        return true
    }

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(Array(order.enumerated()), id: \.element) { i, qn in
                HStack(spacing: 5) {
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text3) }
                    HStack(spacing: 3) {
                        if !usable(qn) { Image(systemName: "lock.fill").font(.system(size: 8)) }
                        Text(qualityNames[qn] ?? "\(qn)").strikethrough(!usable(qn), color: Theme.text3)
                    }
                    .font(.system(size: 11.5, weight: i == 0 ? .bold : .medium))
                    .foregroundStyle(i == 0 ? Theme.onPrimary : (usable(qn) ? Theme.text : Theme.text3))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(i == 0 ? Theme.pink : Theme.chip, in: Capsule())
                    .tip(usable(qn) ? nil : (qn > 80 ? L("需要大会员") : L("需要登录")))
                }
            }
        }
        .help(L("每个视频按这个顺序取第一个可用的画质"))
    }
}

/// Version, build time and commit, so it's clear whether the installed app is the latest build.
private struct VersionFooter: View {
    private static let info = Bundle.main.infoDictionary ?? [:]

    private var version: String {
        let v = Self.info["CFBundleShortVersionString"] as? String ?? "?"
        let b = Self.info["CFBundleVersion"] as? String
        return "BiliMac \(v)" + (b.map { " (\($0))" } ?? "")
    }

    private var build: String? {
        guard let s = Self.info["BiliMacBuildDate"] as? String, let d = ISO8601DateFormatter().date(from: s) else { return nil }
        let when = d.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        guard let c = Self.info["BiliMacCommit"] as? String, !c.isEmpty else { return Lf("构建于 %@", when) }
        if c.hasSuffix("+") { return Lf("构建于 %@ · %@（含未提交的修改）", when, String(c.dropLast())) }
        return Lf("构建于 %@ · %@", when, c)
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(version).font(.system(size: 13, weight: .bold))
            if let build { Text(build).font(.system(size: 12)) }
        }
        .foregroundStyle(Theme.text3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}
