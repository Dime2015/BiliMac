#if os(iOS)
import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit
#if canImport(BiliMacState)
import BiliMacState
#endif

// MARK: - Safe Non-Subclassed MPVolumeView Host Container

/// Plain `UIView` container that owns a standard `MPVolumeView` child.
/// Zero `MPVolumeView` subclassing, zero `willRemoveSubview` overrides, zero KVO on private subviews,
/// and zero `[weak self]` closures during `dealloc` (eliminating objc_initWeak crashes on view teardown).
@MainActor
final class VolumeSliderHostView: UIView {
    let isVisibleHost: Bool
    private var mpVolumeView: MPVolumeView?
    private weak var cachedSlider: UISlider?
    private var mountedEpoch: UInt64 = 0
    private var pendingEpoch: UInt64?

    init(isVisibleHost: Bool) {
        self.isVisibleHost = isVisibleHost
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = isVisibleHost ? false : true
        rebuildVolumeView(epoch: VolumeRouteCoordinator.shared.state.routeEpoch)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, isVisibleHost {
            VolumeRouteCoordinator.shared.unregisterVisibleHost(self)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, isVisibleHost {
            VolumeRouteCoordinator.shared.registerVisibleHost(self)
        }
    }

    /// Rebuilds the internal `MPVolumeView` cleanly when `routeEpoch` advances so repeated AirPlay switches
    /// never leave a stale `MPVolumeController` endpoint binding. Defers swap if user is actively dragging.
    func syncEpoch(_ epoch: UInt64) {
        guard epoch != mountedEpoch else { return }
        if cachedSlider?.isTracking == true {
            pendingEpoch = epoch
            return
        }
        rebuildVolumeView(epoch: epoch)
    }

    private func rebuildVolumeView(epoch: UInt64) {
        mountedEpoch = epoch
        pendingEpoch = nil
        cachedSlider = nil
        mpVolumeView?.removeFromSuperview()

        let v = MPVolumeView(frame: bounds)
        v.showsVolumeSlider = true
        v.overrideUserInterfaceStyle = .dark
        v.tintColor = UIColor(Theme.pink)
        v.backgroundColor = .clear
        v.clipsToBounds = false
        v.alpha = 1.0 // Never 0: preserves live MediaPlayer volume controller sync.
        addSubview(v)
        mpVolumeView = v
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let v = mpVolumeView else { return }
        if isVisibleHost {
            let h: CGFloat = 32
            v.frame = CGRect(x: 0, y: (bounds.height - h) / 2, width: max(bounds.width, 1), height: h)
        } else {
            v.frame = bounds
        }
        styleSubviews(of: v)
        if window != nil {
            VolumeRouteCoordinator.shared.hostDidLayout(self)
        }
    }

    func activeSlider() -> UISlider? {
        if let s = cachedSlider, s.isDescendant(of: self) {
            return s
        }
        guard let v = mpVolumeView else { return nil }
        let found = Self.findSlider(in: v)
        cachedSlider = found
        attachTrackingEndTargetIfNeeded(found)
        return found
    }

    var isHardwareSliderOperable: Bool {
        guard window != nil, let s = activeSlider() else { return false }
        guard !s.isHidden, s.isEnabled, s.alpha >= 0.05 else { return false }
        var cur: UIView? = s.superview
        while let node = cur, node !== self {
            if node.isHidden || node.alpha < 0.05 { return false }
            cur = node.superview
        }
        return true
    }

    private func attachTrackingEndTargetIfNeeded(_ slider: UISlider?) {
        guard let slider else { return }
        slider.removeTarget(self, action: #selector(handleSliderTrackingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        slider.addTarget(self, action: #selector(handleSliderTrackingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    @objc private func handleSliderTrackingEnded() {
        guard let pending = pendingEpoch, pending != mountedEpoch else { return }
        rebuildVolumeView(epoch: pending)
    }

    private func styleSubviews(of root: UIView) {
        for sub in root.subviews {
            if let slider = sub as? UISlider {
                let isNew = (cachedSlider !== slider)
                cachedSlider = slider
                slider.minimumTrackTintColor = UIColor(Theme.pink)
                slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.24)
                if isNew {
                    attachTrackingEndTargetIfNeeded(slider)
                }
            } else if sub is UIButton {
                sub.isHidden = true
                sub.isUserInteractionEnabled = false
            } else {
                styleSubviews(of: sub)
            }
        }
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        if let s = view as? UISlider { return s }
        for sub in view.subviews {
            if let found = findSlider(in: sub) { return found }
        }
        return nil
    }
}

// MARK: - Single-Owner Volume Route Coordinator

/// Enforces `<= 1` active `MPVolumeView` across the entire iOS process, coordinates multi-hop AirPlay 2
/// handshakes cleanly without false software fallback, and replaces `Platform.SystemVolumeController`.
@MainActor
final class VolumeRouteCoordinator: ObservableObject {
    static let shared = VolumeRouteCoordinator()

    @Published private(set) var state = VolumeRouteState()

    private weak var visibleHost: VolumeSliderHostView?
    private var stealthHost: VolumeSliderHostView?
    private var detachStealthTask: Task<Void, Never>?
    private var settleProbeTask: Task<Void, Never>?
    private var lastStealthTargetVolume: Float?
    private var tokens: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        let handleWirelessChange: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in
                AudioSessionManager.shared.refreshRouteInfo()
                VolumeRouteCoordinator.shared.probeActiveHostOperability()
            }
        }
        tokens.append(nc.addObserver(forName: .MPVolumeViewWirelessRouteActiveDidChange, object: nil, queue: .main, using: handleWirelessChange))
        tokens.append(nc.addObserver(forName: .AVRouteDetectorMultipleRoutesDetectedDidChange, object: nil, queue: .main, using: handleWirelessChange))
    }

    func send(_ event: VolumeRouteEvent) {
        let effects = VolumeRouteReducer.reduce(state: &state, event: event)
        for effect in effects {
            perform(effect)
        }
    }

    func registerVisibleHost(_ host: VolumeSliderHostView) {
        visibleHost = host
        // Single MPVolumeView invariant: tear down offscreen gesture stealth host while visible slider is mounted.
        detachStealthTask?.cancel()
        detachStealthTask = nil
        stealthHost?.removeFromSuperview()
        stealthHost = nil
        lastStealthTargetVolume = nil

        host.syncEpoch(state.routeEpoch)
        DispatchQueue.main.async { [weak host] in
            guard let host, host.window != nil else { return }
            VolumeRouteCoordinator.shared.probeActiveHostOperability()
        }
    }

    func unregisterVisibleHost(_ host: VolumeSliderHostView) {
        guard visibleHost === host else { return }
        visibleHost = nil
    }

    func hostDidLayout(_ host: VolumeSliderHostView) {
        guard host === (visibleHost ?? stealthHost) else { return }
        let operable = host.isHardwareSliderOperable
        if operable != state.sliderOperable {
            DispatchQueue.main.async {
                VolumeRouteCoordinator.shared.send(.sliderOperabilityChanged(operable))
            }
        }
    }

    private func activeHost() -> VolumeSliderHostView? {
        visibleHost ?? stealthHost
    }

    func probeActiveHostOperability() {
        guard let host = activeHost() else { return }
        let operable = host.isHardwareSliderOperable
        if operable != state.sliderOperable {
            send(.sliderOperabilityChanged(operable))
        }
    }

    // MARK: Unified Swipe Volume API (Replaces Platform.SystemVolumeController)

    var isSystemVolumeAvailable: Bool {
        if let visibleHost {
            return visibleHost.isHardwareSliderOperable
        }
        if let stealthHost, stealthHost.window != nil {
            return stealthHost.isHardwareSliderOperable
        }
        return state.mode != .fixedExternalDisplay(portName: state.route.hardwareDisplayPortName)
    }

    func currentSystemVolume() -> Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    func beginSystemVolumeGesture() {
        detachStealthTask?.cancel()
        detachStealthTask = nil
        guard visibleHost == nil else { return }
        _ = ensureStealthHostAttached()
    }

    func setSystemVolume(_ value: Float) -> Bool {
        let clamped = min(max(value, 0), 1)
        let host: VolumeSliderHostView?
        let justAttached: Bool
        if let visibleHost {
            host = visibleHost
            justAttached = false
        } else {
            justAttached = (stealthHost?.superview == nil)
            host = ensureStealthHostAttached()
        }
        guard let host, let slider = host.activeSlider(), !slider.isHidden, slider.isEnabled else {
            return false
        }
        lastStealthTargetVolume = clamped
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
        if justAttached {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak host] in
                guard let host, host.window != nil,
                      let target = VolumeRouteCoordinator.shared.lastStealthTargetVolume,
                      let s = host.activeSlider() else { return }
                s.setValue(target, animated: false)
                s.sendActions(for: .valueChanged)
            }
        }
        return true
    }

    func endSystemVolumeGesture() {
        activeHost()?.activeSlider()?.sendActions(for: .touchUpInside)
        guard visibleHost == nil else { return }
        detachStealthTask?.cancel()
        detachStealthTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled, let self, self.visibleHost == nil else { return }
            self.stealthHost?.removeFromSuperview()
            self.stealthHost = nil
            self.lastStealthTargetVolume = nil
        }
    }

    @discardableResult
    private func ensureStealthHostAttached() -> VolumeSliderHostView? {
        guard visibleHost == nil else { return nil }
        guard let window = Platform.mainWindow ?? Platform.activeWindow else { return nil }
        let host = stealthHost ?? VolumeSliderHostView(isVisibleHost: false)
        stealthHost = host
        let originX = max(8, window.safeAreaInsets.left + 8)
        let originY = max(8, window.safeAreaInsets.top + 8)
        host.frame = CGRect(x: originX, y: originY, width: 44, height: 32)
        host.alpha = 0.015
        host.isUserInteractionEnabled = false
        if host.superview !== window {
            window.addSubview(host)
        }
        host.syncEpoch(state.routeEpoch)
        host.layoutIfNeeded()
        return host
    }

    // MARK: Reducer Effect Executor

    private func perform(_ effect: VolumeRouteEffect) {
        switch effect {
        case .rebuildVolumeHost(let epoch):
            if let visibleHost {
                visibleHost.syncEpoch(epoch)
            } else if let stealthHost, stealthHost.window != nil {
                stealthHost.syncEpoch(epoch)
            }
            probeActiveHostOperability()

        case .scheduleAirPlaySettleProbes(let epoch):
            settleProbeTask?.cancel()
            settleProbeTask = Task { @MainActor [weak self] in
                let delays: [Double] = [0.18, 0.45, 0.90, 1.40, 1.80]
                var elapsed = 0.0
                for target in delays {
                    let step = max(0.05, target - elapsed)
                    elapsed = target
                    try? await Task.sleep(for: .seconds(step))
                    guard !Task.isCancelled, let self, self.state.routeEpoch == epoch else { return }
                    AudioSessionManager.shared.refreshRouteInfo()
                    self.probeActiveHostOperability()
                    if self.state.sliderOperable { return }
                }
                guard !Task.isCancelled, let self, self.state.routeEpoch == epoch else { return }
                self.send(.settleTimerFired(epoch: epoch))
            }

        case .scheduleWiredSettleCheck(let epoch, let delaySeconds):
            settleProbeTask?.cancel()
            settleProbeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard !Task.isCancelled, let self, self.state.routeEpoch == epoch else { return }
                AudioSessionManager.shared.refreshRouteInfo()
                self.probeActiveHostOperability()
                if !self.state.sliderOperable {
                    self.send(.settleTimerFired(epoch: epoch))
                }
            }

        case .enforcePlayerUnityVolume:
            if let vod = AppModel.shared.nowPlaying, !vod.player.isMuted, vod.player.volume < 0.99 {
                vod.setVolume(1.0, feedback: false)
            }
            if let live = AppModel.shared.activeLive, !live.player.isMuted, live.player.volume < 0.99 {
                live.setVolume(1.0)
            }
        }
    }
}

// MARK: - SwiftUI Volume Views & AirPlay Pickers

struct SystemVolumeSlider: UIViewRepresentable {
    let routeEpoch: UInt64

    func makeUIView(context: Context) -> VolumeSliderHostView {
        VolumeSliderHostView(isVisibleHost: true)
    }

    func updateUIView(_ uiView: VolumeSliderHostView, context: Context) {
        uiView.syncEpoch(routeEpoch)
    }
}

struct AdaptiveCinemaVolumeBar: View {
    let isMuted: Bool
    let softwareVolume: Double
    let onToggleMute: () -> Void
    let onSetSoftwareVolume: (Float) -> Void
    let onHardwareVolumeActive: () -> Void

    @ObservedObject private var audio = AudioSessionManager.shared
    @ObservedObject private var coord = VolumeRouteCoordinator.shared

    var body: some View {
        let mode = coord.state.mode
        let isHardware = (mode == .hardwareControllable)
        let isFixed = {
            if case .fixedExternalDisplay = mode { return true }
            return false
        }()
        let muted = isMuted || (!isFixed ? audio.outputVolume <= 0.001 : softwareVolume <= 0.001)

        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    Haptics.selection()
                    onToggleMute()
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.75))
                        .touchHitTarget(36)
                }
                .buttonStyle(.pressable)

                ZStack {
                    // Always keep MPVolumeView mounted at alpha = 1.0 so iPadOS MediaPlayer never suspends updates.
                    SystemVolumeSlider(routeEpoch: coord.state.routeEpoch)
                        .frame(height: 36)
                        .allowsHitTesting(isHardware)

                    if case .airPlayHandshaking(let speakerName) = mode {
                        Button {
                            coord.send(.manualRetrySync)
                        } label: {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Theme.pink)
                                Text(Lf("正在同步 %@ 音量…", speakerName))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(Color(white: 0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                        }
                        .buttonStyle(.pressable)
                    } else if isFixed {
                        ThinSlider(value: Binding(
                            get: { isMuted ? 0 : softwareVolume },
                            set: { onSetSoftwareVolume(Float($0)) }
                        ))
                        .frame(height: 36)
                    }
                }
                .frame(height: 36)

                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.75))
            }

            if isFixed {
                Text(L("显示器固定音量 · 软件调节"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(maxWidth: 460)
        .onAppear {
            if coord.state.shouldForcePlayerUnityVolume {
                onHardwareVolumeActive()
            }
        }
        .onChange(of: coord.state.mode) { _, _ in
            if coord.state.shouldForcePlayerUnityVolume {
                onHardwareVolumeActive()
            }
        }
        .onChange(of: audio.currentOutputName) { _, _ in
            if coord.state.shouldForcePlayerUnityVolume {
                onHardwareVolumeActive()
            }
        }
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
            Task { @MainActor in AudioSessionManager.shared.handleRoutePickerDismissed() }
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
                AudioSessionManager.shared.handleRoutePickerDismissed()
            }
        }
    }
}

/// Compact Audio AirPlay route indicator + picker + 1-tap per-display HomePod Shortcut trigger for Cinema Remote.
struct CinemaAudioRouteBar: View {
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
#endif
