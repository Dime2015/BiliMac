#if os(iOS)
import SwiftUI
import VideoToolbox

// MARK: - Native iOS Grouped Settings for iPhone

/// Clean, native iOS NavigationStack Settings with grouped rounded sections and native iOS controls
/// (Toggle, Slider, Picker) styled in BiliMac's `Theme.panel` / `Theme.raised` palette.
struct PhoneSettingsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    @State private var path: [SettingsPageKind] = []

    enum SettingsPageKind: String, Hashable, CaseIterable, Identifiable {
        case general, account, routeQuality, soundPlayback, danmakuDisplay, externalDisplay
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // Account hero banner
                Section {
                    NavigationLink(value: SettingsPageKind.account) {
                        HStack(spacing: 12) {
                            if app.account.loggedIn {
                                Avatar(url: app.account.face, size: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.account.name ?? "")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(app.account.isVip ? Theme.pink : Theme.text)
                                    Text("UID \(app.account.mid ?? 0) · LV\(app.account.level)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.text2)
                                }
                            } else {
                                Image(systemName: "person.crop.circle.badge.questionmark")
                                    .font(.system(size: 34))
                                    .foregroundStyle(Theme.text2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("未登录")).font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.text)
                                    Text(L("登录以同步推荐、历史和大会员画质")).font(.system(size: 12)).foregroundStyle(Theme.text2)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Theme.raised)
                }

                Section {
                    navRow(.general, icon: "gearshape.fill", color: Color(hex: 0x8E8E93), title: L("通用与外观"), subtitle: "\(s.appearance.label) · \(s.phoneFeedLayout.label)")
                    navRow(.routeQuality, icon: "tv.fill", color: Theme.pink, title: L("画质与视频线路"), subtitle: "\(s.qualityPreset.label) · \(s.cdnNode.short)")
                    navRow(.soundPlayback, icon: "speaker.wave.2.fill", color: Color(hex: 0x4CC38A), title: L("声音与播放"), subtitle: s.audioPref.label)
                    navRow(.danmakuDisplay, icon: "text.bubble.fill", color: Theme.blue, title: L("弹幕与播放界面"), subtitle: s.danmakuOn ? L("弹幕已开启") : L("弹幕已关闭"))
                }

                Section(L("高级")) {
                    navRow(.externalDisplay, icon: "tv.and.mediabox", color: Color(hex: 0x8B7CFF), title: L("外接显示器（高级）"), subtitle: L("USB-C 独立视频流与音频路由"))
                }

                Section {
                    versionFooter
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle(L("设置"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Haptics.impact(.light)
                        app.canBack ? app.goBack() : app.go(.home)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 14, weight: .bold))
                            Text(L("返回"))
                        }
                        .foregroundStyle(Theme.pink)
                    }
                }
            }
            .navigationDestination(for: SettingsPageKind.self) { kind in
                switch kind {
                case .general: PhoneGeneralSettingsSubpage()
                case .account: PhoneAccountSettingsSubpage()
                case .routeQuality: PhoneRouteQualitySettingsSubpage()
                case .soundPlayback: PhoneSoundPlaybackSettingsSubpage()
                case .danmakuDisplay: PhoneDanmakuDisplaySettingsSubpage()
                case .externalDisplay: PhoneExternalDisplaySettingsSubpage()
                }
            }
        }
        .tint(Theme.pink)
        .onAppear {
            handleInitialFocus()
        }
    }

    private func handleInitialFocus() {
        guard let focus = app.settingsFocus else { return }
        app.settingsFocus = nil
        switch focus {
        case "通用": path = [.general]
        case "账号": path = [.account]
        case "线路", "画质": path = [.routeQuality]
        case "声音", "播放": path = [.soundPlayback]
        case "弹幕", "界面": path = [.danmakuDisplay]
        case "外接显示器与后台", "外接显示器": path = [.externalDisplay]
        default: break
        }
    }

    private func navRow(_ kind: SettingsPageKind, icon: String, color: Color, title: String, subtitle: String) -> some View {
        NavigationLink(value: kind) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(Theme.raised)
    }

    private var versionFooter: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let ver = info["CFBundleShortVersionString"] as? String ?? "1.3.0"
        let build = info["CFBundleVersion"] as? String ?? ""
        return VStack(spacing: 3) {
            Text("BiliMac \(ver)\(build.isEmpty ? "" : " (\(build))")")
                .font(.system(size: 13, weight: .semibold))
            Text("iPhone Native UI · Built for iPhone")
                .font(.system(size: 11.5))
        }
        .foregroundStyle(Theme.text3)
        .padding(.vertical, 8)
    }
}

// MARK: - 1. General & Appearance

private struct PhoneGeneralSettingsSubpage: View {
    @ObservedObject private var s = AppSettings.shared
    @State private var cacheBytes = ImageCache.shared.diskUsageBytes

    var body: some View {
        List {
            Section(L("外观与布局")) {
                Picker(L("外观模式"), selection: Binding(
                    get: { s.appearance },
                    set: { v in AppearanceTransition.crossfade { s.appearance = v } }
                )) {
                    ForEach(AppAppearance.allCases) { a in
                        Text(a.label).tag(a)
                    }
                }
                .listRowBackground(Theme.raised)

                Picker(L("首页视频布局"), selection: $s.phoneFeedLayout) {
                    ForEach(PhoneFeedLayout.allCases) { l in
                        Text(l.label).tag(l)
                    }
                }
                .listRowBackground(Theme.raised)
            }

            Section(L("语言与存储")) {
                Button {
                    AppLanguage.relaunch()
                } label: {
                    HStack {
                        Text(L("语言")).foregroundStyle(Theme.text)
                        Spacer()
                        Text(L("前往系统设置")).font(.system(size: 13.5)).foregroundStyle(Theme.text2)
                        Image(systemName: "arrow.up.forward").font(.system(size: 11)).foregroundStyle(Theme.text3)
                    }
                }
                .listRowBackground(Theme.raised)

                HStack {
                    Text(L("下载位置")).foregroundStyle(Theme.text)
                    Spacer()
                    Text(Lf("文件 › 我的 %@ › BiliMac", Platform.deviceDisplayName))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text2)
                        .multilineTextAlignment(.trailing)
                }
                .listRowBackground(Theme.raised)

                Button {
                    ImageCache.shared.clearAllCaches()
                    cacheBytes = ImageCache.shared.diskUsageBytes
                    AppModel.shared.notify(L("已清理图片缓存"))
                } label: {
                    HStack {
                        Text(L("清理图片缓存")).foregroundStyle(Theme.pink)
                        Spacer()
                        Text(formatBytes(cacheBytes)).font(.system(size: 13)).foregroundStyle(Theme.text2)
                    }
                }
                .listRowBackground(Theme.raised)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("通用与外观"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { cacheBytes = ImageCache.shared.diskUsageBytes }
    }
}

// MARK: - 2. Account & Feed

private struct PhoneAccountSettingsSubpage: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    @ObservedObject private var feed = AppFeedAuth.shared
    @ObservedObject private var feedIntel = FeedIntelligenceStore.shared
    @State private var authorizing = false

    var body: some View {
        List {
            Section(L("哔哩哔哩账号")) {
                if app.account.loggedIn {
                    HStack(spacing: 12) {
                        Avatar(url: app.account.face, size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.account.name ?? "").font(.system(size: 16, weight: .bold))
                            Text("UID \(app.account.mid ?? 0) · LV\(app.account.level)\(app.account.vipLabel.map { " · \($0)" } ?? "")")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                        }
                    }
                    .listRowBackground(Theme.raised)

                    Button(role: .destructive) {
                        Task { await app.logout() }
                    } label: {
                        Text(L("退出登录"))
                    }
                    .listRowBackground(Theme.raised)
                } else {
                    Button {
                        app.showLogin = true
                    } label: {
                        Label(L("登录哔哩哔哩账号"), systemImage: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.pink)
                    }
                    .listRowBackground(Theme.raised)
                }
            }

            Section {
                Toggle(L("首页使用手机端推荐"), isOn: $s.appFeed)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)

                if feed.authorized || s.appFeed {
                    Button {
                        authorizing = true
                    } label: {
                        Text(feed.authorized ? L("重新授权手机端推荐") : L("扫码授权手机端推荐"))
                            .foregroundStyle(Theme.pink)
                    }
                    .listRowBackground(Theme.raised)

                    if feed.authorized {
                        Button(role: .destructive) {
                            feed.clear()
                            Task { await app.list(for: "home").reload() }
                        } label: {
                            Text(L("取消手机端推荐授权"))
                        }
                        .listRowBackground(Theme.raised)
                    }
                }
            } header: {
                Text(L("推荐源"))
            } footer: {
                Text(feed.lastError ?? (feed.authorized ? L("已授权：首页推荐与官方客户端实时同步") : L("未授权时使用网页端推荐流")))
            }

            Section {
                Toggle(L("推荐流智能去重与降噪"), isOn: $s.smartFeedFilter)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)
                    .onChange(of: s.smartFeedFilter) { _, _ in
                        Task { await app.list(for: "home").reload() }
                    }

                Button {
                    feedIntel.resetFilters()
                    app.notify(L("已重置推荐过滤记录"))
                    Task { await app.list(for: "home").reload() }
                } label: {
                    Text(L("重置过滤记录")).foregroundStyle(Theme.pink)
                }
                .listRowBackground(Theme.raised)
            } header: {
                Text(L("智能过滤"))
            } footer: {
                Text(feedIntel.summaryText)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("账号与推荐"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $authorizing) {
            LoginView(kind: .appFeed) { ok in
                authorizing = false
                if ok { Task { await app.list(for: "home").reload() } }
            }
            .phoneSheetStyle()
        }
    }
}

// MARK: - 3. Route & Quality

private struct PhoneRouteQualitySettingsSubpage: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var s = AppSettings.shared
    @StateObject private var test = SpeedTest()

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("视频 CDN 线路")).font(.system(size: 14.5, weight: .semibold))
                            Text(test.error ?? currentHost)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(test.error != nil ? Theme.pink : Theme.text2)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button {
                            Task { await test.run() }
                        } label: {
                            Label(L("测速"), systemImage: "speedometer")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Theme.pink, in: Capsule())
                        }
                        .buttonStyle(.pressable)
                        .disabled(test.running != nil)
                        .opacity(test.running != nil ? 0.5 : 1)
                    }

                    // 5 equal-width CDN nodes — NEVER clips on iPhone
                    HStack(spacing: 4) {
                        ForEach(CDNNode.allCases) { node in
                            let selected = s.cdnNode == node
                            Button {
                                Haptics.selection()
                                s.cdnNode = node
                                app.nowPlaying?.reloadStream()
                            } label: {
                                VStack(spacing: 2) {
                                    Text(node.short).font(.system(size: 12.5, weight: .bold))
                                    Group {
                                        if node == .auto { Text(LinePicker.shared.recentBest.map(LinePicker.short) ?? "—") }
                                        else if test.running == node { ProgressView().controlSize(.mini).frame(height: 12) }
                                        else if let v = test.results[node] { Text(String(format: "%.1fM", v)) }
                                        else if test.failed.contains(node) { Image(systemName: "xmark") }
                                        else { Text("—") }
                                    }
                                    .font(.system(size: 10, design: .monospaced))
                                    .opacity(0.82)
                                }
                                .foregroundStyle(selected ? Theme.onPrimary : Theme.text2)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(selected ? Theme.pink : Theme.text.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Theme.raised)
            } header: {
                Text(L("线路"))
            }

            Section(L("画质与解码")) {
                Picker(L("画质策略"), selection: $s.qualityPreset) {
                    ForEach(QualityPreset.allCases) { q in Text(q.label).tag(q) }
                }
                .listRowBackground(Theme.raised)

                if s.qualityPreset == .max {
                    Toggle(L("HDR / 杜比视界优先"), isOn: $s.preferHDR)
                        .tint(Theme.pink)
                        .listRowBackground(Theme.raised)
                }

                Picker(L("HDR 亮度"), selection: $s.hdrBrightness) {
                    ForEach(HDRBrightness.allCases) { b in Text(b.label).tag(b) }
                }
                .listRowBackground(Theme.raised)

                Toggle(L("杜比视界：按官方方式播放"), isOn: $s.dolbyVisionOfficial)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)

                Toggle(L("卡顿时自动降档，恢复后升回"), isOn: $s.autoDowngrade)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)

                Picker(L("视频编码"), selection: $s.codec) {
                    ForEach(CodecPref.allCases) { c in Text(c.label).tag(c) }
                }
                .listRowBackground(Theme.raised)

                Toggle(L("画质增强（超分辨率）"), isOn: $s.superResolution)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)
            }

            Section(L("移动网络与流量")) {
                Picker(L("移动网络画质上限"), selection: $s.cellularQualityCap) {
                    ForEach(CellularQualityCap.allCases) { c in Text(c.label).tag(c) }
                }
                .listRowBackground(Theme.raised)

                Toggle(L("仅 Wi-Fi 下离线缓存"), isOn: $s.wifiOnlyDownload)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("画质与视频线路"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var currentHost: String {
        if let h = app.nowPlaying?.stream?.stats.lastHost ?? app.nowPlaying?.stream?.video.urls.first?.host {
            return h.replacingOccurrences(of: ".bilivideo.com", with: "")
        }
        if s.cdnNode == .auto, let h = LinePicker.shared.recentBest {
            return h.replacingOccurrences(of: ".bilivideo.com", with: "")
        }
        return (s.cdnNode.host ?? L("接口默认节点")).replacingOccurrences(of: ".bilivideo.com", with: "")
    }
}

// MARK: - 4. Sound & Playback

private struct PhoneSoundPlaybackSettingsSubpage: View {
    @ObservedObject private var s = AppSettings.shared

    var body: some View {
        List {
            Section {
                Picker(L("首选音质"), selection: $s.audioPref) {
                    ForEach(AudioPref.allCases) { a in Text(a.label).tag(a) }
                }
                .listRowBackground(Theme.raised)

                Toggle(L("响度均衡"), isOn: $s.audioLoudness)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)

                Toggle(L("人声增强"), isOn: $s.audioVoice)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)
            } header: {
                Text(L("声音"))
            } footer: {
                Text(L("开启音效后起播可能慢 1–2 秒；无损和杜比音轨保持原声"))
            }

            Section(L("播放行为")) {
                Toggle(L("播放时不休眠"), isOn: $s.keepAwake).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("从上次观看的位置继续播放"), isOn: $s.resumePlayback).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("同步观看历史到哔哩哔哩账号"), isOn: $s.reportHistory).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("精选：播完自动下一个"), isOn: $s.featuredAutoNext).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("视频页：播完自动播放相关推荐"), isOn: $s.detailAutoNext).tint(Theme.pink).listRowBackground(Theme.raised)
            }

            Section(L("后台与画中画")) {
                Toggle(L("后台音频播放"), isOn: $s.backgroundAudio).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("切后台自动画中画"), isOn: $s.autoPiP).tint(Theme.pink).listRowBackground(Theme.raised)
                    .onChange(of: s.autoPiP) { _, _ in PiPManager.shared.updateAutoPiP() }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("声音与播放"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 5. Danmaku & Player Display

private struct PhoneDanmakuDisplaySettingsSubpage: View {
    @ObservedObject private var s = AppSettings.shared

    var body: some View {
        List {
            Section {
                DanmakuPreview()
                    .frame(height: 124)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    .listRowBackground(Theme.raised)

                Toggle(L("显示弹幕"), isOn: $s.danmakuOn)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)

                nativeSliderRow(title: L("不透明度"), value: $s.danmakuOpacity, range: 0.2...1.0, label: "\(Int(s.danmakuOpacity * 100))%")
                    .disabled(!s.danmakuOn)
                nativeSliderRow(title: L("字号"), value: $s.danmakuScale, range: 0.6...1.6, label: "\(Int(s.danmakuScale * 100))%")
                    .disabled(!s.danmakuOn)
                nativeSliderRow(title: L("速度"), value: $s.danmakuSpeed, range: 0.5...2.0, label: String(format: "%.1fx", s.danmakuSpeed))
                    .disabled(!s.danmakuOn)

                Picker(L("显示区域"), selection: $s.danmakuArea) {
                    Text("1/4").tag(0.25)
                    Text(L("半屏")).tag(0.5)
                    Text("3/4").tag(0.75)
                    Text(L("全屏")).tag(1.0)
                }
                .disabled(!s.danmakuOn)
                .listRowBackground(Theme.raised)

                Toggle(L("防挡人物"), isOn: $s.danmakuAvoidPeople).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("互动弹幕"), isOn: $s.showInteractive).tint(Theme.pink).listRowBackground(Theme.raised)
            } header: {
                Text(L("弹幕样式"))
            }

            Section(L("屏蔽设定")) {
                DanmakuFilterEditor(compact: true)
                    .padding(.vertical, 6)
                    .listRowBackground(Theme.raised)
            }

            Section(L("播放界面")) {
                Picker(L("全屏上方信息条"), selection: $s.infoOverlay) {
                    ForEach(InfoOverlayMode.allCases) { m in Text(m.label).tag(m) }
                }
                .listRowBackground(Theme.raised)

                Picker(L("进度条热度曲线"), selection: $s.heatMode) {
                    ForEach(HeatMode.allCases) { m in Text(m.label).tag(m) }
                }
                .listRowBackground(Theme.raised)

                Toggle(L("统计信息浮层"), isOn: $s.showStats).tint(Theme.pink).listRowBackground(Theme.raised)
                Toggle(L("精选：显示标题与 UP 主"), isOn: $s.showFeaturedInfo).tint(Theme.pink).listRowBackground(Theme.raised)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("弹幕与播放界面"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func nativeSliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 14.5))
                Spacer()
                Text(label).font(Theme.mono).foregroundStyle(Theme.text2)
            }
            Slider(value: value, in: range)
                .tint(Theme.pink)
        }
        .padding(.vertical, 2)
        .listRowBackground(Theme.raised)
    }
}

// MARK: - 6. External Display (Advanced)

private struct PhoneExternalDisplaySettingsSubpage: View {
    @ObservedObject private var s = AppSettings.shared
    @ObservedObject private var ext = ExternalDisplayManager.shared

    var body: some View {
        List {
            Section {
                Toggle(L("外接显示器独立视频流"), isOn: $s.externalDisplayNativeStream)
                    .tint(Theme.pink)
                    .listRowBackground(Theme.raised)
                    .onChange(of: s.externalDisplayNativeStream) { _, on in
                        ExternalDisplayManager.shared.send(.nativeStreamSettingChanged(on))
                    }
                if ext.isAnyExternalDisplayConnected || ext.isExternalDirectActive {
                    HStack {
                        Text(L("已连接显示器"))
                        Spacer()
                        Text(ext.externalScreenResolution.isEmpty ? "-" : ext.externalScreenResolution)
                            .font(Theme.mono)
                            .foregroundStyle(Theme.text2)
                    }
                    .listRowBackground(Theme.raised)
                }
            } header: {
                Text(L("USB-C 外接显示"))
            } footer: {
                Text(L("连接 USB-C 外接显示器时自动输出独立原生视频流，锁屏仍可继续播放（外接时自动停用弹幕与画质增强）"))
            }

            Section {
                HStack {
                    Text(L("当前音频输出")).foregroundStyle(Theme.text)
                    Spacer()
                    let outName = AudioSessionManager.shared.currentOutputName
                    Text(outName.isEmpty ? L("本机扬声器") : outName)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text2)
                }
                .listRowBackground(Theme.raised)

                HStack {
                    Text(L("已配置外接音频规则")).foregroundStyle(Theme.text)
                    Spacer()
                    Text(s.displayAudioProfiles.isEmpty ? L("未配置") : Lf("%@ 条规则", "\(s.displayAudioProfiles.count)"))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text2)
                }
                .listRowBackground(Theme.raised)
            } header: {
                Text(L("外接音频路由"))
            } footer: {
                Text(L("连接特定外接显示器时，可通过系统快捷指令自动将音频切换至指定 AirPlay 音箱"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.panel.ignoresSafeArea())
        .navigationTitle(L("外接显示器（高级）"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
