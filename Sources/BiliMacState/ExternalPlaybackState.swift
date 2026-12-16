import Foundation

// MARK: - External Display Output Finite State Machine

public struct DisplayDescriptor: Equatable, Sendable {
    public let pixelResolution: String
    public let isMirrored: Bool
    public let hardwareAudioPortName: String
    public let hasDisplayScreen: Bool

    public init(
        pixelResolution: String = "",
        isMirrored: Bool = false,
        hardwareAudioPortName: String = "",
        hasDisplayScreen: Bool = true
    ) {
        self.pixelResolution = pixelResolution
        self.isMirrored = isMirrored
        self.hardwareAudioPortName = hardwareAudioPortName
        self.hasDisplayScreen = hasDisplayScreen
    }
}

/// Filters CoreAudio `.usbAudio` port names so display speakers/mics (Studio Display, Pro Display)
/// are recognized while USB-C headphones, microphones, and DAC dongles never pose as monitors.
public enum ExternalDisplayPortClassifier {
    private static let rejectedKeywords: [String] = [
        "headphone", "headset", "earpod", "earphone", "airpod", "buds",
        "microphone", "yeti", "shure", "rode", "focusrite", "scarlett",
        "3.5mm", "3.5 mm", "耳机", "耳麦", "麦克风"
    ]

    private static let rejectedTokens: Set<String> = [
        "dac", "mic", "iem"
    ]

    public static func isLikelyDisplayUSBPort(_ portName: String) -> Bool {
        let trimmed = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        for keyword in rejectedKeywords where lower.contains(keyword) {
            return false
        }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if tokens.contains(where: { rejectedTokens.contains($0) }) {
            return false
        }
        return true
    }
}

public enum ActiveMediaSnapshot: Equatable, Sendable {
    case none
    case vod(bvid: String, cid: Int, isPlaying: Bool)
    case live(roomId: Int, isPlaying: Bool)

    public var hasMedia: Bool { self != .none }

    public var isPlaying: Bool {
        switch self {
        case .none: return false
        case .vod(_, _, let playing), .live(_, let playing): return playing
        }
    }

    public func isSamePrimaryIdentity(as other: Self) -> Bool {
        switch (self, other) {
        case (.vod(let a, _, _), .vod(let b, _, _)): return a == b
        case (.live(let a, _), .live(let b, _)): return a == b
        default: return false
        }
    }
}

public enum ExternalRouteState: Equatable, Sendable {
    /// Local iPad rendering is authoritative. `overrideByUser` is true when user tapped "切回本机".
    case local(overrideByUser: Bool)
    /// Mirrored external monitor connected with native stream enabled; awaiting AVPlayer takeover.
    case handshaking(DisplayDescriptor)
    /// Confirmed `AVPlayer.isExternalPlaybackActive == true`.
    case activeDirect(display: DisplayDescriptor?)
}

public enum CinemaRemotePresentation: Equatable, Sendable {
    case hidden
    case presented(dimmed: Bool)
    /// Explicitly dismissed by "浏览其他视频" or top pull-down; stays suppressed across background auto-next.
    case dismissedForBrowsing
}

public struct ExternalPlaybackState: Equatable, Sendable {
    public var physicalDisplay: DisplayDescriptor? = nil
    public var media: ActiveMediaSnapshot = .none
    public var playerExternalActive: Bool = false
    public var nativeStreamEnabled: Bool = true
    public var route: ExternalRouteState = .local(overrideByUser: false)
    public var remote: CinemaRemotePresentation = .hidden

    public init(
        physicalDisplay: DisplayDescriptor? = nil,
        media: ActiveMediaSnapshot = .none,
        playerExternalActive: Bool = false,
        nativeStreamEnabled: Bool = true,
        route: ExternalRouteState = .local(overrideByUser: false),
        remote: CinemaRemotePresentation = .hidden
    ) {
        self.physicalDisplay = physicalDisplay
        self.media = media
        self.playerExternalActive = playerExternalActive
        self.nativeStreamEnabled = nativeStreamEnabled
        self.route = route
        self.remote = remote
    }

    public var wantsSystemExternalPlayback: Bool {
        guard nativeStreamEnabled else { return false }
        if case .local(overrideByUser: true) = route { return false }
        return true
    }

    /// True ONLY when AVPlayer is genuinely rendering externally (never on USB-C DACs or Stage Manager desktop).
    public var isExternalDirectActive: Bool {
        if case .activeDirect = route { return true }
        return false
    }

    public var isHandshakingExternal: Bool {
        if case .handshaking = route { return true }
        return false
    }

    public var shouldSuppressLocalFXAndDanmaku: Bool {
        switch route {
        case .activeDirect, .handshaking: return true
        case .local: return false
        }
    }

    public var isCinemaRemoteVisible: Bool {
        if case .presented = remote, media.hasMedia { return true }
        return false
    }

    public var isZeroBrightnessDimActive: Bool {
        if case .presented(dimmed: true) = remote, media.hasMedia { return true }
        return false
    }

    public var hasExternalDisplaySignal: Bool {
        physicalDisplay != nil || isExternalDirectActive || playerExternalActive
    }

    public var isAnyExternalDisplayConnected: Bool {
        hasExternalDisplaySignal
    }

    public var externalScreenResolution: String {
        physicalDisplay?.pixelResolution ?? ""
    }
}

public enum ExternalPlaybackEvent: Equatable, Sendable {
    case physicalScreenChanged(DisplayDescriptor?)
    case playerExternalPlaybackChanged(Bool)
    case handshakeTimedOut
    case mediaChanged(ActiveMediaSnapshot, userInitiatedSelection: Bool)
    case nativeStreamSettingChanged(Bool)
    case userRequestedCinemaRemote
    case userDismissedCinemaRemote
    case userToggledScreenDim(Bool)
    case userSwitchedToLocalScreen
    case userResumedExternalOutput
    case appWillResignActiveOrBackground
}

public enum ExternalPlaybackEffect: Equatable, Sendable {
    case syncPlayerExternalConfig(allowSystemExternal: Bool, forceReacquire: Bool)
    case syncLocalFXSuppression(suppressed: Bool)
    case setZeroBrightnessDim(Bool)
    case evaluateDisplayAudioProfile(DisplayDescriptor)
    case armHandshakeTimeout(seconds: Double)
    case cancelHandshakeTimeout
}

public enum ExternalPlaybackReducer {
    public static func reduce(state: inout ExternalPlaybackState, event: ExternalPlaybackEvent) -> [ExternalPlaybackEffect] {
        var effects: [ExternalPlaybackEffect] = []
        let prevSuppress = state.shouldSuppressLocalFXAndDanmaku
        let prevDim = state.isZeroBrightnessDimActive

        switch event {
        case .physicalScreenChanged(let newDisplay):
            let prevDisplay = state.physicalDisplay
            state.physicalDisplay = newDisplay
            if let display = newDisplay {
                effects.append(.evaluateDisplayAudioProfile(display))
                if !state.wantsSystemExternalPlayback {
                    effects.append(.syncPlayerExternalConfig(allowSystemExternal: false, forceReacquire: false))
                } else {
                    // Never forceReacquire (false -> true bounce) on physical connect; AVPlayer is pre-armed.
                    effects.append(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: false))
                    if state.playerExternalActive {
                        state.route = .activeDirect(display: display)
                        effects.append(.cancelHandshakeTimeout)
                        if state.media.hasMedia && state.remote == .hidden {
                            state.remote = .presented(dimmed: false)
                        }
                    } else if !display.hasDisplayScreen && !display.hardwareAudioPortName.isEmpty {
                        // Single-UIScreen hardware mirror (e.g. Studio Display when iPadOS hides the second UIScreen):
                        // treat recognized monitor audio transport as active external output immediately.
                        state.route = .activeDirect(display: display)
                        effects.append(.cancelHandshakeTimeout)
                        if state.media.hasMedia && state.remote == .hidden {
                            state.remote = .presented(dimmed: false)
                        }
                    } else if display.isMirrored {
                        state.route = .handshaking(display)
                        effects.append(.armHandshakeTimeout(seconds: 2.5))
                    } else {
                        state.route = .local(overrideByUser: false)
                        effects.append(.cancelHandshakeTimeout)
                    }
                }
            } else {
                effects.append(.cancelHandshakeTimeout)
                if prevDisplay == nil && state.playerExternalActive && state.wantsSystemExternalPlayback {
                    state.route = .activeDirect(display: nil)
                } else {
                    state.route = .local(overrideByUser: false)
                    state.remote = .hidden
                }
            }

        case .playerExternalPlaybackChanged(let active):
            let wasDirect = state.isExternalDirectActive
            state.playerExternalActive = active
            if active && state.wantsSystemExternalPlayback {
                state.route = .activeDirect(display: state.physicalDisplay)
                effects.append(.cancelHandshakeTimeout)
                if !wasDirect && state.media.hasMedia && state.remote == .hidden {
                    state.remote = .presented(dimmed: false)
                }
            } else if !active {
                if case .local(overrideByUser: true) = state.route, state.nativeStreamEnabled {
                    state.route = .local(overrideByUser: true)
                    state.remote = .hidden
                } else if let display = state.physicalDisplay,
                          !display.hasDisplayScreen,
                          !display.hardwareAudioPortName.isEmpty,
                          state.wantsSystemExternalPlayback {
                    state.route = .activeDirect(display: display)
                } else {
                    state.route = .local(overrideByUser: false)
                    // Keep .dismissedForBrowsing intact across temporary item-replacement dips while media & native external stay active
                    // (including AirPlay video or single-UIScreen mirror mode where physicalDisplay may be nil).
                    if case .dismissedForBrowsing = state.remote,
                       state.media.hasMedia,
                       state.wantsSystemExternalPlayback {
                        // Intentionally keep dismissedForBrowsing
                    } else if case .presented = state.remote,
                              state.media.hasMedia,
                              state.physicalDisplay != nil,
                              state.wantsSystemExternalPlayback {
                        // Keep active or user-summoned Cinema Remote visible while external monitor remains attached.
                    } else {
                        state.remote = .hidden
                    }
                }
            }

        case .handshakeTimedOut:
            if case .handshaking = state.route, !state.playerExternalActive {
                state.route = .local(overrideByUser: false)
            }

        case .mediaChanged(let newMedia, let userInitiated):
            state.media = newMedia
            if !newMedia.hasMedia {
                state.remote = .hidden
            } else if state.isExternalDirectActive {
                switch state.remote {
                case .hidden:
                    state.remote = .presented(dimmed: false)
                case .dismissedForBrowsing:
                    if userInitiated {
                        state.remote = .presented(dimmed: false)
                    }
                case .presented:
                    if userInitiated {
                        state.remote = .presented(dimmed: false)
                    }
                }
            } else if case .presented = state.remote, userInitiated {
                state.remote = .presented(dimmed: false)
            }

        case .nativeStreamSettingChanged(let enabled):
            state.nativeStreamEnabled = enabled
            if !enabled {
                state.route = .local(overrideByUser: false)
                state.remote = .hidden
                effects.append(.cancelHandshakeTimeout)
                effects.append(.syncPlayerExternalConfig(allowSystemExternal: false, forceReacquire: false))
            } else {
                applyResumeExternal(state: &state, forceReacquireIfNeeded: false, effects: &effects)
            }

        case .userRequestedCinemaRemote:
            if state.media.hasMedia {
                state.remote = .presented(dimmed: false)
            }

        case .userDismissedCinemaRemote:
            if state.media.hasMedia && state.hasExternalDisplaySignal {
                state.remote = .dismissedForBrowsing
            } else {
                state.remote = .hidden
            }

        case .userToggledScreenDim(let dimmed):
            if dimmed, state.media.hasMedia,
               (state.isExternalDirectActive || state.physicalDisplay != nil || state.isCinemaRemoteVisible) {
                state.remote = .presented(dimmed: true)
            } else if case .presented = state.remote {
                state.remote = .presented(dimmed: false)
            }

        case .userSwitchedToLocalScreen:
            state.route = .local(overrideByUser: true)
            state.remote = .hidden
            effects.append(.cancelHandshakeTimeout)
            effects.append(.syncPlayerExternalConfig(allowSystemExternal: false, forceReacquire: false))

        case .userResumedExternalOutput:
            let wasOverride = (state.route == .local(overrideByUser: true))
            if !state.nativeStreamEnabled {
                state.nativeStreamEnabled = true
            }
            applyResumeExternal(state: &state, forceReacquireIfNeeded: wasOverride, effects: &effects)

        case .appWillResignActiveOrBackground:
            if case .presented(dimmed: true) = state.remote {
                state.remote = .presented(dimmed: false)
            }
        }

        // Enforce unbreakable invariants on every exit path.
        if !state.media.hasMedia || !state.wantsSystemExternalPlayback {
            state.remote = .hidden
        }

        let newSuppress = state.shouldSuppressLocalFXAndDanmaku
        if newSuppress != prevSuppress {
            effects.append(.syncLocalFXSuppression(suppressed: newSuppress))
        } else if case .handshakeTimedOut = event, !newSuppress {
            effects.append(.syncLocalFXSuppression(suppressed: false))
        }

        let newDim = state.isZeroBrightnessDimActive
        if newDim != prevDim {
            effects.append(.setZeroBrightnessDim(newDim))
        }

        return effects
    }

    private static func applyResumeExternal(
        state: inout ExternalPlaybackState,
        forceReacquireIfNeeded: Bool,
        effects: inout [ExternalPlaybackEffect]
    ) {
        if state.playerExternalActive {
            state.route = .activeDirect(display: state.physicalDisplay)
            effects.append(.cancelHandshakeTimeout)
            effects.append(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: forceReacquireIfNeeded))
            if state.media.hasMedia {
                state.remote = .presented(dimmed: false)
            }
        } else if let display = state.physicalDisplay, !display.hasDisplayScreen, !display.hardwareAudioPortName.isEmpty {
            state.route = .activeDirect(display: display)
            effects.append(.cancelHandshakeTimeout)
            effects.append(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: forceReacquireIfNeeded))
            if state.media.hasMedia {
                state.remote = .presented(dimmed: false)
            }
        } else if let display = state.physicalDisplay, display.isMirrored {
            state.route = .handshaking(display)
            effects.append(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: true))
            effects.append(.armHandshakeTimeout(seconds: 2.5))
        } else {
            state.route = .local(overrideByUser: false)
            effects.append(.cancelHandshakeTimeout)
            effects.append(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: forceReacquireIfNeeded))
        }
    }
}

// MARK: - Audio Route & Volume Control Finite State Machine

public enum AudioOutputKind: Equatable, Sendable {
    case builtInOrHeadphones
    case airPlay(name: String)
    case wiredDisplay(name: String)
}

public struct AudioRouteSnapshot: Equatable, Sendable {
    public let signature: String
    public let outputName: String
    public let kind: AudioOutputKind
    public let hardwareDisplayPortName: String

    public init(
        signature: String = "builtIn",
        outputName: String = "",
        kind: AudioOutputKind = .builtInOrHeadphones,
        hardwareDisplayPortName: String = ""
    ) {
        self.signature = signature
        self.outputName = outputName
        self.kind = kind
        self.hardwareDisplayPortName = hardwareDisplayPortName
    }
}

public enum VolumeControlMode: Equatable, Sendable {
    case hardwareControllable
    case airPlayHandshaking(speakerName: String)
    case fixedExternalDisplay(portName: String)
}

public struct VolumeRouteState: Equatable, Sendable {
    public var route: AudioRouteSnapshot
    public var routeEpoch: UInt64
    public var sliderOperable: Bool
    public var settleTimedOut: Bool
    public var isPickerTransitioning: Bool
    public var hasRetriedAirPlaySettle: Bool
    public var mode: VolumeControlMode

    public init(
        route: AudioRouteSnapshot = AudioRouteSnapshot(),
        routeEpoch: UInt64 = 1,
        sliderOperable: Bool = true,
        settleTimedOut: Bool = false,
        isPickerTransitioning: Bool = false,
        hasRetriedAirPlaySettle: Bool = false,
        mode: VolumeControlMode = .hardwareControllable
    ) {
        self.route = route
        self.routeEpoch = routeEpoch
        self.sliderOperable = sliderOperable
        self.settleTimedOut = settleTimedOut
        self.isPickerTransitioning = isPickerTransitioning
        self.hasRetriedAirPlaySettle = hasRetriedAirPlaySettle
        self.mode = mode
    }

    /// Forces AVPlayer.volume = 1.0 whenever OS/AirPlay owns hardware gain so hidden PCM scaling never attenuates it.
    public var shouldForcePlayerUnityVolume: Bool {
        switch mode {
        case .hardwareControllable, .airPlayHandshaking:
            return true
        case .fixedExternalDisplay:
            return false
        }
    }
}

public enum VolumeRouteEvent: Equatable, Sendable {
    case routeSnapshotChanged(AudioRouteSnapshot)
    case routePickerDismissed
    case sliderOperabilityChanged(Bool)
    case settleTimerFired(epoch: UInt64)
    case manualRetrySync
}

public enum VolumeRouteEffect: Equatable, Sendable {
    case rebuildVolumeHost(epoch: UInt64)
    case scheduleAirPlaySettleProbes(epoch: UInt64)
    case scheduleWiredSettleCheck(epoch: UInt64, delaySeconds: Double)
    case enforcePlayerUnityVolume
}

public enum VolumeRouteReducer {
    public static func reduce(state: inout VolumeRouteState, event: VolumeRouteEvent) -> [VolumeRouteEffect] {
        var effects: [VolumeRouteEffect] = []

        switch event {
        case .routeSnapshotChanged(let snapshot):
            let changed = snapshot.signature != state.route.signature || snapshot.kind != state.route.kind
            state.route = snapshot
            if changed {
                state.routeEpoch &+= 1
                state.settleTimedOut = false
                state.isPickerTransitioning = false
                state.hasRetriedAirPlaySettle = false
                effects.append(.rebuildVolumeHost(epoch: state.routeEpoch))
                switch snapshot.kind {
                case .airPlay:
                    effects.append(.scheduleAirPlaySettleProbes(epoch: state.routeEpoch))
                case .wiredDisplay:
                    if !state.sliderOperable {
                        effects.append(.scheduleWiredSettleCheck(epoch: state.routeEpoch, delaySeconds: 0.6))
                    }
                case .builtInOrHeadphones:
                    break
                }
            }

        case .routePickerDismissed:
            state.routeEpoch &+= 1
            state.isPickerTransitioning = true
            state.settleTimedOut = false
            state.hasRetriedAirPlaySettle = false
            effects.append(.rebuildVolumeHost(epoch: state.routeEpoch))
            effects.append(.scheduleAirPlaySettleProbes(epoch: state.routeEpoch))

        case .sliderOperabilityChanged(let operable):
            state.sliderOperable = operable
            if operable {
                state.isPickerTransitioning = false
            } else if case .wiredDisplay = state.route.kind, !state.settleTimedOut {
                effects.append(.scheduleWiredSettleCheck(epoch: state.routeEpoch, delaySeconds: 0.6))
            }

        case .settleTimerFired(let epoch):
            guard epoch == state.routeEpoch else { return [] }
            state.settleTimedOut = true
            state.isPickerTransitioning = false
            if !state.sliderOperable, case .airPlay = state.route.kind, !state.hasRetriedAirPlaySettle {
                state.hasRetriedAirPlaySettle = true
                state.routeEpoch &+= 1
                effects.append(.rebuildVolumeHost(epoch: state.routeEpoch))
            }

        case .manualRetrySync:
            state.routeEpoch &+= 1
            state.settleTimedOut = false
            state.hasRetriedAirPlaySettle = false
            effects.append(.rebuildVolumeHost(epoch: state.routeEpoch))
            effects.append(.scheduleAirPlaySettleProbes(epoch: state.routeEpoch))
        }

        state.mode = deriveMode(state: state)
        if state.shouldForcePlayerUnityVolume {
            effects.append(.enforcePlayerUnityVolume)
        }
        return effects
    }

    private static func deriveMode(state: VolumeRouteState) -> VolumeControlMode {
        if state.sliderOperable {
            return .hardwareControllable
        }
        switch state.route.kind {
        case .airPlay(let speakerName):
            return .airPlayHandshaking(speakerName: speakerName)
        case .wiredDisplay(let portName):
            return state.settleTimedOut ? .fixedExternalDisplay(portName: portName) : .hardwareControllable
        case .builtInOrHeadphones:
            return .hardwareControllable
        }
    }
}

// MARK: - Top Pull-Down Arbitration Math

public enum TopPullArbitration {
    /// Strict downward cone so horizontal scrubbing and upward ScrollView scrolls never stall.
    public static func shouldBeginDownwardPull(vx: Double, vy: Double) -> Bool {
        vy > 0 && vy > abs(vx) * 1.25
    }

    /// Commits dismissal on sustained downward pull unless the user flicked back upward to cancel.
    public static func shouldCommit(dy: Double, vy: Double) -> Bool {
        (dy >= 88 && vy > -180) || (dy >= 28 && vy >= 600)
    }

    public static func dragProgress(dy: Double, containerHeight: Double) -> Double {
        min(max(dy / max(containerHeight * 0.42, 240), 0), 1)
    }
}
