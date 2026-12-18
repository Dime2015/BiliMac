import AVFoundation
import Combine
import Foundation
#if canImport(BiliMacState)
import BiliMacState
#endif
#if os(iOS)
import UIKit
#endif

/// Fast-changing playback state, split out so only the controls re-render 4×/s.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var buffered: Double = 0
    @Published var playing = false
    @Published var waiting = false
}

struct StatsSnapshot {
    var rows: [(String, String)] = []
    var history: [Double] = []      // download bits/s, one sample per second
}

/// Plays one bilibili video (bvid + cid) through the local DASH→HLS proxy.
@MainActor
final class PlayerController: ObservableObject {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    let player = AVPlayer()
    let clock = PlaybackClock()
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isPlaying = false
    @Published private(set) var info: PlayInfo?
    @Published private(set) var video: DashTrack?
    @Published private(set) var audio: DashTrack?
    @Published private(set) var danmaku: [Danmaku] = []
    /// Danmaku-density curve for the progress bar (0…1 per bin); empty when there's too little danmaku.
    @Published private(set) var heat: [Double] = []
    /// 互动弹幕: the creator's polls and ratings, by time.
    @Published private(set) var interactions: [InteractiveDm] = []
    /// People in the picture, for 防挡弹幕.
    let masker = PersonMasker()
    let audioFX = AudioFX()
    @Published private(set) var isExternalPlaybackActive = false

    /// 画质增强: what the super-resolution layer is doing right now (stats panel), nil when idle.
    /// Intentionally non-@Published so 1Hz telemetry updates never invalidate the whole player hierarchy.
    var superResStatus: String?
    /// Size of the current video track, for deciding whether upscaling helps.
    var pictureSourceSize: CGSize { video.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }
    /// True when the active video track has vertical (portrait) dimensions (e.g. 9:16, 3:4).
    var isPortraitVideo: Bool {
        guard let v = video, v.width > 0, v.height > 0 else { return false }
        return Double(v.height) > Double(v.width) * 1.05
    }
    /// HDR / Dolby Vision tracks keep the system's own HDR pipeline.
    var isHDR: Bool { video.map { $0.id == 125 || $0.id == 126 } ?? false }

    /// 音效处理: plays the audio in `audioFollower` (with the tap) instead of inside the HLS item.
    let audioFollower = AudioFollower()

    /// How 音效处理 starts for a new stream.
    private enum FXStart { case off, ready, later(HLSStream.Track) }

    /// When 响度均衡 or 人声增强 is on, the audio plays in `audioFollower`, which needs the whole audio file.
    /// If the previous stream already had it (a quality change), the follower is set up now; otherwise the
    /// video starts with its own sound and the file is fetched in the background (`loadAudioFXLater`).
    /// Fetching it first held a 4K video back by 10 s or more (one throttled connection for the whole file).
    private func prepareAudioFX(stream s: HLSStream, previous: HLSStream?, at time: Double) async -> FXStart {
        #if os(iOS)
        let suppressFX = isExternalPlaybackActive || ExternalDisplayManager.shared.shouldSuppressLocalFXAndDanmaku
        #else
        let suppressFX = false
        #endif
        guard !suppressFX, settings.audioLoudness || settings.audioVoice, !Env.noAudio, let track = s.audio else {
            audioFollower.stop()
            return .off
        }
        // Hi-Res 无损 / 杜比全景声 play untouched: too big to fetch whole quickly, and the point is the original sound.
        guard audioKind == .standard else {
            log("audio fx: skipped for \(track.dash.codecName) track")
            audioFollower.stop()
            return .off
        }
        // Keep memory sane: skip files over ~120 MB (very long videos).
        let duration = info?.duration ?? 0
        guard Double(track.dash.bandwidth) / 8 * max(duration, 60) < 120_000_000 else {
            log("audio fx: audio too large, playing normally")
            audioFollower.stop()
            return .off
        }
        guard let prev = previous, prev.audio?.dash == track.dash, let data = prev.audioData else {
            audioFollower.stop()
            return .later(track)
        }
        do {
            s.audioData = data
            s.videoOnly = false
            configureFX()
            try await audioFollower.prepare(data: data, fx: audioFX, at: time)
            return .ready
        } catch {
            log("audio fx unavailable, playing normally: \(error)")
            s.videoOnly = false
            audioFollower.stop()
            return .off
        }
    }

    private func configureFX() {
        audioFX.loudnessOn = settings.audioLoudness
        audioFX.voiceOn = settings.audioVoice
        audioFX.staticGainDB = info?.loudnessGainDB.map(Float.init)
    }

    private var fxTask: Task<Void, Never>?
    private var audioToggleTask: Task<Void, Never>?

    /// Fetches the audio once the video is playing (or reuses cached audio), then hands the sound over
    /// to the follower: it starts in step with the video, and the stream's own audio is switched off.
    private func loadAudioFXLater(stream s: HLSStream, track: HLSStream.Track) {
        fxTask?.cancel()
        let (b, c, ep) = (bvid, cid, episode?.id)
        let node = settings.cdnNode
        fxTask = Task { [weak self] in
            let cached = s.audioData
            if cached == nil {
                // Let the picture start first: the audio file would compete with the first video segments.
                while !Task.isCancelled {
                    guard let self, self.stream === s else { return }
                    if self.everReady && (self.isPlaying || self.player.rate != 0) { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            } else {
                while !Task.isCancelled {
                    guard let self, self.stream === s else { return }
                    if self.everReady || self.isPlaying || self.player.rate != 0 { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            let started = Date()
            do {
                let data: Data
                if let cached {
                    data = cached
                } else {
                    data = try await Self.fetchWholeTrack(track.dash, node: node, bvid: b, cid: c, episode: ep)
                }
                guard let self, !Task.isCancelled, self.stream === s, let item = self.player.currentItem else { return }
                #if os(iOS)
                guard !self.isExternalPlaybackActive, !ExternalDisplayManager.shared.shouldSuppressLocalFXAndDanmaku else {
                    self.audioFollower.stop()
                    return
                }
                #endif
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .audible), group.allowsEmptySelection else {
                    throw APIError(description: "the stream's audio can't be switched off")
                }
                if s.audioData == nil { s.audioData = data }
                self.configureFX()
                try await self.audioFollower.prepare(data: data, fx: self.audioFX, at: self.player.currentTime().seconds)
                guard !Task.isCancelled, self.stream === s, self.player.currentItem === item else { self.audioFollower.stop(); return }
                self.audioFollower.follow(self.player)
                // Switch the stream's sound off once the follower is actually playing (it starts a moment ahead,
                // in step), so the change-over has neither a gap nor a double.
                if self.player.rate != 0 {
                    for _ in 0..<15 where self.audioFollower.player.rate == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                    if self.audioFollower.player.rate == 0 {
                        self.audioFollower.kickOnPlay()
                        for _ in 0..<5 where self.audioFollower.player.rate == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                    }
                    guard !Task.isCancelled, self.stream === s, self.player.currentItem === item else { self.audioFollower.stop(); return }
                    guard self.audioFollower.player.rate != 0 else {
                        log("\(b) audio fx: follower did not start; keeping original stream audio")
                        self.audioFollower.stop()
                        return
                    }
                }
                guard !Task.isCancelled, self.stream === s, self.player.currentItem === item else { self.audioFollower.stop(); return }
                item.select(nil, in: group)
                s.videoOnly = false
                self.objectWillChange.send()   // the 音效 badges
                log(String(format: "%@ audio fx: on after %.1f s in the background (%@%@)", b, Date().timeIntervalSince(started),
                           formatBytes(data.count), cached != nil ? ", cached" : ""))
            } catch {
                guard !Task.isCancelled else { return }
                log("audio fx unavailable, playing normally: \(error)")
                self?.audioFollower.stop()
            }
        }
    }

    /// The whole file of a track, in parallel ranges (one connection is throttled by the CDN).
    nonisolated static func fetchWholeTrack(_ t: DashTrack, node: CDNNode, bvid: String, cid: Int, episode: Int? = nil) async throws -> Data {
        var track = t
        var size = await TrackSizes.shared.size(of: track)
        if size == nil {
            track = try DownloadTask.same(t, in: try await BiliAPI.shared.playInfo(bvid: bvid, cid: cid, episode: episode))
            size = await TrackSizes.shared.size(of: track)
        }
        guard let size else { throw APIError(description: "no size for the audio track") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bilimac-fx-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let fetcher = TrackFetcher(track: track, node: node) {
            try DownloadTask.same(track, in: try await BiliAPI.shared.playInfo(bvid: bvid, cid: cid, episode: episode))
        }
        try await fetcher.fetch(total: size, to: file) { _ in }
        return try Data(contentsOf: file)
    }

    /// Settings changed: update FX parameters immediately and coalesce follower/native HLS audio swaps without reloading the video item.
    private func audioSettingsChanged(loudness: Bool, voice: Bool) {
        audioFX.loudnessOn = loudness
        audioFX.voiceOn = voice
        guard stream != nil else { return }
        audioToggleTask?.cancel()
        audioToggleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self?.applyAudioFXPathLive()
        }
    }

    private func applyAudioFXPathLive() async {
        guard let s = stream, let item = player.currentItem else { return }
        #if os(iOS)
        let suppressFX = isExternalPlaybackActive || ExternalDisplayManager.shared.shouldSuppressLocalFXAndDanmaku
        #else
        let suppressFX = false
        #endif
        let wantFX = !suppressFX
            && (settings.audioLoudness || settings.audioVoice)
            && !Env.noAudio
            && audioKind == .standard
            && s.audio != nil
        if wantFX {
            guard let track = s.audio else { return }
            let duration = info?.duration ?? 0
            guard Double(track.dash.bandwidth) / 8 * max(duration, 60) < 120_000_000 else {
                log("audio fx: audio too large, playing normally")
                return
            }
            configureFX()
            if !audioFollower.active {
                loadAudioFXLater(stream: s, track: track)
            }
        } else {
            fxTask?.cancel()
            fxTask = nil
            let wasFollowerActive = audioFollower.active
            audioFollower.stop()
            if s.videoOnly {
                reloadStream()
                return
            }
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
               let first = group.options.first {
                item.select(first, in: group)
            }
            if wasFollowerActive {
                objectWillChange.send()
            }
        }
    }

    private var suppressRateFeedback = false
    /// True while the user is holding long-press 2× fast-forward (non-@Published to avoid SwiftUI re-renders).
    var isLongPressFastForwarding = false
    /// Immediate effective playback rate (long-press 2× or user `rate`), observed without SwiftUI invalidation.
    let effectiveRateSubject = CurrentValueSubject<Float, Never>(1)
    var effectiveRate: Float { isLongPressFastForwarding ? 2.0 : rate }

    @Published var rate: Float = 1 {
        didSet {
            applyEffectiveRate(updateDefaultRate: true)
            if oldValue != rate, !suppressRateFeedback {
                flash(rate == 1 ? "gauge.with.dots.needle.33percent" : "gauge.with.dots.needle.67percent", String(format: "%gx", rate))
                #if os(iOS)
                syncNowPlaying()
                #endif
            }
        }
    }

    /// Toggles transient 2× fast-forward without mutating `@Published var rate` so SwiftUI skips re-rendering PlayerSurface.
    func setTransientFastForward(_ active: Bool) {
        guard isLongPressFastForwarding != active else { return }
        isLongPressFastForwarding = active
        applyEffectiveRate(updateDefaultRate: false)
    }

    private func applyEffectiveRate(updateDefaultRate: Bool) {
        let target = effectiveRate
        effectiveRateSubject.send(target)
        masker.setFastForward(target > 1.5)
        if updateDefaultRate {
            player.defaultRate = rate
        }
        if player.rate != 0 {
            let bufferedAhead = clock.buffered - clock.time
            if bufferedAhead > 0.8 || player.currentItem?.isPlaybackLikelyToKeepUp == true {
                player.playImmediately(atRate: target)
            } else {
                player.rate = target
            }
            if audioFollower.active {
                audioFollower.setRateImmediate(target)
            }
        }
    }

    func setRate(_ newRate: Float, feedback: Bool = true) {
        let prev = suppressRateFeedback
        suppressRateFeedback = !feedback
        rate = newRate
        suppressRateFeedback = prev
    }

    /// Centre-of-picture feedback (play/pause, seek, volume, speed), YouTube-style.
    struct Flash: Equatable { let id = UUID(); let icon: String; let text: String? }
    @Published private(set) var flash: Flash?
    func flash(_ icon: String, _ text: String? = nil) { flash = Flash(icon: icon, text: text) }

    // MARK: Scrub previews

    @Published private(set) var shots: Videoshot?
    private var shotsRequested = false
    private var shotFrames: [String: PlatformImage] = [:]

    func loadShotsIfNeeded() {
        guard !shotsRequested, !bvid.isEmpty, cid > 0 else { return }
        shotsRequested = true
        let (b, c) = (bvid, cid)
        Task {
            guard let s = try? await BiliAPI.shared.videoshot(bvid: b, cid: c), b == bvid else { return }
            shots = s
            for u in s.images { _ = await ImageCache.shared.load(u) }   // warm the sprite sheets
        }
    }

    /// Thumbnail for `t` seconds, or nil while the sprite sheet is still loading.
    func previewImage(at t: Double) -> PlatformImage? {
        guard let s = shots, let cell = s.cell(at: t) else { return nil }
        let key = "\(cell.url.absoluteString)#\(Int(cell.rect.minX)),\(Int(cell.rect.minY))"
        if let img = shotFrames[key] { return img }
        guard let sheet = ImageCache.shared.cached(cell.url),
              let cg = sheet.platformCGImage else { return nil }
        // Sheets can be served at a different scale than img_x_size × columns suggests.
        let sx = CGFloat(cg.width) / CGFloat(s.width * s.columns), sy = CGFloat(cg.height) / CGFloat(s.height * s.rows)
        let r = CGRect(x: cell.rect.minX * sx, y: cell.rect.minY * sy, width: cell.rect.width * sx, height: cell.rect.height * sy)
        guard let crop = cg.cropping(to: r.integral) else { return nil }
        let img = PlatformImage.fromCGImage(crop)
        if shotFrames.count > 400 { shotFrames.removeAll() }
        shotFrames[key] = img
        return img
    }

    @Published private(set) var bvid = ""
    @Published private(set) var cid = 0
    private(set) var aid: Int?
    /// A 番剧 / 国创 … episode: PGC play URL and 追番 history.
    private(set) var episode: EpisodeRef?
    private(set) var stream: HLSStream?

    /// Playing a 试看 clip instead of the whole video (充电专属, paid, 大会员 episodes).
    struct Preview: Equatable {
        let clip: PreviewClip
        let notice: PlayNotice
        var ended = false
    }
    @Published private(set) var preview: Preview?
    /// Why the video can't be played here, with a way out (open the page in the browser); shown with `.failed`.
    @Published private(set) var notice: PlayNotice?
    /// The proxy's id for the MP4 being played (clips), instead of an HLS stream.
    private var clipID: String?
    /// The quality (qn) of that MP4.
    @Published private(set) var clipQuality: Int?
    var onEnd: (() -> Void)?

    private var loadTask: Task<Void, Never>?
    private var itemObservers: [NSKeyValueObservation] = []
    private var tokens: [NSObjectProtocol] = []
    private var timeObserver: Any?
    private var tcsObserver: NSKeyValueObservation?
    private var reasonObserver: NSKeyValueObservation?
    private var cachedAudibleGroup: AVMediaSelectionGroup?
    private var appLifecycleTokens: [NSObjectProtocol] = []
    private var ticker: Timer?
    private var history: [Double] = []
    private var realPlayed: Double = 0
    private var lastTick: Double?
    private var startTS = Int(Date().timeIntervalSince1970)
    private var sentFirstBeat = false
    private var sentEndedBeat = false
    private var lastBeat = Date.distantPast
    private var loadStarted = Date()
    private(set) var startupTime: Double?

    private let settings = AppSettings.shared

    private var bag = Set<AnyCancellable>()

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        #if os(iOS)
        ExternalDisplayManager.shared.configure(player: player)
        let nc = NotificationCenter.default
        appLifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncNowPlaying() }
        })
        appLifecycleTokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tick(self.player.currentTime().seconds)
            }
        })
        ExternalDisplayManager.shared.$state
            .map(\.isZeroBrightnessDimActive)
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] dimmed in
                guard let self, !dimmed else { return }
                self.tick(self.player.currentTime().seconds)
            }
            .store(in: &bag)
        #endif
        settings.$audioLoudness.combineLatest(settings.$audioVoice).dropFirst().removeDuplicates { $0 == $1 }
            .receive(on: RunLoop.main)
            .sink { [weak self] l, v in self?.audioSettingsChanged(loudness: l, voice: v) }
            .store(in: &bag)
        settings.$audioPref.dropFirst().removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] pref in self?.audioPrefChanged(pref) }
            .store(in: &bag)
        // Dolby Vision played the official way or with its metadata: only matters for HDR tracks.
        settings.$dolbyVisionOfficial.dropFirst().removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in if self?.isHDR == true { self?.reloadStream() } }
            .store(in: &bag)
        player.volume = settings.volume
        if Env.mute { player.isMuted = true }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            onMainThread { self?.tick(t.seconds) }
        }
        reasonObserver = player.observe(\.reasonForWaitingToPlay) { [weak self] p, _ in
            let r = p.reasonForWaitingToPlay?.rawValue
            Task { @MainActor in
                guard let self, let r, self.clock.waiting else { return }
                log(String(format: "%@ waiting reason: %@ (buffer %.1f s)", self.bvid, r, max(0, self.clock.buffered - self.clock.time)))
            }
        }
        tcsObserver = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let st = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                let isPlayingNow = (st == .playing)
                if self.isPlaying != isPlayingNow { self.isPlaying = isPlayingNow }
                self.clock.playing = isPlayingNow
                self.syncTicker(playing: isPlayingNow)
                KeepAwake.shared.set(self, playing: st != .paused)
                if isPlayingNow, !self.startLogged { self.startLogged = true; self.mark("playing") }
                let waiting = st == .waitingToPlayAtSpecifiedRate
                if waiting != self.clock.waiting { self.clock.waiting = waiting; self.waitingChanged(waiting) }
                if st == .paused { self.beat(force: true, event: .pause) }
                #if os(iOS)
                self.syncNowPlaying()
                #endif
            }
        }
    }

    private func syncTicker(playing: Bool) {
        if playing {
            guard ticker == nil else { return }
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                onMainThread {
                    self?.sample()
                    self?.considerStepUp()
                }
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    deinit {
        KeepAwake.shared.set(ObjectIdentifier(self), playing: false)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        ticker?.invalidate()
        appLifecycleTokens.forEach(NotificationCenter.default.removeObserver)
    }

    /// Sends a danmaku at the current time and shows it right away.
    func sendDanmaku(_ text: String, mode: Int, color: UInt32) async throws {
        guard let aid else { throw APIError(description: L("视频信息还没加载完")) }
        let t = max(0, player.currentTime().seconds)
        try await BiliAPI.shared.sendDanmaku(aid: aid, cid: cid, text: text, progressMs: Int(t * 1000), mode: mode, color: color)
        // Slightly ahead so it enters from the edge instead of popping up mid-screen.
        let d = Danmaku(time: t + 0.1, mode: mode, size: 25, color: color, text: text, mine: true)
        let i = danmaku.firstIndex { $0.time > d.time } ?? danmaku.count
        danmaku.insert(d, at: i)
    }

    /// Keeps an answered poll / rating so it shows the result if it comes round again.
    func answer(_ item: InteractiveDm) {
        if let i = interactions.firstIndex(where: { $0.id == item.id }) { interactions[i] = item }
    }

    // MARK: Loading

    /// startAt: open at this position (seconds) instead of the start / the account's resume point.
    func load(bvid: String, cid: Int, aid: Int?, episode: EpisodeRef? = nil, autoplay: Bool = true, resume: Bool = true,
              startAt: Double? = nil) {
        teardownItem()
        self.bvid = bvid
        self.cid = cid
        self.aid = aid
        self.episode = episode
        preview = nil
        notice = nil
        clipQuality = nil
        info = nil
        shots = nil
        shotsRequested = false
        shotFrames = [:]
        video = nil
        audio = nil
        danmaku = []
        heat = []
        interactions = []
        history = []
        realPlayed = 0
        sentFirstBeat = false
        sentEndedBeat = false
        startupTime = nil
        manualQuality = false
        everReady = false
        retriedLocalProxy = false
        startLogged = false
        lastRecovery = .distantPast
        stallTimes = []
        lastStall = .distantPast
        lastUpgrade = .distantPast
        upgradeBackoff = 30
        startTS = Int(Date().timeIntervalSince1970)
        loadStarted = Date()
        clock.time = 0
        clock.duration = 0
        clock.buffered = 0
        seekingGeneration += 1
        pendingSeekTarget = nil
        pendingSeekUntil = .distantPast
        phase = .loading
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            async let dm: [Danmaku] = (try? await Danmaku.load(cid: cid)) ?? []
            async let cmds: [InteractiveDm] = (try? await BiliAPI.shared.interactiveDanmaku(aid: aid, cid: cid)) ?? []
            do {
                let info = try await BiliAPI.shared.playInfo(bvid: bvid, cid: cid, episode: episode?.id)
                guard !Task.isCancelled else { return }
                self.mark("play url")
                self.info = info
                let v = info.pickVideo(order: self.settings.qualityOrder, codec: self.settings.codec)
                var start: Double = startAt ?? 0
                if startAt == nil, resume, self.settings.resumePlayback, !Env.demo, let t = info.lastPlayTime,
                   info.lastPlayCid == nil || info.lastPlayCid == cid, t > 5, info.duration == 0 || t < info.duration - 10 {
                    start = t
                }
                var play = autoplay
                if let t = Env.startAt { start = t; play = false }
                try await self.attach(video: v, audio: info.pickAudio(self.settings.audioPref), at: start, play: play)
            } catch PlayBlock.clip(let clip, let notice) {
                guard !Task.isCancelled else { return }
                self.mark("play url")
                log("\(bvid) \(notice == nil ? "single mp4" : "preview clip") \(Int(clip.length))s of \(Int(clip.fullDuration))s qn \(clip.quality)")
                await self.attachClip(clip, notice: notice, play: autoplay && Env.startAt == nil)
            } catch PlayBlock.unavailable(let n) {
                guard !Task.isCancelled else { return }
                self.notice = n
                self.phase = .failed(n.message)
                log("\(bvid) can't play here: \(n.message)")
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
                log("\(bvid) load error: \(error)")
            }
            let list = await dm
            if !Task.isCancelled {
                self.danmaku = list
                let duration = self.info?.duration ?? 0
                self.heat = Danmaku.heat(list, duration: duration > 0 ? duration : self.clock.duration)
            }
            let interactive = await cmds
            if !Task.isCancelled {
                self.interactions = interactive
                if !interactive.isEmpty { log("\(bvid) interactive danmaku: \(interactive.map { "\($0.isVote ? "vote" : "grade")@\(Int($0.time))s" }.joined(separator: " "))") }
            }
        }
    }

    private func attach(video v: DashTrack, audio a: DashTrack?, at time: Double, play: Bool) async throws {
        let sid = "\(bvid)-\(cid)-\(v.id)-\(Int(Date().timeIntervalSince1970 * 1000) % 10_000_000)"
        let s = try await HLSProxy.shared.prepare(id: sid, video: v, audio: a, node: settings.cdnNode)
        guard !Task.isCancelled else { return }
        mark("segment index")
        let (b, c, ep) = (bvid, cid, episode?.id)
        s.refresher = { [weak self] in
            let info = try await BiliAPI.shared.playInfo(bvid: b, cid: c, episode: ep)
            let fresh = try Self.sameTracks(in: info, video: v, audio: a)
            await self?.urlsRefreshed(info, fresh, stream: sid)
            return fresh
        }
        if let how = Env.testExpired { s.spoilURLsForTesting(how); log("test: \(how) spoiled, expires \(s.expiry.map { "\($0)" } ?? "?")") }
        if Env.noAudio { s.videoOnly = true }
        var proxyPort = await HLSProxy.shared.ensureListening(verify: true)
        if proxyPort == 0 {
            proxyPort = await HLSProxy.shared.ensureListening(verify: true, forceRestart: true)
        }
        guard !Task.isCancelled else { return }
        guard proxyPort != 0 else { throw URLError(.cannotConnectToHost) }
        let url = HLSProxy.shared.register(s)
        let old = stream
        stream = s
        video = v
        audio = a
        fxTask?.cancel()
        let fx = await prepareAudioFX(stream: s, previous: old, at: time)
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 30
        masker.attach(item, isHDR: isHDR)
        masker.setFastForward(effectiveRate > 1.5)
        itemObservers = [item.observe(\.status) { [weak self] it, _ in
            let st = it.status, err = it.error
            Task { @MainActor in
                guard let self else { return }
                switch st {
                case .readyToPlay:
                    self.mark("ready to play")
                    self.everReady = true
                    if self.startupTime == nil { self.startupTime = Date().timeIntervalSince(self.loadStarted) }
                    self.phase = .ready
                    #if os(iOS)
                    self.syncNowPlaying()
                    #endif
                    if self.audioKind != .standard, !self.audioFollower.active {
                        // Confirms the lossless / Dolby track is really being decoded, not silently dropped.
                        let audible = it.tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled }
                        log("\(self.bvid) \(self.audio?.codecName ?? "") audio track \(audible ? "playing" : "missing")")
                    }
                case .failed:
                    log("\(self.bvid) item failed: \(String(describing: err))")
                    if Self.isLocalProxyConnectionError(err), !self.retriedLocalProxy, self.player.currentItem === it {
                        self.retriedLocalProxy = true
                        self.phase = .loading
                        log("\(self.bvid) local proxy error (\(err?.localizedDescription ?? "")); restarting HLSProxy and retrying")
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            _ = await HLSProxy.shared.ensureListening(verify: true, forceRestart: true)
                            if self.video != nil {
                                self.reloadStream()
                            } else {
                                self.retry()
                            }
                        }
                    } else if self.everReady, self.player.currentItem === it, Date().timeIntervalSince(self.lastRecovery) > 30 {
                        // Mid-video (often after a sleep, with the network still coming back): load it again where it was.
                        self.recover()
                    } else {
                        self.phase = .failed(err?.localizedDescription ?? L("播放失败"))
                    }
                default: break
                }
            }
        }]
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = [NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            onMainThread {
                self?.beat(force: true, event: .ended)
                self?.onEnd?()
            }
        }]
        attachedAt = Date()
        cachedAudibleGroup = nil
        player.replaceCurrentItem(with: item)
        watchStart(item)
        Task { @MainActor [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            guard let self, self.player.currentItem === item else { return }
            self.cachedAudibleGroup = group
        }
        if case .ready = fx, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible), group.allowsEmptySelection {
            item.select(nil, in: group)
        }
        if time > 0 { await player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        switch fx {
        case .ready: audioFollower.follow(player)
        case .later(let track): loadAudioFXLater(stream: s, track: track)
        case .off: break
        }
        if play {
            #if os(iOS)
            AudioSessionManager.shared.configureAndActivate()
            #endif
            player.playImmediately(atRate: effectiveRate)
            if audioFollower.active {
                audioFollower.kickOnPlay()
                audioFollower.setRateImmediate(effectiveRate)
            }
        }
        if let old { HLSProxy.shared.unregister(old.id) }
        log(String(format: "%@ p%ld %@ %@ %dx%d %@ cdn=%@", bvid, cid, shortQuality(v.id), v.codecs, v.width, v.height,
                   formatBitrate(Double(v.bandwidth)), s.video.urls.first?.host ?? "?"))
    }

    /// Plays a single MP4 through the proxy: a 试看 clip (with `notice`), or a video that only comes as one file.
    /// It plays from 0:00; the progress bar shows the whole video's length with the part after the clip shut.
    private func attachClip(_ clip: PreviewClip, notice: PlayNotice?, play: Bool) async {
        var proxyPort = await HLSProxy.shared.ensureListening(verify: true)
        if proxyPort == 0 {
            proxyPort = await HLSProxy.shared.ensureListening(verify: true, forceRestart: true)
        }
        guard !Task.isCancelled else { return }
        guard proxyPort != 0 else {
            phase = .failed(URLError(.cannotConnectToHost).localizedDescription)
            return
        }
        let id = "clip-\(bvid)-\(cid)-\(Int(Date().timeIntervalSince1970 * 1000) % 10_000_000)"
        let url = HLSProxy.shared.registerFile(id: id, urls: (clip.urls.map(settings.cdnNode.rewrite) + clip.urls).uniqued())
        if let old = clipID { HLSProxy.shared.unregisterFile(old) }
        clipID = id
        clipQuality = clip.quality
        fxTask?.cancel()
        audioFollower.stop()
        preview = notice.map { Preview(clip: clip, notice: $0) }
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 30
        masker.attach(item, isHDR: false)
        masker.setFastForward(effectiveRate > 1.5)
        itemObservers = [item.observe(\.status) { [weak self] it, _ in
            let st = it.status, err = it.error
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                switch st {
                case .readyToPlay:
                    self.mark("ready to play")
                    self.everReady = true
                    if self.startupTime == nil { self.startupTime = Date().timeIntervalSince(self.loadStarted) }
                    self.phase = .ready
                    #if os(iOS)
                    self.syncNowPlaying()
                    #endif
                case .failed:
                    log("\(self.bvid) clip failed: \(String(describing: err))")
                    if Self.isLocalProxyConnectionError(err), !self.retriedLocalProxy {
                        self.retriedLocalProxy = true
                        self.phase = .loading
                        log("\(self.bvid) clip local proxy error (\(err?.localizedDescription ?? "")); restarting HLSProxy and retrying")
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            _ = await HLSProxy.shared.ensureListening(verify: true, forceRestart: true)
                            self.retry()
                        }
                    } else {
                        self.phase = .failed(err?.localizedDescription ?? L("播放失败"))
                    }
                default: break
                }
            }
        }]
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = [NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            onMainThread {
                guard let self else { return }
                self.beat(force: true, event: self.preview == nil ? .ended : .pause)
                // The 试看 is over: say so and stay here, rather than moving on to the next video.
                if self.preview != nil { self.preview?.ended = true } else { self.onEnd?() }
            }
        }]
        attachedAt = Date()
        cachedAudibleGroup = nil
        player.replaceCurrentItem(with: item)
        watchStart(item)
        Task { @MainActor [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            guard let self, self.player.currentItem === item else { return }
            self.cachedAudibleGroup = group
        }
        if play {
            #if os(iOS)
            AudioSessionManager.shared.configureAndActivate()
            #endif
            player.playImmediately(atRate: effectiveRate)
        }
    }

    /// 试看 again from the start.
    func replayPreview() {
        preview?.ended = false
        seek(to: 0)
        play()
    }

    /// The tracks matching `v` / `a` in a newly fetched PlayInfo: same quality, codec and file layout, so
    /// the segment table built from the old URLs fits the new ones.
    nonisolated static func sameTracks(in info: PlayInfo, video v: DashTrack, audio a: DashTrack?) throws -> (video: DashTrack, audio: DashTrack?) {
        func same(_ x: DashTrack, _ y: DashTrack) -> Bool {
            x.id == y.id && x.codecs == y.codecs && x.initRange == y.initRange && x.indexRange == y.indexRange
        }
        guard let nv = info.videos.first(where: { same($0, v) }) else { throw APIError(description: "video track no longer offered") }
        guard let a else { return (nv, nil) }
        let audios = info.audios + [info.flac, info.dolby].compactMap { $0 }
        guard let na = audios.first(where: { same($0, a) }) else { throw APIError(description: "audio track no longer offered") }
        return (nv, na)
    }

    /// The proxy signed new URLs for the playing stream: keep the quality list's URLs fresh as well, so
    /// switching quality or audio later doesn't start from expired ones.
    private func urlsRefreshed(_ fresh: PlayInfo, _ tracks: (video: DashTrack, audio: DashTrack?), stream sid: String) {
        guard stream?.id == sid else { return }
        info = fresh
        video = tracks.video
        audio = tracks.audio
    }

    /// Before building a new stream from the URLs in `info`: if the playing stream's have expired, so have
    /// those; refreshing it updates `info`, `video` and `audio` too.
    private func refreshIfStale() async {
        if let s = stream, s.isStale { _ = await s.refreshURLs() }
    }

    private var everReady = false
    private var retriedLocalProxy = false

    private static func isLocalProxyConnectionError(_ error: Error?) -> Bool {
        var cur = error as NSError?
        var depth = 0
        while let e = cur, depth < 6 {
            if e.domain == NSURLErrorDomain,
               e.code == NSURLErrorCannotConnectToHost || e.code == NSURLErrorNetworkConnectionLost {
                return true
            }
            if e.domain == NSPOSIXErrorDomain, e.code == Int(ECONNREFUSED) {
                return true
            }
            cur = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
    private var startWatch: Task<Void, Never>?
    private static var warnedAudioDevice = false

    /// The player can hold a video back with its data in: it starts the Mac's audio output first, and when that
    /// doesn't answer (seen while the iOS Simulator held the speaker) it waits out a 15 s CoreAudio timeout before
    /// showing anything. The app can't fix the audio device; this says what's going on instead of a long spinner.
    private func watchStart(_ item: AVPlayerItem) {
        startWatch?.cancel()
        startWatch = Task { [weak self] in
            var bufferedSince: Date?
            let started = Date()
            while !Task.isCancelled, Date().timeIntervalSince(started) < 30 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.player.currentItem === item, item.status != .readyToPlay, item.status != .failed else { return }
                let buffered = item.loadedTimeRanges.map { $0.timeRangeValue.duration.seconds }.max() ?? 0
                if buffered >= 4 { bufferedSince = bufferedSince ?? Date() }
                guard let since = bufferedSince, Date().timeIntervalSince(since) > 3 else { continue }
                log(String(format: "%@ start held back: %.0f s buffered, not ready after %.1f s (audio output not starting?)",
                           self.bvid, buffered, Date().timeIntervalSince(self.loadStarted)))
                if !Self.warnedAudioDevice, AppModel.shared.nowPlaying === self {
                    Self.warnedAudioDevice = true
                    AppModel.shared.notify(L("视频已缓冲好，但系统的音频输出没有响应，要等它超时（约 15 秒）才能开始。iOS 模拟器等程序占用扬声器时会这样，关掉它们通常就好。"))
                }
                return
            }
        }
    }
    private var startLogged = false

    /// Start-up timeline in the log: how long from opening the video to each step.
    private func mark(_ step: String) {
        guard !startLogged || step == "playing" else { return }
        log(String(format: "%@ startup: %@ at %.2f s", bvid, step, Date().timeIntervalSince(loadStarted)))
    }
    private var lastRecovery = Date.distantPast

    /// Reloads the current video at the current position with a newly fetched play URL.
    private func recover() {
        lastRecovery = Date()
        // A clip has no tracks to pick again: load it afresh.
        guard video != nil else { return retry() }
        let (b, c, t, ep) = (bvid, cid, player.currentTime().seconds, episode?.id)
        let qn = video?.id, oldAudio = audio
        phase = .loading
        loadStarted = Date()
        log("\(b) recovering at \(Int(t.isFinite ? t : 0))s")
        Task {
            // Give the network a moment after a wake.
            try? await Task.sleep(for: .seconds(2))
            do {
                let fresh = try await BiliAPI.shared.playInfo(bvid: b, cid: c, episode: ep)
                guard b == bvid, c == cid else { return }
                info = fresh
                let v = qn.map { fresh.pickVideo(qn: $0, codec: settings.codec) } ?? fresh.pickVideo(order: settings.qualityOrder, codec: settings.codec)
                let a = oldAudio.flatMap { old in
                    (fresh.audios + [fresh.flac, fresh.dolby].compactMap { $0 }).first { $0.id == old.id && $0.codecs == old.codecs }
                } ?? fresh.pickAudio(settings.audioPref)
                try await attach(video: v, audio: a, at: t.isFinite ? t : 0, play: true)
            } catch {
                guard b == bvid, c == cid else { return }
                phase = .failed(error.localizedDescription)
                log("\(b) recovery failed: \(error)")
            }
        }
    }

    /// The video's aid, once its details are in (a load started from a card without one).
    func adoptAid(_ aid: Int) { if self.aid == nil { self.aid = aid } }

    /// A quality picked by hand sticks for this video: no automatic stepping down.
    func setQuality(_ qn: Int) {
        manualQuality = true
        switchQuality(qn)
    }

    private func switchQuality(_ qn: Int) {
        guard let info, video?.id != qn, info.videos.contains(where: { $0.id == qn }) else { return }
        let t = player.currentTime().seconds
        let wasPlaying = player.rate != 0
        phase = .loading
        loadStarted = Date()
        Task {
            await refreshIfStale()
            guard let info = self.info else { return }
            let v = info.pickVideo(qn: qn, codec: settings.codec)
            do { try await attach(video: v, audio: audio, at: t.isFinite ? t : 0, play: wasPlaying) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    /// Hi-Res 无损 / 杜比全景声 / standard: what the current audio track is.
    enum AudioKind { case hiRes, dolby, standard }
    var audioKind: AudioKind {
        guard let a = audio, let info else { return .standard }
        if a == info.flac { return .hiRes }
        if a == info.dolby { return .dolby }
        return .standard
    }

    private func audioPrefChanged(_ pref: AudioPref) {
        guard let info, video != nil, let a0 = info.pickAudio(pref), a0 != audio else { return }
        let t = player.currentTime().seconds
        let wasPlaying = player.rate != 0
        Task {
            await refreshIfStale()
            guard let v = video, let a = self.info?.pickAudio(pref) else { return }
            do { try await attach(video: v, audio: a, at: t.isFinite ? t : 0, play: wasPlaying) }
            catch { phase = .failed(error.localizedDescription) }
            switch audioKind {
            case .hiRes: flash("waveform", L("Hi-Res 无损"))
            case .dolby: flash("hifispeaker.2.fill", L("杜比全景声"))
            case .standard: flash("speaker.wave.2.fill", L("标准音质"))
            }
        }
    }

    /// Re-attach the same tracks (used when the CDN node changes).
    func reloadStream() {
        guard video != nil else { return }
        let t = player.currentTime().seconds
        let wasPlaying = player.rate != 0
        Task {
            await refreshIfStale()
            guard let v = video else { return }
            do { try await attach(video: v, audio: audio, at: t.isFinite ? t : 0, play: wasPlaying) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    func retry() { load(bvid: bvid, cid: cid, aid: aid, episode: episode) }

    // MARK: Transport

    func play() {
        if preview?.ended == true { return replayPreview() }
        #if os(iOS)
        AudioSessionManager.shared.configureAndActivate(force: true)
        #endif
        player.playImmediately(atRate: effectiveRate)
        if audioFollower.active {
            audioFollower.kickOnPlay()
            audioFollower.setRateImmediate(effectiveRate)
        }
        #if os(iOS)
        syncNowPlaying()
        #endif
    }
    func pause() {
        player.pause()
        #if os(iOS)
        syncNowPlaying()
        #endif
    }
    func togglePlay() {
        if player.rate == 0 { play(); flash("play.fill") } else { pause(); flash("pause.fill") }
    }

    // MARK: Stepping down when the network can't keep up

    private(set) var manualQuality = false
    private var stallTimes: [Date] = []
    private var stallTask: Task<Void, Never>?
    private var lastDowngrade = Date.distantPast
    private var attachedAt = Date()
    private var lastSeek = Date.distantPast
    private var seekingGeneration = 0
    private var pendingSeekTarget: Double?
    private var pendingSeekUntil = Date.distantPast

    /// Two real stalls (buffer run dry, over 1 s) within 60 s, or one that lasts over 4 s, step the quality
    /// down one entry in the order. Start-up, seeks into unbuffered video and AVPlayer's momentary
    /// "evaluating buffering rate" waits (every play / pause / speed change) don't count.
    private func waitingChanged(_ waiting: Bool) {
        // Logged so stalls can be diagnosed from a run (why, how much buffer was left, link speed).
        if waiting {
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            log(String(format: "%@ waiting (%@) at %.1fs, buffer %.1fs, link %@", bvid, reason, clock.time,
                       max(0, clock.buffered - clock.time), stream?.stats.segmentRate().map(formatBitrate) ?? "-"))
        } else if stallStarted != .distantPast {
            log(String(format: "%@ resumed after %.1fs", bvid, Date().timeIntervalSince(stallStarted)))
        }
        stallStarted = waiting ? Date() : .distantPast
        stallTask?.cancel()
        guard waiting, settings.autoDowngrade, !manualQuality, phase == .ready,
              Date().timeIntervalSince(attachedAt) > 3, Date().timeIntervalSince(lastSeek) > 6 else { return }
        // Not a stall: AVPlayer re-evaluating after play / pause / speed changes (it reports "waiting" for a
        // moment with plenty buffered), or a wait while more than a few seconds are still buffered.
        if player.reasonForWaitingToPlay == .evaluatingBufferingRate { return }
        if clock.buffered - clock.time > 3 { return }
        stallTask = Task { [weak self] in
            // A real stall lasts: count it after 1 s, step down if it reaches 4 s.
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.clock.waiting else { return }
            let now = Date()
            self.lastStall = now
            self.stallTimes = self.stallTimes.filter { now.timeIntervalSince($0) < 60 } + [now]
            if self.stallTimes.count >= 2 { self.stepDown(); return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self.clock.waiting else { return }
            self.stepDown()
        }
    }

    private func stepDown() {
        guard let info, let cur = video?.id, Date().timeIntervalSince(lastDowngrade) > 15,
              let next = info.nextLower(after: cur, order: settings.qualityOrder) else { return }
        // Stepping straight back down after an automatic step up: wait longer before the next try.
        if Date().timeIntervalSince(lastUpgrade) < 60 { upgradeBackoff = min(upgradeBackoff * 2, 300) }
        lastDowngrade = Date()
        stallTimes = []
        log("\(bvid) stalls at \(shortQuality(cur)) → \(shortQuality(next))")
        switchQuality(next)
        if AppModel.shared.nowPlaying === self {
            AppModel.shared.notify(Lf("网络跟不上 %@，已切到 %@", "\(shortQuality(cur))", "\(qualityNames[next] ?? shortQuality(next))"))
        }
    }

    // MARK: Stepping back up when the network recovers

    private var lastStall = Date.distantPast
    private var stallStarted = Date.distantPast
    private var lastUpgrade = Date.distantPast
    /// Seconds to wait after the last quality change before trying one step up (doubles after a failed try).
    private var upgradeBackoff: Double = 30

    /// Once a second: after an automatic step down, go one step back up the strategy's order when the
    /// buffer is comfortable, nothing has stalled for a while, and the measured link speed has room for
    /// the higher stream.
    private func considerStepUp() {
        guard settings.autoDowngrade, !manualQuality, phase == .ready, clock.playing, !clock.waiting,
              let info, let cur = video?.id, let s = stream else { return }
        let order = settings.qualityOrder
        guard let up = info.nextHigher(than: cur, order: order) else { return }
        let now = Date()
        let sinceChange = now.timeIntervalSince(max(lastDowngrade, lastUpgrade, attachedAt))
        guard sinceChange >= upgradeBackoff, now.timeIntervalSince(lastStall) > 30,
              now.timeIntervalSince(lastSeek) > 10, clock.buffered - clock.time >= 20,
              let link = s.stats.segmentRate() else { return }
        let need = Double(info.pickVideo(qn: up, codec: settings.codec).bandwidth) * 1.5
        guard link >= need else { return }
        lastUpgrade = now
        log("\(bvid) network ok (\(formatBitrate(link)) ≥ \(formatBitrate(need))): \(shortQuality(cur)) → \(shortQuality(up))")
        switchQuality(up)
        if AppModel.shared.nowPlaying === self {
            AppModel.shared.notify(Lf("网络恢复，已切回 %@", "\(qualityNames[up] ?? shortQuality(up))"))
        }
    }

    func seek(to secs: Double) {
        lastSeek = Date()
        // A 试看 clip only has its own part of the video.
        let end = preview.map { $0.clip.length } ?? clock.duration
        let d = end > 0 ? end : .greatestFiniteMagnitude
        let t = min(max(0, secs), d - 0.5)
        if preview?.ended == true, t < d - 1 { preview?.ended = false }
        if clock.duration > 0, t < clock.duration - 5 { sentEndedBeat = false }
        seekingGeneration += 1
        let gen = seekingGeneration
        pendingSeekTarget = t
        pendingSeekUntil = Date().addingTimeInterval(3.0)
        clock.time = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekingGeneration == gen else { return }
                if finished {
                    self.pendingSeekTarget = nil
                    self.pendingSeekUntil = .distantPast
                    let actual = self.player.currentTime().seconds
                    if actual.isFinite { self.clock.time = actual }
                    #if os(iOS)
                    self.syncNowPlaying()
                    #endif
                }
            }
        }
        #if os(iOS)
        syncNowPlaying()
        #endif
    }

    func seek(by delta: Double, showFlash: Bool = true) {
        let current = player.currentTime().seconds
        let base = pendingSeekTarget ?? (current.isFinite ? current : clock.time)
        seek(to: base + delta)
        if showFlash {
            let n = Int(abs(delta))
            flash(delta < 0 ? "gobackward" : "goforward", Lf(delta < 0 ? "-%@ 秒" : "+%@ 秒", "\(n)"))
        }
    }

    func setVolume(_ v: Float, feedback: Bool = false) {
        player.volume = min(max(v, 0), 1)
        player.isMuted = false
        settings.volume = player.volume
        if feedback { flash(player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", "\(Int((player.volume * 100).rounded()))%") }
        objectWillChange.send()
    }

    func toggleMute() { player.isMuted.toggle(); objectWillChange.send() }

    /// Stops playback and releases the stream (reports final progress first).
    func stop() {
        beat(force: true, event: .pause)
        loadTask?.cancel()
        teardownItem()
        phase = .idle
    }

    private func teardownItem() {
        syncTicker(playing: false)
        if isPlaying { isPlaying = false }
        audioToggleTask?.cancel()
        audioToggleTask = nil
        fxTask?.cancel()
        if isLongPressFastForwarding {
            isLongPressFastForwarding = false
            effectiveRateSubject.send(rate)
        }
        startWatch?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        cachedAudibleGroup = nil
        seekingGeneration += 1
        pendingSeekTarget = nil
        pendingSeekUntil = .distantPast
        KeepAwake.shared.set(self, playing: false)
        audioFollower.stop()
        masker.attach(nil)
        itemObservers.removeAll()
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
        if let s = stream { HLSProxy.shared.unregister(s.id) }
        stream = nil
        if let id = clipID { HLSProxy.shared.unregisterFile(id) }
        clipID = nil
    }

    // MARK: Clock, heartbeat, stats

    private func tick(_ t: Double) {
        guard let item = player.currentItem else { return }
        #if os(iOS)
        let uiSuppressed = UIApplication.shared.applicationState == .background || ExternalDisplayManager.shared.isZeroBrightnessDimActive
        #else
        let uiSuppressed = false
        #endif
        var targetTime: Double?
        if t.isFinite {
            if let target = pendingSeekTarget, Date() < pendingSeekUntil {
                if abs(t - target) <= 1.5 {
                    pendingSeekTarget = nil
                    pendingSeekUntil = .distantPast
                    targetTime = t
                }
            } else {
                pendingSeekTarget = nil
                pendingSeekUntil = .distantPast
                targetTime = t
            }
        }
        if let nt = targetTime, !uiSuppressed, abs(clock.time - nt) >= 0.05 {
            clock.time = nt
        }
        // 自动: trying another line can cost a slow segment; only while the buffer can take one.
        if let s = stream, s.node == .auto { s.exploreOK = clock.buffered - clock.time > 15 }
        let d = item.duration.seconds
        var newDuration: Double?
        if let p = preview { newDuration = max(p.clip.fullDuration, d.isFinite ? d : 0) }   // the whole video's length
        else if d.isFinite, d > 0 { newDuration = d } else if let info, info.duration > 0 { newDuration = info.duration }
        if let nd = newDuration, abs(clock.duration - nd) >= 0.1 {
            clock.duration = nd
            #if os(iOS)
            syncNowPlaying()
            #endif
        }
        let cur = item.currentTime().seconds
        let newBuffered = item.loadedTimeRanges.map(\.timeRangeValue).first {
            $0.start.seconds <= cur + 0.5 && $0.end.seconds >= cur
        }?.end.seconds ?? cur
        if !uiSuppressed, abs(clock.buffered - newBuffered) >= 0.25 {
            clock.buffered = newBuffered
        }
        if pendingSeekTarget == nil {
            if clock.playing, let last = lastTick, t > last, t - last < 2 { realPlayed += t - last }
            lastTick = t
        }
        beat(force: false, event: .tick)
    }

    #if os(iOS)
    func setExternalPlaybackActive(_ on: Bool) {
        if isExternalPlaybackActive != on {
            isExternalPlaybackActive = on
        }
        KeepAwake.shared.settingChanged()
        syncExternalDisplayFXMode()
    }

    func syncExternalDisplayFXMode() {
        if isExternalPlaybackActive || ExternalDisplayManager.shared.shouldSuppressLocalFXAndDanmaku {
            stopFXForExternalDisplay()
        } else if settings.audioLoudness || settings.audioVoice {
            audioSettingsChanged(loudness: settings.audioLoudness, voice: settings.audioVoice)
        }
    }

    private func stopFXForExternalDisplay() {
        fxTask?.cancel()
        if audioFollower.active || stream?.videoOnly == true {
            audioFollower.stop()
            stream?.videoOnly = false
            if let item = player.currentItem {
                if let group = cachedAudibleGroup, let first = group.options.first {
                    item.select(first, in: group)
                } else {
                    Task {
                        if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
                           let first = group.options.first {
                            item.select(first, in: group)
                        }
                    }
                }
            }
        }
    }

    func syncNowPlaying() {
        let app = AppModel.shared
        guard app.nowPlaying === self else { return }
        let card = app.nowCard?.bvid == bvid ? app.nowCard : nil
        let detail = app.nowDetail?.bvid == bvid ? app.nowDetail : nil
        let title = (card?.title.isEmpty == false ? card?.title : nil) ?? detail?.title ?? bvid
        let artist = (card?.owner.isEmpty == false ? card?.owner : nil) ?? detail?.ownerName ?? ""
        let artwork = card?.cover ?? detail?.cover
        NowPlayingManager.shared.update(
            title: title,
            artist: artist,
            duration: clock.duration,
            elapsed: clock.time,
            rate: player.rate,
            artworkURL: artwork
        )
    }
    #endif

    private func beat(force: Bool, event: BiliAPI.HeartbeatEvent = .tick) {
        guard !bvid.isEmpty, phase == .ready else { return }
        let isCompletedNow = (event == .ended) || (preview == nil && FeedIntelligenceState.isCompleted(progress: clock.time, duration: clock.duration, reachedEnd: false))
        if !Env.demo, ProcessInfo.processInfo.environment["BILIMAC_PERFBENCH"] == nil {
            let app = AppModel.shared
            let ownerMid = (app.nowDetail?.bvid == bvid ? app.nowDetail?.ownerMid : nil)
                ?? (app.nowCard?.bvid == bvid ? app.nowCard?.ownerMid : nil)
            FeedIntelligenceStore.shared.recordWatch(
                bvid: bvid,
                aid: aid,
                ownerMid: ownerMid,
                progress: isCompletedNow ? -1 : clock.time,
                duration: clock.duration,
                realPlayed: realPlayed,
                reachedEnd: isCompletedNow
            )
            app.maybePromoteRelated(
                bvid: bvid,
                realPlayed: realPlayed,
                progress: clock.time,
                duration: clock.duration,
                completed: isCompletedNow
            )
        }
        guard settings.reportHistory, CookieJar.shared["SESSDATA"] != nil,
              ProcessInfo.processInfo.environment["BILIMAC_NOHEARTBEAT"] == nil, !Env.demo else { return }
        // Once completion (`played_time = -1`, `play_type = 4`) has been sent, never overwrite it on trailing stop()/pause().
        if sentEndedBeat { return }
        // Avoid recording 0s phantom watch history entries when opening and bouncing immediately.
        if !isCompletedNow, !sentFirstBeat, realPlayed < 2, clock.time < 2 { return }
        guard force || isCompletedNow || Date().timeIntervalSince(lastBeat) >= 15 else { return }
        guard force || isCompletedNow || clock.playing else { return }
        let effectiveEvent: BiliAPI.HeartbeatEvent = isCompletedNow ? .ended : (sentFirstBeat ? event : .start)
        lastBeat = Date()
        sentFirstBeat = true
        if effectiveEvent == .ended { sentEndedBeat = true }
        let (aid, bvid, cid, ep) = (aid, bvid, cid, episode)
        let played = Int(clock.time), real = Int(realPlayed), start = startTS
        Task.detached {
            await BiliAPI.shared.heartbeat(aid: aid, bvid: bvid, cid: cid, episode: ep, played: played, realPlayed: real, start: start, event: effectiveEvent)
        }
    }

    private func sample() {
        guard let s = stream else { return }
        history.append(s.stats.rate(window: 1))
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }

    func stats() -> StatsSnapshot {
        var rows: [(String, String)] = []
        rows.append((L("视频"), "\(bvid) · cid \(cid)" + (episode.map { " · ep\($0.id)" } ?? "")))
        if clipID != nil {
            let q = preview.map { qualityNames[$0.clip.quality] ?? "\($0.clip.quality)" }
            rows.append((L("播放方式"), preview == nil ? L("单个 MP4 文件") : Lf("试看片段（MP4，%@）", q ?? "")))
        }
        if let v = video {
            let fps = Double(v.frameRate).map { String(format: " @ %.0f fps", $0) } ?? ""
            rows.append((L("画面"), "\(v.width)×\(v.height)\(fps)"))
            rows.append((L("画质"), Lf("%@（qn %@）", "\(qualityNames[v.id] ?? "\(v.id)")", "\(v.id)")))
            rows.append((L("视频编码"), "\(v.codecName) · \(v.codecs)"))
            var rate = Lf("平均 %@", "\(formatBitrate(Double(v.bandwidth)))")
            if let p = stream?.videoPeak { rate += Lf(" · 峰值 %@", "\(formatBitrate(Double(p)))") }
            rows.append((L("视频码率"), rate))
        }
        if let a = audio { rows.append((L("音频"), "\(a.codecName) · \(a.codecs) · \(formatBitrate(Double(a.bandwidth)))")) }
        if audioFollower.active {
            let fx = [settings.audioLoudness ? L("响度均衡") : nil, settings.audioVoice ? L("人声增强") : nil].compactMap { $0 }
            let gain = info?.loudnessGainDB.map { String(format: " · %+.1f dB", $0) } ?? ""
            rows.append((L("音效"), fx.joined(separator: " + ") + gain))
        }
        if let sr = superResStatus { rows.append((L("超分"), sr)) }
        if let s = stream {
            let host = s.stats.lastHost ?? s.video.urls.first?.host ?? "-"
            rows.append((L("线路"), "\(settings.cdnNode.short) · \(host)"))
            rows.append((L("下载速度"), Lf("实时 %@", "\(formatBitrate(s.stats.rate(window: 1)))")))
            if let r = s.stats.segmentRate() { rows.append((L("线路吞吐"), formatBitrate(r))) }
            rows.append((L("已下载"), formatBytes(s.stats.total)))
        }
        let ahead = max(0, clock.buffered - clock.time)
        rows.append((L("缓冲"), String(format: L("%.1f 秒"), ahead)))
        if let ev = player.currentItem?.accessLog()?.events.last {
            rows.append((L("播放器带宽"), formatBitrate(ev.observedBitrate)))
            rows.append((L("卡顿 / 丢帧"), "\(ev.numberOfStalls) / \(ev.numberOfDroppedVideoFrames)"))
        }
        if let st = startupTime { rows.append((L("起播耗时"), String(format: L("%.2f 秒"), st))) }
        return StatsSnapshot(rows: rows, history: history)
    }

    /// Short line for the bottom bar badge.
    var badge: String { badge(rate: stream.map { formatBitrate($0.stats.segmentRate() ?? $0.stats.rate(window: 2)) }) }

    /// `badge` with room for the widest usual bitrate: the space it takes, so the live value never resizes the bar.
    var badgeTemplate: String { badge(rate: stream == nil ? nil : "00.00 Mbps") }

    private func badge(rate: String?) -> String {
        guard let v = video else { return "" }
        var parts = [shortQuality(v.id), v.codecName]
        if let s = stream {
            parts.append(cdnShortName(s.stats.lastHost ?? s.video.urls.first?.host ?? ""))
            if let rate { parts.append(rate) }
        }
        return parts.joined(separator: " · ")
    }

    /// Items for the info strip above the video.
    /// compact 0 = everything; 1 = short quality name, no frame rate; 2 = no resolution or audio, max 1 CDN;
    /// 3 = short quality + max 1 CDN + buffer; 4+ = short quality + buffer only.
    func infoChips(compact: Int = 0) -> [InfoChip] {
        guard let v = video else { return [] }
        var c: [InfoChip] = [InfoChip(label: L("画质"), value: compact > 0 ? shortQuality(v.id) : (qualityNames[v.id] ?? shortQuality(v.id)), accent: true)]
        let fps = Double(v.frameRate).map { String(format: " · %.0f fps", $0) } ?? ""
        if compact < 2 { c.append(InfoChip(label: L("画面"), value: "\(v.width)×\(v.height)\(compact > 0 ? "" : fps)")) }
        if compact < 3 { c.append(InfoChip(label: v.codecName, value: formatBitrate(Double(v.bandwidth)))) }
        if compact < 2, let a = audio { c.append(InfoChip(label: a.codecName, value: formatBitrate(Double(a.bandwidth)))) }
        if compact < 4, let s = stream {
            let rates = s.stats.hostRates()
            if rates.isEmpty {
                c.append(InfoChip(label: cdnShortName(s.video.urls.first?.host ?? ""), value: "↓ —"))
            } else if compact >= 2 {
                let best = rates.max(by: { $0.bps < $1.bps }) ?? rates[0]
                c.append(InfoChip(label: cdnShortName(best.host), value: "↓ " + formatBitrate(best.bps), accent: best.bps > 0))
            } else {
                for r in rates { c.append(InfoChip(label: cdnShortName(r.host), value: "↓ " + formatBitrate(r.bps), accent: r.bps > 0)) }
            }
        }
        c.append(InfoChip(label: L("缓冲"), value: String(format: L("%.0f 秒"), max(0, clock.buffered - clock.time))))
        return c
    }

    /// Enhancements that are switched on, for the info strip: icon, short value, whether it's
    /// working right now, and a tooltip.
    func enhancementBadges() -> [EnhancementBadge] {
        var out: [EnhancementBadge] = []
        if settings.superResolution {
            // superResStatus: "ML 1.5× + MetalFX · 1280x720 → 1880x1058 · 6.1 ms"
            let engine = superResStatus?.components(separatedBy: " · ").first
            let short = engine.map { e in e.hasPrefix("ML") ? (e.components(separatedBy: " ").dropFirst().first ?? "ML") : "FX" }
            out.append(EnhancementBadge(icon: "sparkles", value: short, active: engine != nil,
                                        help: L("画质增强") + L("：") + (superResStatus ?? L("画面没有放大，或是 HDR 视频，暂不处理"))))
        }
        let fxOff = audioKind == .standard ? L("未生效") : L("播放无损 / 杜比音轨时保持原声，不做处理")
        if settings.audioLoudness {
            let g = info?.loudnessGainDB.map { String(format: "%+.1f", $0) }
            out.append(EnhancementBadge(icon: "speaker.wave.2.fill", value: audioFollower.active ? (g ?? L("自动")) : nil, active: audioFollower.active,
                                        help: L("响度均衡") + L("：") + (audioFollower.active ? (g.map { $0 + " dB" } ?? L("自动")) : fxOff)))
        }
        if settings.audioVoice {
            out.append(EnhancementBadge(icon: "person.wave.2.fill", value: nil, active: audioFollower.active,
                                        help: L("人声增强") + (audioFollower.active ? "" : L("：") + fxOff)))
        }
        if settings.danmakuOn, settings.danmakuAvoidPeople {
            out.append(EnhancementBadge(icon: "person.fill.viewfinder", value: nil, active: true, help: L("防挡人物")))
        }
        return out
    }
}

struct EnhancementBadge: Hashable {
    let icon: String
    let value: String?
    let active: Bool
    let help: String
}

struct InfoChip: Hashable {
    let label: String
    let value: String
    var accent = false
}

/// "upos-sz-mirror08c.bilivideo.com" → "08c", "upos-hz-mirrorakam.akamaized.net" → "akam".
func cdnShortName(_ host: String) -> String {
    var h = host
    for p in ["upos-sz-mirror", "upos-hz-mirror", "upos-bstar1-mirror", "upos-"] where h.hasPrefix(p) { h = String(h.dropFirst(p.count)); break }
    return h.split(separator: ".").first.map(String.init) ?? host
}
