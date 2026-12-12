#if os(iOS)
import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

/// Manages the iOS/iPadOS audio session so playback works with the silent switch on,
/// continues in the background / locked screen / closed-lid external display, and handles
/// interruptions and headphone disconnects cleanly.
@MainActor
final class AudioSessionManager: ObservableObject {
    static let shared = AudioSessionManager()
    @Published private(set) var currentOutputName: String = ""
    @Published private(set) var currentOutputPortType: AVAudioSession.Port? = nil
    @Published private(set) var isAirPlayAudioActive: Bool = false
    @Published private(set) var lastExternalHardwarePortName: String = ""
    @Published private(set) var outputVolume: Float = AVAudioSession.sharedInstance().outputVolume

    private static let externalDisplayPortTypes: Set<AVAudioSession.Port> = [.HDMI, .usbAudio, .displayPort, .thunderbolt]
    private var configured = false
    private var active = false
    private var tokens: [NSObjectProtocol] = []
    private var outputVolumeObs: NSKeyValueObservation?

    private init() {
        refreshRouteInfo()
        outputVolumeObs = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { [weak self] session, _ in
            let v = session.outputVolume
            Task { @MainActor in self?.outputVolume = v }
        }
    }

    func configureAndActivate(force: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        if !configured {
            configured = true
            do {
                try session.setCategory(.playback, mode: .moviePlayback)
            } catch {
                log("audio session category error: \(error)")
            }
            installNotifications()
        }
        if force || !active {
            do {
                try session.setActive(true)
                active = true
            } catch {
                log("audio session activate error: \(error)")
            }
        }
        refreshRouteInfo()
    }

    func refreshRouteInfo() {
        let session = AVAudioSession.sharedInstance()
        let out = session.currentRoute.outputs.first(where: { $0.portType == .airPlay }) ?? session.currentRoute.outputs.first
        currentOutputName = out?.portName ?? ""
        currentOutputPortType = out?.portType
        isAirPlayAudioActive = (out?.portType == .airPlay)
        outputVolume = session.outputVolume
        if let out, Self.externalDisplayPortTypes.contains(out.portType), !out.portName.isEmpty {
            lastExternalHardwarePortName = out.portName
        } else if lastExternalHardwarePortName.isEmpty,
                  let input = session.availableInputs?.first(where: { Self.externalDisplayPortTypes.contains($0.portType) && !$0.portName.isEmpty }) {
            lastExternalHardwarePortName = input.portName
        }
    }

    func clearLastExternalHardwarePort() {
        lastExternalHardwarePortName = ""
    }

    private func installNotifications() {
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            guard let info = n.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: optVal)
            onMainThread {
                switch type {
                case .began:
                    AudioSessionManager.shared.active = false
                    AppModel.shared.nowPlaying?.pause()
                    ExternalDisplayManager.shared.activeLive?.pauseFromRemote()
                case .ended:
                    if opts.contains(.shouldResume) {
                        AudioSessionManager.shared.configureAndActivate(force: true)
                        AppModel.shared.nowPlaying?.play()
                        ExternalDisplayManager.shared.activeLive?.playFromRemote()
                    }
                @unknown default: break
                }
            }
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { n in
            let reasonVal = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonVal.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in
                let prevHardware = AudioSessionManager.shared.lastExternalHardwarePortName
                AudioSessionManager.shared.refreshRouteInfo()
                let curHardware = AudioSessionManager.shared.lastExternalHardwarePortName
                if !curHardware.isEmpty && curHardware != prevHardware {
                    ExternalDisplayManager.shared.scheduleAutoAirPlayCheckIfNeeded()
                }
                if reason == .oldDeviceUnavailable && !AudioSessionManager.shared.isAirPlayAudioActive {
                    AppModel.shared.nowPlaying?.pause()
                    ExternalDisplayManager.shared.activeLive?.pauseFromRemote()
                }
            }
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                AudioSessionManager.shared.configured = false
                AudioSessionManager.shared.active = false
                AudioSessionManager.shared.configureAndActivate(force: true)
                if let now = AppModel.shared.nowPlaying, now.isPlaying {
                    now.audioFollower.kickOnPlay()
                }
            }
        })
        tokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let vodPlaying = AppModel.shared.nowPlaying?.isPlaying == true
                let livePlaying = ExternalDisplayManager.shared.activeLive?.player.timeControlStatus == .playing
                if vodPlaying || livePlaying {
                    AudioSessionManager.shared.configureAndActivate(force: true)
                }
            }
        })
    }
}

/// UIKit AVPlayerLayer container that supports Picture-in-Picture and background/external-display coordination.
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var enablesPiP = false
    var isExternalDisplayLayer = false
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

    func bind(player: AVPlayer, enablesPiP: Bool, isExternalDisplayLayer: Bool = false) {
        self.enablesPiP = enablesPiP
        self.isExternalDisplayLayer = isExternalDisplayLayer
        boundPlayer = player
        if (!detachedForBackground || isExternalDisplayLayer) && playerLayer.player !== player {
            playerLayer.player = player
        }
        ExternalDisplayManager.shared.register(view: self)
        if enablesPiP {
            PiPManager.shared.attach(layer: playerLayer)
        }
    }

    func detachIfNeeded() {
        guard !isExternalDisplayLayer, !detachedForBackground else { return }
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

    func rebindExternalLayerIfNeeded() {
        guard isExternalDisplayLayer, let p = boundPlayer else { return }
        playerLayer.player = nil
        playerLayer.player = p
    }
}

/// Coordinates Netflix-style external display video output (`usesExternalPlaybackWhileExternalScreenIsActive`)
/// as well as background audio / closed-lid external playback / PiP transitions.
@MainActor
final class ExternalDisplayManager: ObservableObject {
    static let shared = ExternalDisplayManager()

    @Published private(set) var isExternalPlaybackActive = false
    @Published private(set) var hasExternalScreen = false
    @Published private(set) var isExternalScreenMirrored = false
    @Published private(set) var externalDisplaySceneConnected = false
    @Published private(set) var accessoryAvailable = false
    @Published private(set) var accessoryPresented = false
    @Published private(set) var externalScreenResolution = ""
    @Published private(set) var screenCount = UIScreen.screens.count
    @Published var externalOutputPausedByUser = false
    @Published var dimScreenForExternalPlayback = false {
        didSet {
            guard oldValue != dimScreenForExternalPlayback else { return }
            if dimScreenForExternalPlayback {
                Platform.enterZeroBrightnessDim()
            } else {
                Platform.exitZeroBrightnessDim()
            }
            KeepAwake.shared.settingChanged()
        }
    }
    @Published var showCinemaRemote = false
    @Published var externalWindowOpen = false
    weak var activeLive: LiveController?
    private var pausedByExternalBackgroundLock = false

    func clearExternalBackgroundPauseFlag() {
        pausedByExternalBackgroundLock = false
    }

    var hasDedicatedExternalCapability: Bool {
        accessoryAvailable || externalDisplaySceneConnected
    }

    var isCustomExternalCanvasActive: Bool {
        (accessoryPresented || externalDisplaySceneConnected)
            && AppSettings.shared.externalDisplayNativeStream
            && !externalOutputPausedByUser
    }

    var isDedicatedExternalActive: Bool {
        isCustomExternalCanvasActive
            || externalWindowOpen
            || isExternalPlaybackActive
    }

    var shouldSuppressLocalVideoProcessing: Bool {
        isDedicatedExternalActive
            || ((accessoryAvailable || hasExternalScreen) && AppSettings.shared.externalDisplayNativeStream && !externalOutputPausedByUser)
    }

    var isAnyExternalDisplayConnected: Bool {
        accessoryAvailable || accessoryPresented || externalDisplaySceneConnected || externalWindowOpen || hasExternalScreen
    }

    private weak var observedPlayer: AVPlayer?
    private weak var externalWindow: UIWindow?
    private var extObserver: NSKeyValueObservation?
    private var registeredViews: [ObjectIdentifier: WeakView] = [:]
    private var configuredPlayers = NSHashTable<AVPlayer>.weakObjects()
    private var observersInstalled = false
    private var lifecycleTokens: [NSObjectProtocol] = []
    private var autoShortcutAttemptedForConnection = false
    private var lastAutoShortcutAt: Date = .distantPast
    private var shouldResumeAfterShortcut = false
    private var autoShortcutTask: Task<Void, Never>?
    private var disconnectResetTask: Task<Void, Never>?

    private struct WeakView {
        weak var view: PlayerLayerUIView?
    }

    private init() {
        refreshExternalScreenState()
    }

    func installLifecycleObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        refreshExternalScreenState()
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            UIScreen.didConnectNotification,
            UIScreen.didDisconnectNotification,
            UIScene.willConnectNotification,
            UIScene.didDisconnectNotification,
        ]
        for name in names {
            lifecycleTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshExternalScreenState() }
            })
        }
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleWillResignActive() }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshExternalScreenState()
                self?.handleWillEnterForeground()
            }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleDidEnterBackground() }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshExternalScreenState()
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

    func refreshExternalScreenState() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let mainScreen = Platform.activeWindowScene?.screen
        let extraScene = scenes.contains { s in
            s.session.role == .windowExternalDisplayNonInteractive || (mainScreen != nil && s.screen !== mainScreen)
        }
        let screens = UIScreen.screens
        screenCount = screens.count
        hasExternalScreen = screens.count > 1 || extraScene || accessoryAvailable || accessoryPresented
        isExternalScreenMirrored = screens.contains { $0.mirrored != nil }
        scheduleDisconnectResetIfNeeded()
        if hasExternalScreen {
            scheduleAutoAirPlayCheckIfNeeded()
        }
    }

    private var wantsSystemExternalPlayback: Bool {
        AppSettings.shared.externalDisplayNativeStream
            && !externalOutputPausedByUser
            && !(accessoryPresented || externalDisplaySceneConnected)
    }

    func configure(player: AVPlayer) {
        configuredPlayers.add(player)
        player.allowsExternalPlayback = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.usesExternalPlaybackWhileExternalScreenIsActive = wantsSystemExternalPlayback
        player.externalPlaybackVideoGravity = .resizeAspect
    }

    func applySettingToAllPlayers() {
        if let np = AppModel.shared.nowPlaying?.player {
            configuredPlayers.add(np)
        }
        if let lp = activeLive?.player {
            configuredPlayers.add(lp)
        }
        let on = wantsSystemExternalPlayback
        for p in configuredPlayers.allObjects {
            p.allowsExternalPlayback = true
            p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            p.usesExternalPlaybackWhileExternalScreenIsActive = on
            p.externalPlaybackVideoGravity = .resizeAspect
        }
        syncExternalSceneVisibility()
        AppModel.shared.nowPlaying?.syncExternalDisplayFXMode()
        KeepAwake.shared.settingChanged()
        log("ext mode: native=\(AppSettings.shared.externalDisplayNativeStream) wantsSystem=\(on) extActive=\(isExternalPlaybackActive)")
    }

    func setAccessoryAvailable(_ available: Bool) {
        accessoryAvailable = available
        if available {
            externalOutputPausedByUser = false
        }
        refreshExternalScreenState()
        applySettingToAllPlayers()
        if available {
            scheduleAutoAirPlayCheckIfNeeded()
        } else {
            scheduleDisconnectResetIfNeeded()
        }
    }

    func setAccessoryPresented(_ presented: Bool) {
        accessoryPresented = presented
        if presented {
            if AppModel.shared.nowPlaying != nil || activeLive != nil {
                showCinemaRemote = true
            }
        } else if !externalDisplaySceneConnected && !externalWindowOpen {
            dimScreenForExternalPlayback = false
            showCinemaRemote = false
            externalScreenResolution = ""
        }
        refreshExternalScreenState()
        applySettingToAllPlayers()
        if presented {
            scheduleAutoAirPlayCheckIfNeeded()
        } else {
            scheduleDisconnectResetIfNeeded()
        }
    }

    func updateExternalResolution(size: CGSize, scale: CGFloat) {
        let s = scale > 0 ? scale : 1
        let w = Int((size.width * s).rounded())
        let h = Int((size.height * s).rounded())
        if w > 0 && h > 0 {
            externalScreenResolution = "\(w)×\(h)"
            scheduleAutoAirPlayCheckIfNeeded()
        }
    }

    func attachExternalScene(window: UIWindow, screen: UIScreen) {
        externalWindow = window
        externalDisplaySceneConnected = true
        externalOutputPausedByUser = false
        updateExternalResolution(size: screen.bounds.size, scale: screen.scale)
        refreshExternalScreenState()
        syncExternalSceneVisibility()
        applySettingToAllPlayers()
        if AppModel.shared.nowPlaying != nil || activeLive != nil {
            showCinemaRemote = true
        }
        scheduleAutoAirPlayCheckIfNeeded()
    }

    func detachExternalScene(window: UIWindow?) {
        if let window, let externalWindow, externalWindow !== window { return }
        externalWindow = nil
        externalDisplaySceneConnected = false
        if !accessoryPresented && !externalWindowOpen {
            externalScreenResolution = ""
            dimScreenForExternalPlayback = false
            showCinemaRemote = false
        }
        refreshExternalScreenState()
        applySettingToAllPlayers()
        scheduleDisconnectResetIfNeeded()
    }

    func syncExternalSceneVisibility() {
        let show = AppSettings.shared.externalDisplayNativeStream
            && !externalOutputPausedByUser
            && !accessoryPresented
        externalWindow?.isHidden = !show
        if !AppSettings.shared.externalDisplayNativeStream || externalOutputPausedByUser {
            dimScreenForExternalPlayback = false
            showCinemaRemote = false
        }
    }

    func register(view: PlayerLayerUIView) {
        registeredViews[ObjectIdentifier(view)] = WeakView(view: view)
        pruneViews()
        if view.enablesPiP, let p = view.boundPlayer {
            observe(player: p)
        }
    }

    func unregister(view: PlayerLayerUIView) {
        registeredViews.removeValue(forKey: ObjectIdentifier(view))
        if view.enablesPiP {
            PiPManager.shared.detachIfCurrent(view.playerLayer)
        }
    }

    func observe(player: AVPlayer?) {
        guard observedPlayer !== player else { return }
        observedPlayer = player
        extObserver = nil
        guard let player else {
            isExternalPlaybackActive = false
            return
        }
        isExternalPlaybackActive = player.isExternalPlaybackActive
        extObserver = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                self?.syncExternalPlaybackState(from: p)
            }
        }
    }

    func syncExternalPlaybackState(from player: AVPlayer) {
        let active = player.isExternalPlaybackActive
        if isExternalPlaybackActive != active {
            isExternalPlaybackActive = active
        }
        KeepAwake.shared.settingChanged()
        AppModel.shared.nowPlaying?.syncExternalDisplayFXMode()
    }

    private func pruneViews() {
        registeredViews = registeredViews.filter { $0.value.view != nil }
    }

    func handleWillResignActive() {
        if dimScreenForExternalPlayback {
            dimScreenForExternalPlayback = false
        }
        pruneViews()
        if isDedicatedExternalActive || PiPManager.shared.isStartingOrActive {
            AudioSessionManager.shared.configureAndActivate()
            return
        }
        if AppSettings.shared.backgroundAudio {
            for entry in registeredViews.values {
                entry.view?.detachIfNeeded()
            }
        }
    }

    func handleDidEnterBackground() {
        if dimScreenForExternalPlayback {
            dimScreenForExternalPlayback = false
        }
        pruneViews()
        let activeExternal = observedPlayer?.isExternalPlaybackActive == true
            || (AppModel.shared.nowPlaying?.player.isExternalPlaybackActive == true)
            || (activeLive?.player.isExternalPlaybackActive == true)

        // When system native external playback (`isExternalPlaybackActive`) is driving the display,
        // mediaserverd owns video decode and keeps playing with the screen locked and off.
        if activeExternal {
            AudioSessionManager.shared.configureAndActivate()
            HLSProxy.shared.ensureRunning()
            return
        }

        // In custom external canvas / window mode, iPadOS suspends video decode when backgrounded
        // while audio & Core Animation danmaku would keep advancing; pause cleanly and resume on unlock.
        if isCustomExternalCanvasActive || externalWindowOpen {
            if let vod = AppModel.shared.nowPlaying, vod.clock.playing || vod.player.rate != 0 {
                pausedByExternalBackgroundLock = true
                vod.pause()
            } else if let live = activeLive, live.playing || live.player.rate != 0 {
                pausedByExternalBackgroundLock = true
                live.pauseFromRemote()
            }
            return
        }

        // If PiP is starting or active, keep the primary player layer connected to PiP.
        if PiPManager.shared.isStartingOrActive {
            return
        }

        // Background audio mode: temporarily detach local AVPlayerLayer from AVPlayer so iPadOS doesn't pause audio.
        if AppSettings.shared.backgroundAudio {
            for entry in registeredViews.values {
                entry.view?.detachIfNeeded()
            }
        }
    }

    private func handleRateDidChange(_ n: Notification) {
        guard let reason = n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason,
              reason == .appBackgrounded,
              let player = n.object as? AVPlayer,
              player.rate == 0 else { return }

        if !player.isExternalPlaybackActive && (isCustomExternalCanvasActive || externalWindowOpen) {
            pausedByExternalBackgroundLock = true
            return
        }

        guard player.isExternalPlaybackActive || AppSettings.shared.backgroundAudio else { return }

        AudioSessionManager.shared.configureAndActivate()
        Task { @MainActor [weak self, weak player] in
            guard let self, let player else { return }
            if let vod = AppModel.shared.nowPlaying, vod.player === player {
                player.playImmediately(atRate: vod.rate)
            } else if let live = self.activeLive, live.player === player {
                player.play()
            }
        }
    }

    func handleWillEnterForeground() {
        pruneViews()
        for entry in registeredViews.values {
            entry.view?.reattachIfNeeded()
        }
        if pausedByExternalBackgroundLock {
            pausedByExternalBackgroundLock = false
            for entry in registeredViews.values {
                entry.view?.rebindExternalLayerIfNeeded()
            }
            if let vod = AppModel.shared.nowPlaying {
                vod.play()
            } else if let live = activeLive {
                live.playFromRemote()
            }
        }
        HLSProxy.shared.ensureRunning()
        AudioSessionManager.shared.refreshRouteInfo()
        scheduleAutoAirPlayCheckIfNeeded()
    }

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
        guard !accessoryAvailable && !externalDisplaySceneConnected && !accessoryPresented && !externalWindowOpen && screenCount <= 1 else {
            return
        }
        disconnectResetTask?.cancel()
        disconnectResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            guard !self.accessoryAvailable && !self.externalDisplaySceneConnected && !self.accessoryPresented && !self.externalWindowOpen && self.screenCount <= 1 else {
                return
            }
            self.autoShortcutAttemptedForConnection = false
            AudioSessionManager.shared.clearLastExternalHardwarePort()
        }
    }

    func runAirPlayShortcut(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        shouldResumeAfterShortcut = (AppModel.shared.nowPlaying?.clock.playing == true) || (activeLive?.playing == true)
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
        AudioSessionManager.shared.refreshRouteInfo()
        if shouldResumeAfterShortcut {
            shouldResumeAfterShortcut = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                if let vod = AppModel.shared.nowPlaying {
                    vod.play()
                } else if let live = self.activeLive {
                    live.playFromRemote()
                }
                AudioSessionManager.shared.refreshRouteInfo()
            }
        }
    }
}

/// Manages Picture-in-Picture on the primary video or live AVPlayerLayer.
@MainActor
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()

    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false
    @Published private(set) var isStarting = false

    var isStartingOrActive: Bool { isActive || isStarting }

    private var pip: AVPictureInPictureController?
    private weak var currentLayer: AVPlayerLayer?
    private var possibleObs: NSKeyValueObservation?
    private var activeObs: NSKeyValueObservation?

    func attach(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if currentLayer === layer, pip != nil {
            pip?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
            return
        }
        currentLayer = layer
        possibleObs = nil
        activeObs = nil
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
        pip = controller
        isPossible = controller?.isPictureInPicturePossible ?? false
        isActive = controller?.isPictureInPictureActive ?? false
        possibleObs = controller?.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] c, _ in
            let v = c.isPictureInPicturePossible
            Task { @MainActor in self?.isPossible = v }
        }
        activeObs = controller?.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] c, _ in
            let v = c.isPictureInPictureActive
            Task { @MainActor in
                self?.isActive = v
                if v { self?.isStarting = false }
            }
        }
    }

    func updateAutoPiP() {
        pip?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
    }

    func detachIfCurrent(_ layer: AVPlayerLayer) {
        guard currentLayer === layer, !isStartingOrActive else { return }
        currentLayer = nil
        possibleObs = nil
        activeObs = nil
        pip = nil
        isPossible = false
        isActive = false
    }

    func toggle() {
        guard let pip else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            AudioSessionManager.shared.configureAndActivate()
            isStarting = true
            pip.startPictureInPicture()
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isStarting = true
            AudioSessionManager.shared.configureAndActivate()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = true
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = false
            log("PiP failed to start: \(error)")
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = false
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            AppModel.shared.expandNowPlaying()
            completionHandler(true)
        }
    }
}

/// Updates lock screen / Control Center / AirPods metadata and handles remote transport commands.
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private var installed = false
    private var lastArtworkURL: URL?
    private var lastArtwork: MPMediaItemArtwork?

    private init() {}

    func ensureCommandsInstalled() {
        guard !installed else { return }
        installed = true
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.isEnabled = true
        cc.playCommand.addTarget { _ in
            Task { @MainActor in
                if let live = ExternalDisplayManager.shared.activeLive { live.playFromRemote() }
                else { AppModel.shared.nowPlaying?.play() }
            }
            return .success
        }
        cc.pauseCommand.isEnabled = true
        cc.pauseCommand.addTarget { _ in
            Task { @MainActor in
                ExternalDisplayManager.shared.clearExternalBackgroundPauseFlag()
                if let live = ExternalDisplayManager.shared.activeLive { live.pauseFromRemote() }
                else { AppModel.shared.nowPlaying?.pause() }
            }
            return .success
        }
        cc.togglePlayPauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in
                if let live = ExternalDisplayManager.shared.activeLive { live.togglePlay() }
                else { AppModel.shared.nowPlaying?.togglePlay() }
            }
            return .success
        }
        cc.nextTrackCommand.isEnabled = true
        cc.nextTrackCommand.addTarget { _ in
            Task { @MainActor in AppModel.shared.playNext() }
            return .success
        }
        cc.previousTrackCommand.isEnabled = true
        cc.previousTrackCommand.addTarget { _ in
            Task { @MainActor in AppModel.shared.playPrevious() }
            return .success
        }
        cc.skipForwardCommand.isEnabled = true
        cc.skipForwardCommand.preferredIntervals = [15]
        cc.skipForwardCommand.addTarget { e in
            let secs = (e as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in AppModel.shared.nowPlaying?.seek(by: secs) }
            return .success
        }
        cc.skipBackwardCommand.isEnabled = true
        cc.skipBackwardCommand.preferredIntervals = [15]
        cc.skipBackwardCommand.addTarget { e in
            let secs = (e as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in AppModel.shared.nowPlaying?.seek(by: -secs) }
            return .success
        }
        cc.changePlaybackPositionCommand.isEnabled = true
        cc.changePlaybackPositionCommand.addTarget { e in
            guard let ev = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in AppModel.shared.nowPlaying?.seek(to: ev.positionTime) }
            return .success
        }
    }

    func update(title: String, artist: String, duration: Double, elapsed: Double, rate: Float, artworkURL: URL?, isLive: Bool = false) {
        ensureCommandsInstalled()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? "BiliMac" : title,
            MPMediaItemPropertyArtist: artist.isEmpty ? "bilibili" : artist,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyIsLiveStream: isLive,
        ]
        if !isLive, duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, elapsed)
        }
        if let artworkURL {
            if artworkURL == lastArtworkURL, let lastArtwork {
                info[MPMediaItemPropertyArtwork] = lastArtwork
            } else if let cached = ImageCache.shared.cached(artworkURL) {
                let art = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
                lastArtworkURL = artworkURL
                lastArtwork = art
                info[MPMediaItemPropertyArtwork] = art
            } else {
                Task {
                    guard let img = await ImageCache.shared.load(artworkURL) else { return }
                    let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                    self.lastArtworkURL = artworkURL
                    self.lastArtwork = art
                    var cur = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                    cur[MPMediaItemPropertyArtwork] = art
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = cur
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

final class TouchExpandedRoutePickerView: AVRoutePickerView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews {
            if subview is UIControl {
                subview.frame = bounds
            } else {
                for inner in subview.subviews where inner is UIControl {
                    inner.frame = subview.bounds
                }
            }
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point)
    }
}

/// System AirPlay / external route picker button styled for the dark player bar.
struct AirPlayRouteButton: UIViewRepresentable {
    var tint: Color = .white
    var activeTint: Color = Theme.pink
    var prioritizesVideoDevices: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = TouchExpandedRoutePickerView()
        v.prioritizesVideoDevices = prioritizesVideoDevices
        v.tintColor = UIColor(tint)
        v.activeTintColor = UIColor(activeTint)
        v.delegate = context.coordinator
        context.coordinator.lastTint = tint
        context.coordinator.lastActiveTint = activeTint
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {
        if v.prioritizesVideoDevices != prioritizesVideoDevices {
            v.prioritizesVideoDevices = prioritizesVideoDevices
        }
        if context.coordinator.lastTint != tint {
            v.tintColor = UIColor(tint)
            context.coordinator.lastTint = tint
        }
        if context.coordinator.lastActiveTint != activeTint {
            v.activeTintColor = UIColor(activeTint)
            context.coordinator.lastActiveTint = activeTint
        }
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var lastTint: Color?
        var lastActiveTint: Color?

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in AudioSessionManager.shared.refreshRouteInfo() }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in AudioSessionManager.shared.refreshRouteInfo() }
        }
    }
}

final class FullAreaAirPlayContainer: UIView {
    let routePicker = TouchExpandedRoutePickerView()
    let hitButton = UIButton(type: .custom)
    var onPressChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        routePicker.tintColor = .clear
        routePicker.activeTintColor = .clear
        routePicker.alpha = 0.02
        routePicker.isHidden = false
        routePicker.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        routePicker.frame = bounds
        addSubview(routePicker)

        hitButton.backgroundColor = .clear
        hitButton.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hitButton.frame = bounds
        hitButton.addTarget(self, action: #selector(onTouchDown), for: [.touchDown, .touchDragEnter])
        hitButton.addTarget(self, action: #selector(onTouchCancel), for: [.touchUpOutside, .touchCancel, .touchDragExit])
        hitButton.addTarget(self, action: #selector(onTouchUpInside), for: .touchUpInside)
        addSubview(hitButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        routePicker.frame = bounds
        hitButton.frame = bounds
        hitButton.isHidden = (Self.findControl(in: routePicker) == nil)
    }

    @objc private func onTouchDown() {
        onPressChanged?(true)
    }

    @objc private func onTouchCancel() {
        onPressChanged?(false)
    }

    @objc private func onTouchUpInside() {
        onPressChanged?(false)
        guard let control = Self.findControl(in: routePicker) else { return }
        let events = control.allControlEvents
        if events.contains(.touchUpInside) {
            control.sendActions(for: .touchUpInside)
        } else if events.contains(.primaryActionTriggered) {
            control.sendActions(for: .primaryActionTriggered)
        } else if events.contains(.touchDown) {
            control.sendActions(for: .touchDown)
        } else {
            control.sendActions(for: .touchUpInside)
        }
    }

    private static func findButton(in view: UIView) -> UIButton? {
        if let b = view as? UIButton { return b }
        for sub in view.subviews {
            if let found = findButton(in: sub) { return found }
        }
        return nil
    }

    private static func findAnyControl(in view: UIView) -> UIControl? {
        if let c = view as? UIControl { return c }
        for sub in view.subviews {
            if let found = findAnyControl(in: sub) { return found }
        }
        return nil
    }

    private static func findControl(in view: UIView) -> UIControl? {
        findButton(in: view) ?? findAnyControl(in: view)
    }
}

struct AirPlayFullAreaTrigger: UIViewRepresentable {
    var prioritizesVideoDevices: Bool = false
    @Binding var isPressed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> FullAreaAirPlayContainer {
        let v = FullAreaAirPlayContainer()
        v.routePicker.prioritizesVideoDevices = prioritizesVideoDevices
        v.routePicker.delegate = context.coordinator
        v.onPressChanged = { pressed in
            context.coordinator.setPressed(pressed)
        }
        return v
    }

    func updateUIView(_ v: FullAreaAirPlayContainer, context: Context) {
        context.coordinator.parent = self
        if v.routePicker.prioritizesVideoDevices != prioritizesVideoDevices {
            v.routePicker.prioritizesVideoDevices = prioritizesVideoDevices
        }
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var parent: AirPlayFullAreaTrigger

        init(parent: AirPlayFullAreaTrigger) {
            self.parent = parent
        }

        func setPressed(_ pressed: Bool) {
            Task { @MainActor in
                if parent.isPressed != pressed {
                    parent.isPressed = pressed
                }
            }
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                parent.isPressed = false
                AudioSessionManager.shared.refreshRouteInfo()
            }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                parent.isPressed = false
                AudioSessionManager.shared.refreshRouteInfo()
            }
        }
    }
}

/// Compact Audio AirPlay route indicator + picker + 1-tap per-display HomePod Shortcut trigger for Cinema Remote.
private struct CinemaAudioRouteBar: View {
    @ObservedObject private var audio = AudioSessionManager.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var pressed = false

    var body: some View {
        let outputLabel = audio.currentOutputName.isEmpty ? L("隔空播放音频") : audio.currentOutputName
        let matched = extDisplay.matchingAudioProfile()
        let shortcutName = matched?.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetName = matched?.targetSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let oneTapLabel = targetName.isEmpty ? shortcutName : targetName

        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "airplayaudio")
                    .font(.system(size: 14, weight: .semibold))
                Text(outputLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(0.65)
            }
            .foregroundStyle(audio.isAirPlayAudioActive ? Theme.pink : .white)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                audio.isAirPlayAudioActive
                    ? Theme.pink.opacity(pressed ? 0.30 : 0.18)
                    : .white.opacity(pressed ? 0.25 : 0.13),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    audio.isAirPlayAudioActive ? Theme.pink.opacity(0.55) : .white.opacity(0.20),
                    lineWidth: 1
                )
            )
            .allowsHitTesting(false)
            .scaleEffect(pressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: pressed)
            .overlay {
                AirPlayFullAreaTrigger(prioritizesVideoDevices: false, isPressed: $pressed)
            }
            .clipShape(Capsule())

            if let matched, !shortcutName.isEmpty, !extDisplay.isAlreadyRouted(to: matched) {
                Button {
                    extDisplay.runAirPlayShortcut(named: shortcutName)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "homepod.fill").font(.system(size: 12.5, weight: .semibold))
                        Text(Lf("连 %@", oneTapLabel)).font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(Theme.pink, in: Capsule())
                }
                .buttonStyle(.pressable)
            }
        }
    }
}

/// Shown over the local video surface when native external-display video output is active.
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
                        extDisplay.showCinemaRemote = true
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
                        extDisplay.dimScreenForExternalPlayback = true
                    } label: {
                        Label(L("息屏防误触"), systemImage: "moon.stars.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    if extDisplay.hasDedicatedExternalCapability {
                        Button {
                            extDisplay.externalOutputPausedByUser = true
                            extDisplay.syncExternalSceneVisibility()
                            extDisplay.applySettingToAllPlayers()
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

/// Registers iPadOS 27 `ExternalNonInteractiveAccessory` so wired HDMI / AirPlay non-interactive displays
/// receive pure full-screen video directly without mirroring the local UI.
struct ExternalDisplayAccessoryModifier: ViewModifier {
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @ObservedObject private var settings = AppSettings.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            let enabled = Binding<Bool>(
                get: { settings.externalDisplayNativeStream && !extDisplay.externalOutputPausedByUser },
                set: { on in
                    extDisplay.externalOutputPausedByUser = !on
                    extDisplay.syncExternalSceneVisibility()
                    extDisplay.applySettingToAllPlayers()
                }
            )
            content.sceneAccessory {
                ExternalNonInteractiveAccessory(isEnabled: enabled) {
                    ExternalScreenCanvasView()
                        .onAppear { extDisplay.setAccessoryPresented(true) }
                        .onDisappear { extDisplay.setAccessoryPresented(false) }
                }
                .onAvailabilityChange { available in
                    extDisplay.setAccessoryAvailable(available)
                }
            }
        } else {
            content
        }
    }
}

/// UIKit scene delegate for dedicated non-interactive external display video output (fallback on iPadOS 18–26).
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene,
              session.role == .windowExternalDisplayNonInteractive else { return }
        let win = UIWindow(windowScene: windowScene)
        win.backgroundColor = .black
        let host = UIHostingController(rootView: ExternalScreenCanvasView())
        host.view.backgroundColor = .black
        win.rootViewController = host
        win.isHidden = !AppSettings.shared.externalDisplayNativeStream
        self.window = win
        Task { @MainActor in
            ExternalDisplayManager.shared.attachExternalScene(window: win, screen: windowScene.screen)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        let old = window
        window = nil
        Task { @MainActor in
            ExternalDisplayManager.shared.detachExternalScene(window: old)
        }
    }
}

/// Pure edge-to-edge video canvas rendered on the connected external monitor.
struct ExternalScreenCanvasView: View {
    @ObservedObject private var app = AppModel.shared
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black.ignoresSafeArea()
                if let controller = app.nowPlaying {
                    PlayerPicture(controller: controller, mode: .screenFull, enablesPiP: false, isExternalDisplayLayer: true)
                        .ignoresSafeArea()
                    if settings.danmakuOn {
                        DanmakuOverlay(controller: controller, topInset: 24, bottomInset: 24)
                    }
                    if settings.showStats {
                        StatsPanel(controller: controller, closable: false)
                            .padding(28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(false)
                    }
                } else if let live = extDisplay.activeLive {
                    VideoLayer(player: live.player, enablesPiP: false, isExternalDisplayLayer: true)
                        .ignoresSafeArea()
                    if settings.danmakuOn {
                        LiveDanmakuCanvas(layer: live.danmakuLayer)
                    }
                } else {
                    VStack(spacing: 14) {
                        LogoMark(size: 72)
                        Text(L("BiliMac 外接影院已连接"))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                        if !extDisplay.externalScreenResolution.isEmpty {
                            Text(extDisplay.externalScreenResolution)
                                .font(Theme.mono)
                                .foregroundStyle(.white.opacity(0.82))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        Text(L("在 iPad 上播放任意视频或直播即可全屏独立输出"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(32)
                }
            }
            .onAppear { extDisplay.updateExternalResolution(size: g.size, scale: displayScale) }
            .onChange(of: g.size) { _, sz in extDisplay.updateExternalResolution(size: sz, scale: displayScale) }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

/// Native hardware / AirPlay 2 (HomePod) volume slider backed directly by `MPVolumeView`.
private final class CinemaMPVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let h: CGFloat = 32
        return CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for sub in subviews {
            if let slider = sub as? UISlider {
                slider.minimumTrackTintColor = UIColor(Theme.pink)
                slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.24)
            } else if sub is UIButton {
                sub.isHidden = true
            }
        }
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = CinemaMPVolumeView(frame: .zero)
        v.showsVolumeSlider = true
        v.overrideUserInterfaceStyle = .dark
        v.tintColor = UIColor(Theme.pink)
        v.backgroundColor = .clear
        v.clipsToBounds = false
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        uiView.tintColor = UIColor(Theme.pink)
    }
}

/// Netflix-style full-screen large-control remote shown on the iPad while outputting pure video externally.
struct ExternalCinemaRemoteView: View {
    @ObservedObject private var app = AppModel.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared

    var body: some View {
        let artworkURL: URL? = app.nowPlaying != nil
            ? (app.nowCard?.cover ?? app.nowDetail?.cover)
            : (extDisplay.activeLive?.info?.cover ?? extDisplay.activeLive?.info?.face)

        GeometryReader { g in
            let landscape = g.size.width > g.size.height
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
                    topBar(compact: g.size.width < 820)
                    Spacer(minLength: 10)
                    if let vod = app.nowPlaying {
                        CinemaVODRemoteBody(controller: vod, artworkURL: artworkURL, landscape: landscape, availableHeight: g.size.height)
                    } else if let live = extDisplay.activeLive {
                        CinemaLiveRemoteBody(live: live, artworkURL: artworkURL, landscape: landscape, availableHeight: g.size.height)
                    }
                    Spacer(minLength: 12)
                }
                .padding(.horizontal, landscape ? 36 : 24)
                .padding(.vertical, landscape ? 18 : 22)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func topBar(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                extDisplay.showCinemaRemote = false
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
                HStack(spacing: 8) {
                    Circle().fill(Theme.pink).frame(width: 8, height: 8)
                    Text(L("正在外接显示器播放")).font(.system(size: 13, weight: .bold))
                    let badge = [extDisplay.externalScreenResolution, app.nowPlaying?.badge ?? extDisplay.activeLive?.qualityLabel ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !badge.isEmpty {
                        Text(badge).font(Theme.mono).foregroundStyle(.white.opacity(0.75))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(.white.opacity(0.1), in: Capsule())
                Spacer(minLength: 6)
            }

            Button {
                extDisplay.dimScreenForExternalPlayback = true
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

            if extDisplay.hasDedicatedExternalCapability {
                Button {
                    extDisplay.externalOutputPausedByUser = true
                    extDisplay.syncExternalSceneVisibility()
                    extDisplay.applySettingToAllPlayers()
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
    @ObservedObject private var audio = AudioSessionManager.shared
    let artworkURL: URL?
    let landscape: Bool
    let availableHeight: CGFloat
    @State private var scrubFraction: Double?
    @State private var showEnhancements = false

    init(controller: PlayerController, artworkURL: URL?, landscape: Bool, availableHeight: CGFloat) {
        self.controller = controller
        self.clock = controller.clock
        self.artworkURL = artworkURL
        self.landscape = landscape
        self.availableHeight = availableHeight
    }

    var body: some View {
        Group {
            if landscape {
                HStack(alignment: .center, spacing: 36) {
                    posterAndMeta(maxCoverWidth: 360)
                        .frame(maxWidth: 380)
                    VStack(spacing: 18) {
                        scrubberView
                        transportControls
                        volumeBar
                        CinemaAudioRouteBar()
                        bottomPills
                    }
                    .frame(maxWidth: 560)
                }
                .frame(maxWidth: .infinity)
            } else {
                let compactHeight = availableHeight < 820
                VStack(spacing: compactHeight ? 14 : 22) {
                    posterAndMeta(maxCoverWidth: compactHeight ? 280 : 400)
                        .frame(maxWidth: 560)
                    scrubberView
                        .frame(maxWidth: 600)
                    transportControls
                    volumeBar
                    CinemaAudioRouteBar()
                    bottomPills
                }
            }
        }
        .onAppear { ensureFullPlayerGainIfNeeded() }
        .onChange(of: audio.currentOutputName) { _, _ in ensureFullPlayerGainIfNeeded() }
    }

    private func ensureFullPlayerGainIfNeeded() {
        if !controller.player.isMuted && controller.player.volume < 0.99 {
            controller.setVolume(1.0)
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
        HStack(spacing: landscape ? 36 : 34) {
            Button { controller.seek(by: -15) } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.pressable)

            Button { controller.togglePlay() } label: {
                Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 88, height: 88)
                    .background(Theme.pink, in: Circle())
                    .shadow(color: Theme.pink.opacity(0.45), radius: 18, y: 6)
            }
            .buttonStyle(.pressable)

            Button { controller.seek(by: 15) } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.pressable)
        }
    }

    private var volumeBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.selection()
                controller.toggleMute()
            } label: {
                let muted = controller.player.isMuted || audio.outputVolume <= 0.001
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.75))
                    .touchHitTarget(36)
            }
            .buttonStyle(.pressable)
            SystemVolumeSlider()
                .frame(height: 36)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: 460)
    }

    private var bottomPills: some View {
        ViewThatFits(in: .horizontal) {
            bottomPillsRow
            ScrollView(.horizontal, showsIndicators: false) {
                bottomPillsRow
            }
        }
    }

    private var bottomPillsRow: some View {
        HStack(spacing: 10) {
            Button { settings.danmakuOn.toggle() } label: {
                remotePill(icon: settings.danmakuOn ? "text.bubble.fill" : "text.bubble",
                           text: settings.danmakuOn ? L("弹幕 开") : L("弹幕 关"),
                           active: settings.danmakuOn)
            }
            .buttonStyle(.pressable)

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

            Button {
                showEnhancements = true
            } label: {
                let anyOn = settings.superResolution || settings.danmakuAvoidPeople || settings.audioLoudness || settings.audioVoice || settings.showStats
                remotePill(icon: "sparkles", text: L("增强"), active: anyOn)
            }
            .buttonStyle(.pressable)
            .popover(isPresented: $showEnhancements, arrowEdge: .bottom) {
                EnhancementPanel(controller: controller, showStatsRow: true)
                    .environment(\.colorScheme, .dark)
                    .presentationCompactAdaptation(.popover)
            }

            Button { app.playPrevious() } label: {
                remotePill(icon: "backward.end.fill", text: L("上一个"), active: false)
            }
            .buttonStyle(.pressable)

            Button { app.playNext() } label: {
                remotePill(icon: "forward.end.fill", text: L("下一个"), active: false)
            }
            .buttonStyle(.pressable)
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
    }

    @ViewBuilder
    private func menuToggle(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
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
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var audio = AudioSessionManager.shared
    let artworkURL: URL?
    let landscape: Bool
    let availableHeight: CGFloat

    var body: some View {
        Group {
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
        .onAppear { ensureFullPlayerGainIfNeeded() }
        .onChange(of: audio.currentOutputName) { _, _ in ensureFullPlayerGainIfNeeded() }
    }

    private func ensureFullPlayerGainIfNeeded() {
        if !live.player.isMuted && live.player.volume < 0.99 {
            live.setVolume(1.0)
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
        HStack(spacing: 10) {
            Button {
                Haptics.selection()
                live.toggleMute()
            } label: {
                let muted = live.player.isMuted || audio.outputVolume <= 0.001
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.75))
                    .touchHitTarget(36)
            }
            .buttonStyle(.pressable)
            SystemVolumeSlider()
                .frame(height: 36)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: 460)
    }

    private var livePills: some View {
        HStack(spacing: 12) {
            Button { settings.danmakuOn.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                    Text(settings.danmakuOn ? L("弹幕 开") : L("弹幕 关"))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(settings.danmakuOn ? Theme.pink : .white)
                .padding(.horizontal, 14).frame(height: 40)
                .background(.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.pressable)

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

/// Dedicated borderless video window for iPadOS Stage Manager / Extended Display monitors.
struct ExternalPlayerWindowView: View {
    @ObservedObject private var app = AppModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    @State private var showHUD = true
    @State private var hideTask: Task<Void, Never>?

    private func closeAndReturnToMain() {
        hideTask?.cancel()
        extDisplay.externalWindowOpen = false
        extDisplay.showCinemaRemote = false
        openWindow(id: "main")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            dismiss()
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller = app.nowPlaying {
                PlayerPicture(controller: controller, mode: .screenFull, enablesPiP: false, isExternalDisplayLayer: true)
                    .ignoresSafeArea()
                if settings.danmakuOn {
                    DanmakuOverlay(controller: controller, topInset: 16, bottomInset: 64)
                }
                hudOverlay(vod: controller, live: nil)
            } else if let live = extDisplay.activeLive {
                VideoLayer(player: live.player, enablesPiP: false, isExternalDisplayLayer: true)
                    .ignoresSafeArea()
                if settings.danmakuOn {
                    LiveDanmakuCanvas(layer: live.danmakuLayer)
                }
                hudOverlay(vod: nil, live: live)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "tv.and.mediabox")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                    Text(L("正在等待播放视频"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                    PillButton(title: L("关闭窗口"), filled: true, tint: .white) { closeAndReturnToMain() }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { revealHUD() }
        .onAppear {
            extDisplay.externalWindowOpen = true
            if app.nowPlaying != nil || extDisplay.activeLive != nil {
                extDisplay.showCinemaRemote = true
            }
            AudioSessionManager.shared.configureAndActivate()
            revealHUD()
        }
        .onDisappear {
            hideTask?.cancel()
            extDisplay.externalWindowOpen = false
            if !extDisplay.accessoryPresented && !extDisplay.externalDisplaySceneConnected {
                extDisplay.showCinemaRemote = false
            }
        }
    }

    private func revealHUD() {
        withAnimation(.easeOut(duration: 0.2)) { showHUD.toggle() }
        hideTask?.cancel()
        guard showHUD else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { showHUD = false }
        }
    }

    private func hudOverlay(vod: PlayerController?, live: LiveController?) -> some View {
        VStack {
            HStack {
                Spacer()
                Button { closeAndReturnToMain() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                        Text(L("关闭外接窗口"))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .touchHitTarget(44)
                }
                .buttonStyle(.pressable)
            }
            .padding(18)
            Spacer()
            if let vod {
                HStack(spacing: 16) {
                    Button { vod.seek(by: -15) } label: {
                        Image(systemName: "gobackward.15").font(.system(size: 18, weight: .semibold)).touchHitTarget(44)
                    }
                    Button { vod.togglePlay() } label: {
                        Image(systemName: vod.clock.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .touchHitTarget(44)
                    }
                    Button { vod.seek(by: 15) } label: {
                        Image(systemName: "goforward.15").font(.system(size: 18, weight: .semibold)).touchHitTarget(44)
                    }
                    Spacer()
                    AirPlayRouteButton()
                        .frame(width: 44, height: 44)
                    Button { settings.danmakuOn.toggle() } label: {
                        Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                            .foregroundStyle(settings.danmakuOn ? Theme.pink : .white)
                            .touchHitTarget(44)
                    }
                }
                .buttonStyle(.pressable)
                .foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(20)
            } else if let live {
                HStack(spacing: 16) {
                    Button { live.togglePlay() } label: {
                        Image(systemName: live.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .touchHitTarget(44)
                    }
                    Spacer()
                    AirPlayRouteButton()
                        .frame(width: 44, height: 44)
                    Button { settings.danmakuOn.toggle() } label: {
                        Image(systemName: settings.danmakuOn ? "text.bubble.fill" : "text.bubble")
                            .foregroundStyle(settings.danmakuOn ? Theme.pink : .white)
                            .touchHitTarget(44)
                    }
                }
                .buttonStyle(.pressable)
                .foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(20)
            }
        }
        .opacity(showHUD ? 1 : 0)
        .allowsHitTesting(showHUD)
    }
}
#endif
