#if os(iOS)
import SwiftUI

/// Shown over the local video surface when native external-display direct output is active.
struct ExternalPlaybackOverlay: View {
    let qualityText: String
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared

    var body: some View {
        ZStack {
            VStack(spacing: 10) {
                Image(systemName: "tv.and.mediabox")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                    .allowsHitTesting(false)
                Text(L("正在外接显示器独立播放"))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                Text(L("副屏全屏独立视频流输出中"))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .allowsHitTesting(false)
                let badge = [extDisplay.externalScreenResolution, qualityText]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !badge.isEmpty {
                    Text(badge)
                        .font(Theme.mono)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: Capsule())
                        .allowsHitTesting(false)
                }
                HStack(spacing: 8) {
                    Button {
                        extDisplay.send(.userRequestedCinemaRemote)
                    } label: {
                        Label(L("打开遥控台"), systemImage: "dial.medium.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Theme.pink, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    Button {
                        extDisplay.send(.userRequestedCinemaRemote)
                        extDisplay.send(.userToggledScreenDim(true))
                    } label: {
                        Label(L("息屏防误触"), systemImage: "moon.stars.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    if extDisplay.isExternalDirectActive {
                        Button {
                            extDisplay.send(.userSwitchedToLocalScreen)
                        } label: {
                            Text(L("切回本机画面"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
    }
}

/// Pure black zero-brightness guard overlay used during screen-off anti-accidental-touch mode.
struct ExternalBlackScreenDimOverlay: View {
    let onWake: () -> Void
    @State private var hintOpacity: Double = 0.32
    @State private var fadeTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                Spacer()
                Text(L("外接播放中 · 双击唤醒屏幕"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(hintOpacity))
                    .padding(.bottom, 28)
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onWake()
        }
        .onTapGesture(count: 1) {
            scheduleHintFade(initialOpacity: 0.28, delay: 2.0)
        }
        .onAppear {
            scheduleHintFade(initialOpacity: 0.32, delay: 2.5)
        }
        .onDisappear {
            fadeTask?.cancel()
            fadeTask = nil
        }
    }

    private func scheduleHintFade(initialOpacity: Double, delay: Double) {
        fadeTask?.cancel()
        hintOpacity = initialOpacity
        fadeTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) {
                hintOpacity = 0
            }
        }
    }
}

/// Netflix-style full-screen large-control remote shown on the iPad while outputting pure video externally.
/// Supports smooth container-level top pull-down to dismiss into browsing while playback continues uninterrupted.
struct ExternalCinemaRemoteView: View {
    @ObservedObject private var app = AppModel.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @ObservedObject private var drag = DetailDragCoordinator.cinemaRemote

    var body: some View {
        let artworkURL: URL? = app.nowPlaying != nil
            ? (app.nowCard?.cover ?? app.nowDetail?.cover)
            : (app.activeLive?.info?.cover ?? app.activeLive?.info?.face)

        GeometryReader { g in
            let landscape = g.size.width > g.size.height
            let compact = g.size.width < 820
            let dragActive = drag.isDragging || drag.isDismissing || drag.dragOffset > 0.5
            let p = drag.progress(for: g.size.height)

            ZStack {
                Color.black.ignoresSafeArea()
                if let artworkURL {
                    BlurredRemoteBackdrop(url: artworkURL, radius: 22)
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                        .opacity(0.40)
                        .ignoresSafeArea()
                }
                LinearGradient(
                    colors: [Color.black.opacity(0.45), Color.black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    TopPullGrabberBar(dragOffset: drag.dragOffset, isDarkSurface: true)
                    topBar(compact: compact)
                    if compact {
                        externalStatusPill
                            .padding(.top, 10)
                    }
                    Spacer(minLength: 10)
                    if let vod = app.nowPlaying {
                        CinemaVODRemoteBody(controller: vod, artworkURL: artworkURL, landscape: landscape, availableHeight: g.size.height)
                    } else if let live = app.activeLive {
                        CinemaLiveRemoteBody(live: live, artworkURL: artworkURL, landscape: landscape, availableHeight: g.size.height)
                    }
                    Spacer(minLength: 12)
                }
                .padding(.horizontal, landscape ? 36 : 24)
                .padding(.bottom, landscape ? 18 : 22)
                .padding(.top, 6)
            }
            .overlay(alignment: .top) {
                TopPullHintPill(text: L("松手浏览其他视频"), isVisible: drag.isDragging, crossed: drag.crossedDetent)
            }
            .clipShape(RoundedRectangle(cornerRadius: dragActive ? max(14, p * 26) : 0, style: .continuous))
            .scaleEffect(drag.isDismissing ? 0.90 : (1 - p * 0.06), anchor: .bottom)
            .offset(y: drag.dragOffset)
            .opacity(drag.isDismissing ? 0 : Double(1 - p * 0.25))
            .shadow(color: .black.opacity(dragActive ? 0.45 : 0), radius: 28, y: 12)
            .background {
                TopPullGestureInstaller(
                    contextKind: .cinemaRemote,
                    enabled: !extDisplay.isZeroBrightnessDimActive && !drag.isDismissing,
                    onDrag: { dy in drag.updateDrag(dy) },
                    onEnd: { dy, vy in
                        if TopPullArbitration.shouldCommit(dy: Double(dy), vy: Double(vy)) {
                            commitDismiss(height: g.size.height)
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                drag.reset()
                            }
                        }
                    }
                )
            }
        }
        .onAppear { drag.reset() }
        .onDisappear { drag.reset() }
        .environment(\.colorScheme, .dark)
    }

    private func commitDismiss(height: CGFloat) {
        guard !drag.isDismissing else { return }
        Haptics.impact(.soft)
        drag.isDragging = false
        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
            drag.isDismissing = true
            drag.dragOffset = max(height * 0.45, 320)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            extDisplay.send(.userDismissedCinemaRemote)
            drag.reset()
        }
    }

    private var externalStatusPill: some View {
        let badge = [extDisplay.externalScreenResolution, app.nowPlaying?.badge ?? app.activeLive?.qualityLabel ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return HStack(spacing: 8) {
            Circle()
                .fill(Color(hex: 0x4CC38A))
                .frame(width: 8, height: 8)
            Text(L("外接直出 · 支持合盖"))
                .font(.system(size: 13, weight: .bold))
            if !badge.isEmpty {
                Text(badge)
                    .font(Theme.mono)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(.white.opacity(0.10), in: Capsule())
    }

    private func topBar(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                extDisplay.send(.userDismissedCinemaRemote)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                    Text(L("浏览其他视频")).font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.pressable)

            Spacer(minLength: 6)

            if !compact {
                externalStatusPill
                Spacer(minLength: 6)
            }

            Button {
                extDisplay.send(.userToggledScreenDim(true))
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "moon.stars.fill").font(.system(size: 12.5))
                    Text(compact ? L("息屏") : L("息屏防误触")).font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 40)
                .background(.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.pressable)

            if extDisplay.isExternalDirectActive {
                Button {
                    extDisplay.send(.userSwitchedToLocalScreen)
                } label: {
                    Text(L("切回本机"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(Theme.pink, in: Capsule())
                }
                .buttonStyle(.pressable)
            }
        }
    }
}

private struct CinemaVODRemoteBody: View {
    @ObservedObject private var app = AppModel.shared
    @ObservedObject var controller: PlayerController
    @ObservedObject var clock: PlaybackClock
    @ObservedObject private var settings = AppSettings.shared
    let artworkURL: URL?
    let landscape: Bool
    let availableHeight: CGFloat
    @State private var scrubFraction: Double?

    init(controller: PlayerController, artworkURL: URL?, landscape: Bool, availableHeight: CGFloat) {
        self.controller = controller
        self.clock = controller.clock
        self.artworkURL = artworkURL
        self.landscape = landscape
        self.availableHeight = availableHeight
    }

    var body: some View {
        if landscape {
            ScrollView(.vertical, showsIndicators: false) {
                HStack(alignment: .center, spacing: Platform.isPhone ? 20 : 36) {
                    posterAndMeta(maxCoverWidth: Platform.isPhone ? 240 : 360)
                        .frame(maxWidth: Platform.isPhone ? 260 : 380)
                    VStack(spacing: Platform.isPhone ? 12 : 18) {
                        scrubberView
                        transportControls
                        volumeBar
                        CinemaAudioRouteBar()
                        bottomPills
                    }
                    .frame(maxWidth: 560)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            let compactHeight = availableHeight < 820
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: compactHeight ? 14 : 22) {
                    posterAndMeta(maxCoverWidth: Platform.isPhone ? 240 : (compactHeight ? 280 : 400))
                        .frame(maxWidth: 560)
                    scrubberView
                        .frame(maxWidth: 600)
                    transportControls
                    volumeBar
                    CinemaAudioRouteBar()
                    bottomPills
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func posterAndMeta(maxCoverWidth: CGFloat) -> some View {
        let title = (app.nowCard?.title.isEmpty == false ? app.nowCard?.title : nil)
            ?? app.nowDetail?.title ?? controller.bvid
        let owner = (app.nowCard?.owner.isEmpty == false ? app.nowCard?.owner : nil)
            ?? app.nowDetail?.ownerName ?? ""

        return VStack(spacing: 16) {
            if let artworkURL {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(RemoteImage(url: thumbnail(artworkURL, width: 640), contentMode: .fill))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)))
                    .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
                    .frame(maxWidth: maxCoverWidth)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: landscape ? 18 : 21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(landscape ? 3 : 2)
                    .multilineTextAlignment(.center)
                if !owner.isEmpty {
                    Text(owner)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
        }
    }

    private var transportControls: some View {
        let smallSize: CGFloat = Platform.isPhone ? 40 : (landscape ? 48 : 46)
        let seekSize: CGFloat = Platform.isPhone ? 52 : (landscape ? 64 : 60)
        let playSize: CGFloat = Platform.isPhone ? 70 : (landscape ? 84 : 80)
        return HStack(spacing: Platform.isPhone ? 12 : (landscape ? 22 : 16)) {
            Button {
                Haptics.impact(.light)
                app.playPrevious()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: smallSize, height: smallSize)
                    .background(.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.pressable)

            Button { controller.seek(by: -15) } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: seekSize, height: seekSize)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.pressable)

            Button { controller.togglePlay() } label: {
                Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: playSize, height: playSize)
                    .background(Theme.pink, in: Circle())
                    .shadow(color: Theme.pink.opacity(0.45), radius: 18, y: 6)
            }
            .buttonStyle(.pressable)

            Button { controller.seek(by: 15) } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: seekSize, height: seekSize)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.pressable)

            Button {
                Haptics.impact(.light)
                app.playNext()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: smallSize, height: smallSize)
                    .background(.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.pressable)
        }
    }

    private var volumeBar: some View {
        AdaptiveCinemaVolumeBar(
            isMuted: controller.player.isMuted,
            softwareVolume: Double(controller.player.volume),
            onToggleMute: { controller.toggleMute() },
            onSetSoftwareVolume: { controller.setVolume($0) },
            onHardwareVolumeActive: {
                if !controller.player.isMuted && controller.player.volume < 0.99 {
                    controller.setVolume(1.0)
                }
            }
        )
    }

    private var bottomPills: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach([2.0, 1.5, 1.25, 1.0, 0.75, 0.5], id: \.self) { r in
                    Button {
                        controller.rate = Float(r)
                    } label: {
                        let label = r == 1 ? L("正常") : String(format: "%gx", r)
                        if abs(Double(controller.rate) - r) < 0.01 {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                remotePill(icon: "gauge.with.dots.needle.67percent",
                           text: controller.rate == 1 ? L("倍速") : String(format: "%gx", controller.rate),
                           active: controller.rate != 1)
            }

            if let opts = controller.info?.options, !opts.isEmpty {
                Menu {
                    ForEach(opts) { o in
                        Button {
                            controller.setQuality(o.qn)
                        } label: {
                            if controller.video?.id == o.qn {
                                Label(o.label, systemImage: "checkmark")
                            } else {
                                Text(o.label)
                            }
                        }
                        .disabled(!o.available)
                    }
                } label: {
                    remotePill(icon: "4k.tv",
                               text: controller.video.map { shortQuality($0.id) } ?? L("画质"),
                               active: true)
                }
            }

            if let d = app.nowDetail, d.bvid == controller.bvid, d.pages.count > 1 {
                let curIdx = d.pages.firstIndex(where: { $0.cid == controller.cid }) ?? 0
                Menu {
                    ForEach(d.pages) { page in
                        Button {
                            controller.load(bvid: d.bvid, cid: page.cid, aid: d.aid, resume: false)
                        } label: {
                            let label = "P\(page.page) \(page.part)"
                            if page.cid == controller.cid {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    remotePill(icon: "list.number",
                               text: "P\(curIdx + 1)/\(d.pages.count)",
                               active: true)
                }
            }
        }
    }

    private var scrubberView: some View {
        let dur = max(clock.duration, 1)
        let frac = scrubFraction ?? min(max(clock.time / dur, 0), 1)
        let bufFrac = min(max(clock.buffered / dur, 0), 1)
        let displayTime = frac * dur
        let dragging = scrubFraction != nil
        let showHeat = settings.heatMode != .off && !controller.heat.isEmpty
        return VStack(spacing: 8) {
            GeometryReader { g in
                let w = max(g.size.width, 1)
                let knobSize: CGFloat = dragging ? 26 : 22
                let thumbW: CGFloat = 144
                ZStack(alignment: .leading) {
                    if showHeat {
                        ZStack(alignment: .leading) {
                            HeatShape(values: controller.heat).fill(.white.opacity(0.18))
                            HeatShape(values: controller.heat).fill(Theme.pink.opacity(0.45))
                                .frame(width: w, height: 22)
                                .frame(width: w * frac, alignment: .leading)
                                .clipped()
                        }
                        .frame(width: w, height: 22)
                        .offset(y: -16)
                        .allowsHitTesting(false)
                    }
                    Capsule().fill(.white.opacity(0.20)).frame(height: dragging ? 9 : 8)
                    Capsule().fill(.white.opacity(0.28)).frame(width: w * bufFrac, height: dragging ? 9 : 8)
                    Capsule().fill(Theme.pink).frame(width: w * frac, height: dragging ? 9 : 8)
                    Circle().fill(.white)
                        .frame(width: knobSize, height: knobSize)
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                        .offset(x: min(max(w * frac - knobSize / 2, 0), max(0, w - knobSize)))
                    if dragging && clock.duration > 0 {
                        let shot = controller.previewImage(at: displayTime)
                        let cardW: CGFloat = shot == nil ? 64 : thumbW
                        VStack(spacing: 4) {
                            if let shot {
                                Image(platformImage: shot).resizable().aspectRatio(16 / 9, contentMode: .fill)
                                    .frame(width: thumbW, height: 81)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                                    .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
                            }
                            Text(formatTime(displayTime))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .fixedSize()
                        .frame(width: cardW, height: 0, alignment: .bottom)
                        .position(x: min(max(w * frac, cardW / 2), max(cardW / 2, w - cardW / 2)), y: -6)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if scrubFraction == nil { controller.loadShotsIfNeeded() }
                            scrubFraction = min(max(v.location.x / w, 0), 1)
                        }
                        .onEnded { v in
                            let f = min(max(v.location.x / w, 0), 1)
                            controller.seek(to: f * dur)
                            scrubFraction = nil
                        }
                )
            }
            .frame(height: 36)
            .padding(.top, showHeat ? 18 : 0)
            HStack {
                Text(formatTime(displayTime))
                Spacer()
                Text("-\(formatTime(max(0, dur - displayTime))) / \(formatTime(dur))")
            }
            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.7))
        }
        .topPullExcluded()
    }

    private func remotePill(icon: String, text: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(active ? Theme.pink : .white)
        .padding(.horizontal, 13)
        .frame(height: 40)
        .background(active ? Theme.pink.opacity(0.18) : .white.opacity(0.11), in: Capsule())
        .overlay(Capsule().strokeBorder(active ? Theme.pink.opacity(0.5) : .clear, lineWidth: 1))
    }
}

private struct CinemaLiveRemoteBody: View {
    @ObservedObject var live: LiveController
    let artworkURL: URL?
    let landscape: Bool
    let availableHeight: CGFloat

    var body: some View {
        if landscape {
            HStack(alignment: .center, spacing: 36) {
                posterAndMeta(maxCoverWidth: 360)
                    .frame(maxWidth: 380)
                VStack(spacing: 20) {
                    playButton
                    volumeBar
                    CinemaAudioRouteBar()
                    livePills
                }
                .frame(maxWidth: 500)
            }
            .frame(maxWidth: .infinity)
        } else {
            let compactHeight = availableHeight < 820
            VStack(spacing: compactHeight ? 14 : 22) {
                posterAndMeta(maxCoverWidth: compactHeight ? 280 : 400)
                    .frame(maxWidth: 560)
                playButton
                volumeBar
                CinemaAudioRouteBar()
                livePills
            }
        }
    }

    private func posterAndMeta(maxCoverWidth: CGFloat) -> some View {
        VStack(spacing: 16) {
            if let artworkURL {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(RemoteImage(url: thumbnail(artworkURL, width: 640), contentMode: .fill))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        Text(L("直播中"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Theme.pink, in: Capsule())
                            .padding(10)
                    }
                    .frame(maxWidth: maxCoverWidth)
            }

            VStack(spacing: 6) {
                Text(live.info?.title ?? L("直播间"))
                    .font(.system(size: landscape ? 18 : 21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(landscape ? 3 : 2)
                    .multilineTextAlignment(.center)
                if let uname = live.info?.uname, !uname.isEmpty {
                    Text(uname).font(.system(size: 14)).foregroundStyle(.white.opacity(0.68))
                }
            }
        }
    }

    private var playButton: some View {
        Button { live.togglePlay() } label: {
            Image(systemName: live.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 88, height: 88)
                .background(Theme.pink, in: Circle())
                .shadow(color: Theme.pink.opacity(0.45), radius: 18, y: 6)
        }
        .buttonStyle(.pressable)
    }

    private var volumeBar: some View {
        AdaptiveCinemaVolumeBar(
            isMuted: live.player.isMuted,
            softwareVolume: Double(live.player.volume),
            onToggleMute: { live.toggleMute() },
            onSetSoftwareVolume: { live.setVolume($0) },
            onHardwareVolumeActive: {
                if !live.player.isMuted && live.player.volume < 0.99 {
                    live.setVolume(1.0)
                }
            }
        )
    }

    private var livePills: some View {
        HStack(spacing: 12) {
            if let s = live.stream, s.qualities.count > 1 {
                Menu {
                    ForEach(s.qualities) { q in
                        Button { live.setQuality(q.qn) } label: {
                            if q.qn == s.qn { Label(q.name, systemImage: "checkmark") } else { Text(q.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "4k.tv")
                        Text(live.qualityLabel.isEmpty ? L("画质") : live.qualityLabel)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                    .padding(.horizontal, 14).frame(height: 40)
                    .background(Theme.pink.opacity(0.18), in: Capsule())
                }
            }
        }
    }
}
#endif
