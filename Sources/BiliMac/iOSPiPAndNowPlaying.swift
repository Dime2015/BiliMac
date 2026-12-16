#if os(iOS)
import AVFoundation
import AVKit
import MediaPlayer
import UIKit

/// Manages Picture-in-Picture on the primary AVPlayerViewController or fallback AVPlayerLayer.
@MainActor
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPlayerViewControllerDelegate {
    static let shared = PiPManager()

    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false
    @Published private(set) var isStarting = false

    var isStartingOrActive: Bool { isActive || isStarting }

    private var pip: AVPictureInPictureController?
    private weak var currentLayer: AVPlayerLayer?
    private weak var currentPlayerVC: AVPlayerViewController?
    private var possibleObs: NSKeyValueObservation?
    private var activeObs: NSKeyValueObservation?

    func attach(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if currentLayer === layer, pip != nil {
            pip?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
            return
        }
        currentPlayerVC = nil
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

    func attach(playerViewController vc: AVPlayerViewController) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        vc.delegate = self
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
        if currentPlayerVC === vc {
            return
        }
        currentLayer = nil
        possibleObs = nil
        activeObs = nil
        pip = nil
        currentPlayerVC = vc
        isPossible = false
    }

    func updateAutoPiP() {
        pip?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
        currentPlayerVC?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.shared.autoPiP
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

    func detachIfCurrent(_ vc: AVPlayerViewController) {
        guard currentPlayerVC === vc, !isStartingOrActive else { return }
        currentPlayerVC = nil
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

    nonisolated func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        Task { @MainActor in
            self.isStarting = true
            AudioSessionManager.shared.configureAndActivate()
        }
    }

    nonisolated func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = true
        }
    }

    nonisolated func playerViewController(_ playerViewController: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = false
            log("AVPlayerViewController PiP failed to start: \(error)")
        }
    }

    nonisolated func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        Task { @MainActor in
            self.isStarting = false
            self.isActive = false
        }
    }

    nonisolated func playerViewController(_ playerViewController: AVPlayerViewController,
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
                if let live = AppModel.shared.activeLive { live.playFromRemote() }
                else { AppModel.shared.nowPlaying?.play() }
            }
            return .success
        }
        cc.pauseCommand.isEnabled = true
        cc.pauseCommand.addTarget { _ in
            Task { @MainActor in
                if let live = AppModel.shared.activeLive { live.pauseFromRemote() }
                else { AppModel.shared.nowPlaying?.pause() }
            }
            return .success
        }
        cc.togglePlayPauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in
                if let live = AppModel.shared.activeLive { live.togglePlay() }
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
#endif
