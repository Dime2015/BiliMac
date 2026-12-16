#if os(iOS)
import AVFoundation
import AVKit
import SwiftUI
import UIKit
#if canImport(BiliMacState)
import BiliMacState
#endif

/// UIKit AVPlayerLayer container that supports Picture-in-Picture and background-audio layer detach/reattach.
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var enablesPiP = false
    var boundPlayer: AVPlayer?
    var detachedForBackground = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    func bind(player: AVPlayer, enablesPiP: Bool) {
        self.enablesPiP = enablesPiP
        boundPlayer = player
        if !detachedForBackground && playerLayer.player !== player {
            playerLayer.player = player
        }
        ExternalDisplayManager.shared.register(view: self)
        if enablesPiP {
            PiPManager.shared.attach(layer: playerLayer)
        }
    }

    func detachIfNeeded() {
        guard !detachedForBackground else { return }
        detachedForBackground = true
        playerLayer.player = nil
    }

    func reattachIfNeeded() {
        guard detachedForBackground else { return }
        detachedForBackground = false
        if let p = boundPlayer {
            playerLayer.player = p
        }
    }
}

/// Single authoritative iPadOS coordinator for external display detection (`AVPlayerViewController` direct
/// closed-lid output), Cinema Remote visibility, zero-brightness screen dim, background audio detach,
/// and per-display AirPlay Shortcuts. Driven deterministically by `ExternalPlaybackReducer`.
@MainActor
final class ExternalDisplayManager: ObservableObject {
    static let shared = ExternalDisplayManager()

    @Published private(set) var state = ExternalPlaybackState(nativeStreamEnabled: AppSettings.shared.externalDisplayNativeStream)
    @Published private(set) var isExternalScreenMirrored = false
    @Published private(set) var screenCount = UIScreen.screens.count

    // MARK: Authoritative Computed Projections

    var isExternalDirectActive: Bool { state.isExternalDirectActive }
    var isHandshakingExternal: Bool { state.isHandshakingExternal }
    var shouldSuppressLocalFXAndDanmaku: Bool { state.shouldSuppressLocalFXAndDanmaku }
    var isCinemaRemoteVisible: Bool { state.isCinemaRemoteVisible }
    var isZeroBrightnessDimActive: Bool { state.isZeroBrightnessDimActive }
    var isAnyExternalDisplayConnected: Bool { state.isAnyExternalDisplayConnected }
    var hasPhysicalExternalScreen: Bool { state.physicalDisplay != nil }
    var externalScreenResolution: String { state.externalScreenResolution }
    var isExternalPlaybackActive: Bool { state.playerExternalActive }
    var hasExternalDisplayHardwareSignal: Bool { AudioSessionManager.shared.hasExternalDisplayHardwarePort }

    private weak var observedPlayer: AVPlayer?
    private var extObserver: NSKeyValueObservation?
    private var registeredViews: [ObjectIdentifier: WeakView] = [:]
    private var registeredPlayerVCs: [ObjectIdentifier: WeakPlayerVC] = [:]
    private var configuredPlayers = NSHashTable<AVPlayer>.weakObjects()
    private var observersInstalled = false
    private var lifecycleTokens: [NSObjectProtocol] = []
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var autoShortcutAttemptedForConnection = false
    private var lastAutoShortcutAt: Date = .distantPast
    private var shouldResumeAfterShortcut = false
    private var autoShortcutTask: Task<Void, Never>?
    private var disconnectResetTask: Task<Void, Never>?

    private struct WeakView {
        weak var view: PlayerLayerUIView?
    }

    private struct WeakPlayerVC {
        weak var vc: AVPlayerViewController?
        weak var boundPlayer: AVPlayer?
        var detached: Bool = false
    }

    private init() {
        refreshPhysicalScreen()
    }

    // MARK: Event Entry Point & Reducer Effects

    func send(_ event: ExternalPlaybackEvent) {
        let effects = ExternalPlaybackReducer.reduce(state: &state, event: event)
        for effect in effects {
            perform(effect)
        }
    }

    private func perform(_ effect: ExternalPlaybackEffect) {
        switch effect {
        case .syncPlayerExternalConfig(let allowSystemExternal, let forceReacquire):
            applyPlayerConfig(allowSystemExternal: allowSystemExternal, forceReacquire: forceReacquire)

        case .syncLocalFXSuppression:
            AppModel.shared.nowPlaying?.syncExternalDisplayFXMode()
            KeepAwake.shared.settingChanged()

        case .setZeroBrightnessDim(let dim):
            if dim {
                Platform.enterZeroBrightnessDim()
            } else {
                Platform.exitZeroBrightnessDim()
            }
            KeepAwake.shared.settingChanged()

        case .evaluateDisplayAudioProfile:
            scheduleAutoAirPlayCheckIfNeeded()

        case .armHandshakeTimeout(let seconds):
            handshakeTimeoutTask?.cancel()
            handshakeTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                self.send(.handshakeTimedOut)
            }

        case .cancelHandshakeTimeout:
            handshakeTimeoutTask?.cancel()
            handshakeTimeoutTask = nil
        }
    }

    // MARK: Lifecycle & Sensors

    func installLifecycleObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        AudioSessionManager.shared.ensureRouteNotificationsInstalled()
        AudioSessionManager.shared.refreshRouteInfo()
        refreshPhysicalScreen()
        let nc = NotificationCenter.default
        let screenNotifications: [Notification.Name] = [
            UIScreen.didConnectNotification,
            UIScreen.didDisconnectNotification,
            UIScreen.modeDidChangeNotification,
        ]
        for name in screenNotifications {
            lifecycleTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPhysicalScreen() }
            })
        }
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleWillResignActive() }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPhysicalScreen()
                self?.handleWillEnterForeground()
            }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleDidEnterBackground() }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPhysicalScreen()
                self?.handleWillEnterForeground()
            }
        })
        lifecycleTokens.append(nc.addObserver(forName: AVPlayer.rateDidChangeNotification, object: nil, queue: .main) { [weak self] n in
            Task { @MainActor in self?.handleRateDidChange(n) }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Platform.exitZeroBrightnessDim() }
        })
    }

    func refreshPhysicalScreen() {
        let screens = UIScreen.screens
        screenCount = screens.count
        isExternalScreenMirrored = screens.contains { $0.mirrored != nil }

        let mainScreen = Platform.mainWindowScene?.screen ?? Platform.activeWindowScene?.screen ?? UIScreen.main
        let extScreen = screens.first { $0 !== mainScreen }
        let audio = AudioSessionManager.shared
        let descriptor: DisplayDescriptor?
        if let extScreen {
            let native = extScreen.nativeBounds.size
            let pxSize = native.width > 0 && native.height > 0
                ? native
                : CGSize(width: extScreen.bounds.width * extScreen.scale, height: extScreen.bounds.height * extScreen.scale)
            let w = Int(pxSize.width.rounded())
            let h = Int(pxSize.height.rounded())
            let res = (w > 0 && h > 0) ? "\(w)×\(h)" : ""
            let mirrored = (extScreen.mirrored != nil)
            descriptor = DisplayDescriptor(
                pixelResolution: res,
                isMirrored: mirrored,
                hardwareAudioPortName: audio.lastExternalHardwarePortName,
                hasDisplayScreen: true
            )
        } else if audio.hasExternalDisplayHardwarePort, !audio.lastExternalHardwarePortName.isEmpty {
            // Single-UIScreen hardware mirror (common on Studio Display when iPadOS hides the second UIScreen).
            descriptor = DisplayDescriptor(
                pixelResolution: "",
                isMirrored: true,
                hardwareAudioPortName: audio.lastExternalHardwarePortName,
                hasDisplayScreen: false
            )
        } else if audio.isAirPlayAudioActive,
                  !audio.lastExternalHardwarePortName.isEmpty,
                  (state.playerExternalActive || observedPlayer?.isExternalPlaybackActive == true) {
            // Audio moved to HomePod AirPlay while AVPlayer is actively rendering to the wired monitor.
            descriptor = DisplayDescriptor(
                pixelResolution: "",
                isMirrored: true,
                hardwareAudioPortName: audio.lastExternalHardwarePortName,
                hasDisplayScreen: false
            )
        } else {
            descriptor = nil
        }

        if descriptor != state.physicalDisplay {
            if descriptor != nil && state.physicalDisplay == nil {
                AudioSessionManager.shared.configureAndActivate()
            }
            send(.physicalScreenChanged(descriptor))
            log("screen changed: count=\(screenCount) res=\(descriptor?.pixelResolution ?? "-") mirrored=\(descriptor?.isMirrored ?? false) extActive=\(state.playerExternalActive)")
        }
        scheduleDisconnectResetIfNeeded()
    }

    func handleHardwareAudioPortUpdated() {
        refreshPhysicalScreen()
    }

    // MARK: Active Media & Single KVO Player Binding

    func syncActiveMedia(userInitiated: Bool) {
        let snapshot: ActiveMediaSnapshot
        let activePlayer: AVPlayer?
        if let vod = AppModel.shared.nowPlaying {
            snapshot = .vod(bvid: vod.bvid, cid: vod.cid, isPlaying: vod.isPlaying)
            activePlayer = vod.player
        } else if let live = AppModel.shared.activeLive {
            snapshot = .live(roomId: live.roomId, isPlaying: live.playing)
            activePlayer = live.player
        } else {
            snapshot = .none
            activePlayer = nil
        }
        observe(player: activePlayer)
        send(.mediaChanged(snapshot, userInitiatedSelection: userInitiated))
    }

    func configure(player: AVPlayer) {
        configuredPlayers.add(player)
        player.allowsExternalPlayback = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.usesExternalPlaybackWhileExternalScreenIsActive = state.wantsSystemExternalPlayback
        player.externalPlaybackVideoGravity = .resizeAspect
        player.preventsDisplaySleepDuringVideoPlayback = !state.playerExternalActive
    }

    func applySettingToAllPlayers() {
        let allow = state.wantsSystemExternalPlayback
        applyPlayerConfig(allowSystemExternal: allow, forceReacquire: false)
    }

    private func applyPlayerConfig(allowSystemExternal: Bool, forceReacquire: Bool) {
        if let np = AppModel.shared.nowPlaying?.player {
            configuredPlayers.add(np)
        }
        if let lp = AppModel.shared.activeLive?.player {
            configuredPlayers.add(lp)
        }
        for p in configuredPlayers.allObjects {
            p.allowsExternalPlayback = true
            p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            if forceReacquire && allowSystemExternal && !p.isExternalPlaybackActive {
                p.usesExternalPlaybackWhileExternalScreenIsActive = false
            }
            p.usesExternalPlaybackWhileExternalScreenIsActive = allowSystemExternal
            p.externalPlaybackVideoGravity = .resizeAspect
            p.preventsDisplaySleepDuringVideoPlayback = !state.playerExternalActive
        }
        KeepAwake.shared.settingChanged()
        log("ext config: native=\(state.nativeStreamEnabled) allow=\(allowSystemExternal) force=\(forceReacquire) route=\(state.route) extActive=\(state.playerExternalActive)")
    }

    func observe(player: AVPlayer?) {
        guard observedPlayer !== player else { return }
        observedPlayer = player
        extObserver = nil
        guard let player else {
            if state.playerExternalActive {
                send(.playerExternalPlaybackChanged(false))
            }
            return
        }
        configure(player: player)
        syncExternalPlaybackState(from: player)
        extObserver = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                self?.syncExternalPlaybackState(from: p)
            }
        }
    }

    private func syncExternalPlaybackState(from player: AVPlayer) {
        guard player === observedPlayer else { return }
        let active = player.isExternalPlaybackActive
        player.preventsDisplaySleepDuringVideoPlayback = !active
        AppModel.shared.nowPlaying?.setExternalPlaybackActive(active)
        AppModel.shared.activeLive?.setExternalPlaybackActive(active)
        if active != state.playerExternalActive {
            log("ext playback KVO: active=\(active) screens=\(screenCount) mirrored=\(isExternalScreenMirrored)")
            send(.playerExternalPlaybackChanged(active))
            if active && state.physicalDisplay == nil && AudioSessionManager.shared.isAirPlayAudioActive && !AudioSessionManager.shared.lastExternalHardwarePortName.isEmpty {
                refreshPhysicalScreen()
            }
        }
        KeepAwake.shared.settingChanged()
    }

    // MARK: Layer Registry (Background Audio Detach)

    func register(view: PlayerLayerUIView) {
        registeredViews[ObjectIdentifier(view)] = WeakView(view: view)
        pruneViews()
        if view.enablesPiP, let p = view.boundPlayer {
            if p === currentActiveMediaPlayer || observedPlayer == nil {
                observe(player: p)
            }
        }
    }

    func unregister(view: PlayerLayerUIView) {
        registeredViews.removeValue(forKey: ObjectIdentifier(view))
        if view.enablesPiP {
            PiPManager.shared.detachIfCurrent(view.playerLayer)
        }
    }

    func register(playerViewController vc: AVPlayerViewController, player: AVPlayer) {
        let key = ObjectIdentifier(vc)
        let wasDetached = registeredPlayerVCs[key]?.detached ?? false
        registeredPlayerVCs[key] = WeakPlayerVC(vc: vc, boundPlayer: player, detached: wasDetached)
        pruneViews()
        configure(player: player)
        if player === currentActiveMediaPlayer || observedPlayer == nil {
            observe(player: player)
        }
    }

    func unregister(playerViewController vc: AVPlayerViewController) {
        registeredPlayerVCs.removeValue(forKey: ObjectIdentifier(vc))
    }

    func isDetached(playerViewController vc: AVPlayerViewController) -> Bool {
        registeredPlayerVCs[ObjectIdentifier(vc)]?.detached == true
    }

    private var currentActiveMediaPlayer: AVPlayer? {
        AppModel.shared.nowPlaying?.player ?? AppModel.shared.activeLive?.player
    }

    private func pruneViews() {
        registeredViews = registeredViews.filter { $0.value.view != nil }
        registeredPlayerVCs = registeredPlayerVCs.filter { $0.value.vc != nil }
    }

    private func detachAllLocalLayersForBackgroundAudio() {
        for entry in registeredViews.values {
            entry.view?.detachIfNeeded()
        }
        for key in Array(registeredPlayerVCs.keys) {
            guard var entry = registeredPlayerVCs[key], !entry.detached, let vc = entry.vc else { continue }
            entry.detached = true
            vc.player = nil
            registeredPlayerVCs[key] = entry
        }
    }

    private func reattachDetachedLocalLayers() {
        for entry in registeredViews.values {
            entry.view?.reattachIfNeeded()
        }
        for key in Array(registeredPlayerVCs.keys) {
            guard var entry = registeredPlayerVCs[key], entry.detached, let vc = entry.vc else { continue }
            entry.detached = false
            vc.player = entry.boundPlayer
            registeredPlayerVCs[key] = entry
        }
    }

    private func handleWillResignActive() {
        send(.appWillResignActiveOrBackground)
        pruneViews()
        if state.isExternalDirectActive || state.isHandshakingExternal || PiPManager.shared.isStartingOrActive {
            AudioSessionManager.shared.configureAndActivate()
            return
        }
        if AppSettings.shared.backgroundAudio {
            detachAllLocalLayersForBackgroundAudio()
        }
    }

    private func handleDidEnterBackground() {
        send(.appWillResignActiveOrBackground)
        pruneViews()
        let activeExternal = state.isExternalDirectActive
            || observedPlayer?.isExternalPlaybackActive == true
            || (AppModel.shared.nowPlaying?.player.isExternalPlaybackActive == true)
            || (AppModel.shared.activeLive?.player.isExternalPlaybackActive == true)

        if activeExternal || state.isHandshakingExternal {
            AudioSessionManager.shared.configureAndActivate()
            HLSProxy.shared.ensureRunning()
            log("didEnterBackground external playback: extActive=\(activeExternal) handshaking=\(state.isHandshakingExternal)")
            return
        }
        if PiPManager.shared.isStartingOrActive {
            return
        }
        if AppSettings.shared.backgroundAudio {
            detachAllLocalLayersForBackgroundAudio()
        }
    }

    private func handleRateDidChange(_ n: Notification) {
        guard let reason = n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason,
              reason == .appBackgrounded,
              let player = n.object as? AVPlayer,
              player.rate == 0 else { return }

        guard player.isExternalPlaybackActive || state.isExternalDirectActive || state.isHandshakingExternal || AppSettings.shared.backgroundAudio else { return }

        AudioSessionManager.shared.configureAndActivate()
        HLSProxy.shared.ensureRunning()
        Task { @MainActor [weak self, weak player] in
            guard let player else { return }
            if let vod = AppModel.shared.nowPlaying, vod.player === player {
                player.playImmediately(atRate: vod.effectiveRate)
            } else if let live = AppModel.shared.activeLive, live.player === player {
                player.play()
            }
            _ = self
        }
    }

    private func handleWillEnterForeground() {
        pruneViews()
        reattachDetachedLocalLayers()
        HLSProxy.shared.ensureRunning()
        AudioSessionManager.shared.refreshRouteInfo()
        refreshPhysicalScreen()
        scheduleAutoAirPlayCheckIfNeeded()
    }

    // MARK: Per-Display Audio Shortcuts

    func matchingAudioProfile() -> DisplayAudioProfile? {
        guard isAnyExternalDisplayConnected else { return nil }
        let res = externalScreenResolution.trimmingCharacters(in: .whitespacesAndNewlines)
        let hw = AudioSessionManager.shared.lastExternalHardwarePortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profiles = AppSettings.shared.displayAudioProfiles

        if !res.isEmpty, !hw.isEmpty,
           let m = profiles.first(where: { p in
               let pr = p.resolution.trimmingCharacters(in: .whitespacesAndNewlines)
               let pk = p.hardwarePortKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
               return pr == res && !pk.isEmpty && hw.localizedCaseInsensitiveContains(pk)
           }) {
            return m
        }
        if !res.isEmpty,
           let m = profiles.first(where: { p in
               let pr = p.resolution.trimmingCharacters(in: .whitespacesAndNewlines)
               let pk = p.hardwarePortKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
               return pr == res && (pk.isEmpty || hw.isEmpty)
           }) {
            return m
        }
        if !hw.isEmpty,
           let m = profiles.first(where: { p in
               let pr = p.resolution.trimmingCharacters(in: .whitespacesAndNewlines)
               let pk = p.hardwarePortKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
               return pr.isEmpty && !pk.isEmpty && hw.localizedCaseInsensitiveContains(pk)
           }) {
            return m
        }
        return profiles.first { p in
            p.resolution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && p.hardwarePortKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func isAlreadyRouted(to profile: DisplayAudioProfile) -> Bool {
        let audio = AudioSessionManager.shared
        guard audio.isAirPlayAudioActive else { return false }
        let target = profile.targetSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return target.isEmpty ? true : audio.currentOutputName.localizedCaseInsensitiveContains(target)
    }

    func scheduleAutoAirPlayCheckIfNeeded() {
        if isAnyExternalDisplayConnected {
            disconnectResetTask?.cancel()
            disconnectResetTask = nil
        }
        guard !autoShortcutAttemptedForConnection,
              Date().timeIntervalSince(lastAutoShortcutAt) >= 30 else { return }

        autoShortcutTask?.cancel()
        autoShortcutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled,
                  let self,
                  UIApplication.shared.applicationState == .active,
                  self.isAnyExternalDisplayConnected,
                  !self.autoShortcutAttemptedForConnection,
                  Date().timeIntervalSince(self.lastAutoShortcutAt) >= 30 else { return }

            AudioSessionManager.shared.refreshRouteInfo()
            guard let profile = self.matchingAudioProfile(),
                  profile.autoRunOnConnect,
                  !profile.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !self.isAlreadyRouted(to: profile) else { return }

            self.autoShortcutAttemptedForConnection = true
            self.lastAutoShortcutAt = Date()
            self.runAirPlayShortcut(named: profile.shortcutName)
        }
    }

    private func scheduleDisconnectResetIfNeeded() {
        if isAnyExternalDisplayConnected {
            disconnectResetTask?.cancel()
            disconnectResetTask = nil
            return
        }
        guard !hasPhysicalExternalScreen && screenCount <= 1 && !hasExternalDisplayHardwareSignal else {
            return
        }
        disconnectResetTask?.cancel()
        disconnectResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            guard !self.hasPhysicalExternalScreen && self.screenCount <= 1 && !self.hasExternalDisplayHardwareSignal else {
                return
            }
            self.autoShortcutAttemptedForConnection = false
            AudioSessionManager.shared.clearLastExternalHardwarePort()
        }
    }

    func runAirPlayShortcut(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        shouldResumeAfterShortcut = (AppModel.shared.nowPlaying?.clock.playing == true) || (AppModel.shared.activeLive?.playing == true)
        var comp = URLComponents()
        comp.scheme = "shortcuts"
        comp.host = "x-callback-url"
        comp.path = "/run-shortcut"
        comp.queryItems = [
            URLQueryItem(name: "name", value: trimmed),
            URLQueryItem(name: "x-success", value: "bilimac://airplay-done"),
            URLQueryItem(name: "x-cancel", value: "bilimac://airplay-done"),
            URLQueryItem(name: "x-error", value: "bilimac://airplay-done"),
        ]
        guard let url = comp.url else { return }
        UIApplication.shared.open(url)
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "bilimac" else { return }
        lastAutoShortcutAt = Date()
        autoShortcutAttemptedForConnection = true
        AudioSessionManager.shared.configureAndActivate()
        AudioSessionManager.shared.handleRoutePickerDismissed()
        if shouldResumeAfterShortcut {
            shouldResumeAfterShortcut = false
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                if let vod = AppModel.shared.nowPlaying {
                    vod.play()
                } else if let live = AppModel.shared.activeLive {
                    live.playFromRemote()
                }
                AudioSessionManager.shared.refreshRouteInfo()
            }
        }
    }
}
#endif
