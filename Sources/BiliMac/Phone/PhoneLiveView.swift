#if os(iOS)
import SwiftUI

// MARK: - Phone Live Home Page

struct PhoneLiveHomeView: View {
    @ObservedObject private var model = LiveHomeModel.shared
    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        PhoneTintedCanvas(tint: Theme.tint(hex: 0x4A2A3D, light: 0xF6DCE6), tintHeight: 240) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("直播"))
                        .font(.system(size: 24, weight: .black))
                        .foregroundStyle(Theme.text)
                        .padding(.top, 4)

                    LiveNowStrip()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            PhoneFilterChip(title: L("推荐"), selected: model.area == 0) {
                                model.area = 0
                            }
                            ForEach(model.areas) { area in
                                PhoneFilterChip(title: area.name, selected: model.area == area.id) {
                                    model.area = area.id
                                }
                            }
                        }
                        .padding(.trailing, 18)
                    }
                    .phoneRightFadeMask(width: 24)

                    if model.area != 0 {
                        HStack(spacing: 6) {
                            PhoneFilterChip(title: L("人气最高"), selected: model.sort == "online") { model.sort = "online" }
                            PhoneFilterChip(title: L("最新开播"), selected: model.sort == "live_time") { model.sort = "live_time" }
                        }
                    }

                    if model.rooms.isEmpty && model.loading {
                        LazyVGrid(columns: cols, spacing: 14) {
                            ForEach(0..<6, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Theme.raised)
                                    .frame(height: 152)
                            }
                        }
                    } else if model.rooms.isEmpty, let err = model.error {
                        VStack(spacing: 10) {
                            Text(err).font(.system(size: 13)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                            PillButton(title: L("重试"), filled: true) { Task { await model.reload() } }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        LazyVGrid(columns: cols, spacing: 14) {
                            ForEach(Array(model.rooms.enumerated()), id: \.element.id) { idx, room in
                                PhoneLiveRoomCardView(room: room)
                                    .onAppear {
                                        if idx >= model.rooms.count - 4, !model.loading, model.more {
                                            Task { await model.loadMore() }
                                        }
                                    }
                            }
                        }
                        if model.loading {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
                        }
                    }
                }
                .padding(.horizontal, PhoneMetrics.pagePadH)
                .padding(.bottom, 24)
            }
            .refreshable { await model.reload() }
        }
        .task { await model.start() }
    }
}

/// Crisp 2-column live card with uniform 2-line title height.
struct PhoneLiveRoomCardView: View {
    let room: LiveRoomCard

    var body: some View {
        Button {
            Haptics.impact(.light)
            AppModel.shared.go(.live(room.roomId))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(RemoteImage(url: thumbnail(room.cover, width: 480)))
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 30)
                    }
                    .overlay(alignment: .topLeading) {
                        if !room.area.isEmpty {
                            Text(room.area)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.pink).frame(width: 5, height: 5)
                            Text(formatCount(room.online))
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.leading, 6)
                        .padding(.bottom, 5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PhoneMetrics.cardRadius, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(room.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)

                    HStack(spacing: 5) {
                        if let face = room.face {
                            Avatar(url: face, size: 15)
                        }
                        Text(room.uname)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.meta)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressableCard)
    }
}

// MARK: - Phone Live Room Page

struct PhoneLiveRoomView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var live: LiveController
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared

    @State private var tab: RoomTab = .chat
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var fullScreen = false
    @State private var draft = ""
    @State private var sending = false
    @State private var showQualitySheet = false

    private enum RoomTab: String, CaseIterable {
        case chat = "弹幕聊天"
        case info = "主播信息"
        case more = "更多直播"
    }

    init(roomId: Int) {
        _live = StateObject(wrappedValue: LiveController(roomId: roomId))
    }

    var body: some View {
        VStack(spacing: 0) {
            // 16:9 Live Player
            livePlayerSurface(fullscreen: false, safeInsets: .init())
                .aspectRatio(16 / 9, contentMode: .fit)

            // Streamer Header + Tabs + Content
            PhoneTintedCanvas(tint: Theme.tint(hex: 0x4A2A3D, light: 0xF6DCE6), tintHeight: 160) {
                VStack(spacing: 0) {
                    if let info = live.info {
                        streamerHeader(info)
                    }

                    HStack(spacing: 6) {
                        ForEach(RoomTab.allCases, id: \.self) { t in
                            PhoneFilterChip(title: L(t.rawValue), selected: tab == t) {
                                withAnimation(Motion.snappy) { tab = t }
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, PhoneMetrics.pagePadH)
                    .padding(.bottom, 8)

                    Divider().overlay(Theme.line.opacity(0.18))

                    switch tab {
                    case .chat:
                        chatTabBody
                    case .info:
                        ScrollView {
                            if let info = live.info {
                                roomInfoBody(info)
                            }
                        }
                    case .more:
                        ScrollView {
                            let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                            if !live.moreRooms.isEmpty {
                                LazyVGrid(columns: cols, spacing: 14) {
                                    ForEach(live.moreRooms) { r in
                                        PhoneLiveRoomCardView(room: r)
                                    }
                                }
                                .padding(PhoneMetrics.pagePadH)
                            } else {
                                Text(L("暂无推荐直播"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.text3)
                                    .frame(maxWidth: .infinity)
                                    .padding(40)
                            }
                        }
                    }
                }
            }
        }
        .task {
            app.nowPlaying?.pause()
            await live.start()
            scheduleHide()
        }
        .onDisappear {
            live.stop()
            if fullScreen {
                fullScreen = false
                PhoneOrientationManager.shared.setLandscapeFullscreen(false)
            }
        }
        .onChange(of: fullScreen) { _, on in
            PhoneOrientationManager.shared.setLandscapeFullscreen(on)
        }
        .fullScreenCover(isPresented: $fullScreen) {
            GeometryReader { geo in
                ZStack {
                    Color.black.ignoresSafeArea()
                    livePlayerSurface(fullscreen: true, safeInsets: geo.safeAreaInsets)
                }
                .ignoresSafeArea()
            }
            .statusBarHidden(true)
            .environment(\.colorScheme, .dark)
        }
        .sheet(isPresented: $showQualitySheet) {
            NavigationStack {
                List {
                    ForEach(live.stream?.qualities ?? []) { q in
                        let selected = live.stream?.qn == q.qn
                        Button {
                            live.setQuality(q.qn)
                            showQualitySheet = false
                        } label: {
                            HStack {
                                Text(q.name)
                                    .font(.system(size: 15, weight: selected ? .bold : .regular))
                                    .foregroundStyle(selected ? Theme.pink : Theme.text)
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.pink)
                                }
                            }
                        }
                        .listRowBackground(Theme.raised)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.panel.ignoresSafeArea())
                .navigationTitle(L("直播画质"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("完成")) { showQualitySheet = false }
                    }
                }
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            .phoneSheetStyle(forceDark: true)
        }
    }

    private func livePlayerSurface(fullscreen: Bool, safeInsets: EdgeInsets) -> some View {
        let externalActive = live.isExternalPlaybackActive || extDisplay.isExternalDirectActive
        let leadPad = fullscreen ? max(safeInsets.leading, 20) : 8
        let trailPad = fullscreen ? max(safeInsets.trailing, 20) : 8
        let topPad = fullscreen ? max(safeInsets.top, 12) : 6
        let botPad = fullscreen ? max(safeInsets.bottom, 14) : 6

        return ZStack {
            Color.black
            VideoLayer(player: live.player, enablesPiP: true)
            if settings.danmakuOn && !externalActive && !extDisplay.shouldSuppressLocalFXAndDanmaku {
                LiveDanmakuCanvas(layer: live.danmakuLayer)
            }
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { fullScreen.toggle() }
                .onTapGesture(count: 1) { toggleControls() }

            if externalActive {
                Color.black
                ExternalPlaybackOverlay(qualityText: live.qualityLabel)
            }

            if let err = live.error {
                VStack(spacing: 10) {
                    Text(err).font(.system(size: 13.5)).foregroundStyle(.white)
                    PillButton(title: L("重试"), filled: true, tint: .white) {
                        Task { await live.start() }
                    }
                }
            }

            // Scrims + Controls
            if showControls {
                VStack {
                    LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: topPad + 48)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: botPad + 54)
                }
                .allowsHitTesting(false)

                HStack(spacing: 8) {
                    Button {
                        Haptics.impact(.light)
                        if fullscreen { fullScreen = false } else { app.goBack() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .buttonStyle(.pressable)

                    if fullscreen, let info = live.info {
                        Text(info.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.leading, leadPad)
                .padding(.trailing, trailPad)
                .padding(.top, topPad)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                HStack(spacing: 6) {
                    Button {
                        Haptics.impact(.light)
                        live.togglePlay()
                        scheduleHide()
                    } label: {
                        Image(systemName: live.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)

                    HStack(spacing: 4) {
                        Circle().fill(Theme.pink).frame(width: 6, height: 6)
                        Text("LIVE").font(.system(size: 11, weight: .black))
                    }
                    .foregroundStyle(.white)

                    Spacer()

                    if !live.qualityLabel.isEmpty {
                        Button {
                            showQualitySheet = true
                        } label: {
                            Text(live.qualityLabel)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(Theme.pink)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(.black.opacity(0.45), in: Capsule())
                                .frame(minHeight: 42)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }

                    Button {
                        Haptics.selection()
                        settings.danmakuOn.toggle()
                    } label: {
                        Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(settings.danmakuOn ? Theme.pink : .white.opacity(0.85))
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)

                    Button {
                        Haptics.impact(.light)
                        fullScreen.toggle()
                    } label: {
                        Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
                .padding(.leading, leadPad)
                .padding(.trailing, trailPad)
                .padding(.bottom, botPad)
                .background {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { scheduleHide() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func streamerHeader(_ info: LiveRoomInfo) -> some View {
        HStack(spacing: 10) {
            Button {
                if info.uid > 0 { app.go(.space(info.uid)) }
            } label: {
                HStack(spacing: 10) {
                    Avatar(url: info.face, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(info.uname).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text2).lineLimit(1)
                            if !live.watched.isEmpty {
                                Text("· \(live.watched)").font(.system(size: 11.5)).foregroundStyle(Theme.meta).lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            Button {
                Haptics.impact(.light)
                live.toggleFollow()
            } label: {
                let on = live.following == true
                Text(on ? L("已关注") : L("+ 关注"))
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(on ? Theme.text2 : .white)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(on ? Theme.text.opacity(0.08) : Theme.pink, in: Capsule())
            }
            .buttonStyle(.pressable)
            .fixedSize()
        }
        .padding(.horizontal, PhoneMetrics.pagePadH)
        .padding(.vertical, 10)
    }

    private var chatTabBody: some View {
        VStack(spacing: 0) {
            PhoneLiveChatList(store: live.chatStore)
            Divider().overlay(Theme.line.opacity(0.18))
            HStack(spacing: 8) {
                TextField(L("发送弹幕…"), text: $draft)
                    .font(.system(size: 14))
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Theme.raised, in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendChat() }

                Button { sendChat() } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(draft.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.text3 : Theme.pink, in: Circle())
                }
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || sending)
            }
            .padding(.horizontal, PhoneMetrics.pagePadH)
            .padding(.vertical, 8)
            .background(Theme.panel)
        }
    }

    private func roomInfoBody(_ info: LiveRoomInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !info.area.isEmpty {
                Label(info.area, systemImage: "tag").font(.system(size: 13)).foregroundStyle(Theme.text2)
            }
            if !info.notice.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("主播公告")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text2)
                    Text(info.notice).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
            }
            if !info.about.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("直播间简介")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text2)
                    Text(info.about).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(PhoneMetrics.pagePadH)
    }

    private func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() } else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, live.playing else { return }
            withAnimation(.easeOut(duration: 0.25)) { showControls = false }
        }
    }

    private func sendChat() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        guard app.account.loggedIn else { app.showLogin = true; return }
        sending = true
        let roomId = live.info?.roomId ?? live.roomId
        Task {
            do {
                try await BiliAPI.shared.sendLiveDanmaku(roomId: roomId, text: text)
                draft = ""
            } catch {
                app.notify(error.localizedDescription)
            }
            sending = false
        }
    }
}

private struct PhoneLiveChatList: View {
    @ObservedObject var store: LiveChatStore
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(store.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let medal = item.medal {
                                Text("\(medal.name) \(medal.level)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color(hex: medal.start), in: RoundedRectangle(cornerRadius: 4))
                            }
                            Text("\(item.uname)：")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text2)
                            + Text(item.text)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.text)
                        }
                        .id(item.id)
                    }
                }
                .padding(.horizontal, PhoneMetrics.pagePadH)
                .padding(.vertical, 10)
            }
            .onChange(of: store.items.last?.id) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }
}
#endif
