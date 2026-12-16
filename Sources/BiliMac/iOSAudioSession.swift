#if os(iOS)
import AVFoundation
import Foundation
import UIKit
#if canImport(BiliMacState)
import BiliMacState
#endif

/// Manages the iOS/iPadOS audio session and publishes authoritative audio route snapshots
/// (excluding non-display USB audio dongles/DACs from external display detection).
@MainActor
final class AudioSessionManager: ObservableObject {
    static let shared = AudioSessionManager()

    @Published private(set) var currentOutputName: String = ""
    @Published private(set) var currentOutputPortType: AVAudioSession.Port? = nil
    @Published private(set) var isAirPlayAudioActive: Bool = false
    @Published private(set) var lastExternalHardwarePortName: String = ""
    @Published private(set) var hasExternalDisplayHardwarePort: Bool = false
    @Published private(set) var outputVolume: Float = AVAudioSession.sharedInstance().outputVolume
    @Published private(set) var currentRouteSnapshot = AudioRouteSnapshot()

    private static let wiredVideoPortTypes: Set<AVAudioSession.Port> = [.HDMI, .displayPort, .thunderbolt]

    private static func isExternalDisplayPort(_ port: AVAudioSessionPortDescription) -> Bool {
        if wiredVideoPortTypes.contains(port.portType) {
            return true
        }
        if port.portType == .usbAudio {
            return ExternalDisplayPortClassifier.isLikelyDisplayUSBPort(port.portName)
        }
        return false
    }

    private var configured = false
    private var active = false
    private var notificationsInstalled = false
    private var tokens: [NSObjectProtocol] = []
    private var outputVolumeObs: NSKeyValueObservation?
    private var pickerFollowUpTask: Task<Void, Never>?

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
        }
        ensureRouteNotificationsInstalled()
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
        let portName = out?.portName ?? ""
        let portType = out?.portType
        let isAirPlay = (portType == .airPlay)

        currentOutputName = portName
        currentOutputPortType = portType
        isAirPlayAudioActive = isAirPlay
        outputVolume = session.outputVolume

        let prevHasExtPort = hasExternalDisplayHardwarePort
        let prevPortName = lastExternalHardwarePortName
        let matchedOut = session.currentRoute.outputs.first { Self.isExternalDisplayPort($0) }
        let matchedInput = session.availableInputs?.first { Self.isExternalDisplayPort($0) }
        let hasExtPort = (matchedOut != nil) || (matchedInput != nil)
        hasExternalDisplayHardwarePort = hasExtPort

        if let matchedOut {
            let resolved = matchedOut.portName.isEmpty && Self.wiredVideoPortTypes.contains(matchedOut.portType) ? "HDMI/DP" : matchedOut.portName
            if !resolved.isEmpty { lastExternalHardwarePortName = resolved }
        } else if let matchedInput {
            let resolved = matchedInput.portName.isEmpty && Self.wiredVideoPortTypes.contains(matchedInput.portType) ? "HDMI/DP" : matchedInput.portName
            if !resolved.isEmpty { lastExternalHardwarePortName = resolved }
        }

        let kind: AudioOutputKind
        if isAirPlay {
            kind = .airPlay(name: portName.isEmpty ? L("AirPlay 音频") : portName)
        } else if let out, Self.isExternalDisplayPort(out) {
            kind = .wiredDisplay(name: portName.isEmpty ? "HDMI/DP" : portName)
        } else {
            kind = .builtInOrHeadphones
        }

        let sig = "\(portType?.rawValue ?? "none")|\(portName)|\(hasExtPort ? lastExternalHardwarePortName : "")"
        let snapshot = AudioRouteSnapshot(
            signature: sig,
            outputName: portName,
            kind: kind,
            hardwareDisplayPortName: lastExternalHardwarePortName
        )
        if snapshot != currentRouteSnapshot {
            currentRouteSnapshot = snapshot
        }
        VolumeRouteCoordinator.shared.send(.routeSnapshotChanged(snapshot))

        if (notificationsInstalled || configured),
           (prevHasExtPort != hasExtPort || prevPortName != lastExternalHardwarePortName) {
            Task { @MainActor in
                ExternalDisplayManager.shared.handleHardwareAudioPortUpdated()
            }
        }
    }

    func handleRoutePickerDismissed() {
        refreshRouteInfo()
        VolumeRouteCoordinator.shared.send(.routePickerDismissed)
        pickerFollowUpTask?.cancel()
        pickerFollowUpTask = Task { @MainActor [weak self] in
            for delay in [0.35, 1.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.refreshRouteInfo()
            }
        }
    }

    func clearLastExternalHardwarePort() {
        lastExternalHardwarePortName = ""
    }

    func ensureRouteNotificationsInstalled() {
        guard !notificationsInstalled else { return }
        notificationsInstalled = true
        installNotifications()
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
                    AppModel.shared.activeLive?.pauseFromRemote()
                case .ended:
                    if opts.contains(.shouldResume) {
                        AudioSessionManager.shared.configureAndActivate(force: true)
                        AppModel.shared.nowPlaying?.play()
                        AppModel.shared.activeLive?.playFromRemote()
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
                    AppModel.shared.activeLive?.pauseFromRemote()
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
                let livePlaying = AppModel.shared.activeLive?.player.timeControlStatus == .playing
                if vodPlaying || livePlaying {
                    AudioSessionManager.shared.configureAndActivate(force: true)
                }
            }
        })
    }
}
#endif
