import XCTest
@testable import BiliMacState

final class ExternalPlaybackStateTests: XCTestCase {
    func testNoPhantomExternalBlackoutForExtendedDesktopOrHeadphones() {
        var state = ExternalPlaybackState()
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .mediaChanged(.vod(bvid: "BV1xx", cid: 101, isPlaying: true), userInitiatedSelection: true))

        // Unmirrored Stage Manager extended monitor must stay local and never show remote or black out video.
        let extendedDisplay = DisplayDescriptor(pixelResolution: "3840×2160", isMirrored: false, hardwareAudioPortName: "")
        let effects1 = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(extendedDisplay))
        XCTAssertEqual(state.route, .local(overrideByUser: false))
        XCTAssertFalse(state.isExternalDirectActive)
        XCTAssertFalse(state.isCinemaRemoteVisible)
        XCTAssertFalse(effects1.contains(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: true)))

        // Handshake timeout on extended desktop stays local cleanly.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .handshakeTimedOut)
        XCTAssertEqual(state.route, .local(overrideByUser: false))
        XCTAssertFalse(state.isHandshakingExternal)

        // Mirrored display enters handshaking (no premature activeDirect blackout), and settles cleanly if player refuses.
        let studioMirrored = DisplayDescriptor(pixelResolution: "5120×2880", isMirrored: true, hardwareAudioPortName: "Studio Display")
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(studioMirrored))
        XCTAssertTrue(state.isHandshakingExternal)
        XCTAssertFalse(state.isExternalDirectActive)
        let timeoutEffects = ExternalPlaybackReducer.reduce(state: &state, event: .handshakeTimedOut)
        XCTAssertEqual(state.route, .local(overrideByUser: false))
        XCTAssertFalse(state.shouldSuppressLocalFXAndDanmaku)
        XCTAssertTrue(timeoutEffects.contains(.syncLocalFXSuppression(suppressed: false)))
    }

    func testCinemaRemoteBrowsingPersistenceAndAutoNext() {
        var state = ExternalPlaybackState()
        let studio = DisplayDescriptor(pixelResolution: "5120×2880", isMirrored: true, hardwareAudioPortName: "Studio Display")
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(studio))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .mediaChanged(.vod(bvid: "BV1a", cid: 1, isPlaying: true), userInitiatedSelection: true))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(true))

        XCTAssertTrue(state.isExternalDirectActive)
        XCTAssertTrue(state.isCinemaRemoteVisible)
        XCTAssertEqual(state.remote, .presented(dimmed: false))

        // Dismissing remote enters .dismissedForBrowsing while keeping external playback active.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userDismissedCinemaRemote)
        XCTAssertEqual(state.remote, .dismissedForBrowsing)
        XCTAssertFalse(state.isCinemaRemoteVisible)
        XCTAssertTrue(state.isExternalDirectActive)

        // Background auto-next or multi-part transition (including brief player re-handover dip) must NOT reopen remote.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(false))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .mediaChanged(.vod(bvid: "BV1a", cid: 2, isPlaying: true), userInitiatedSelection: false))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(true))
        XCTAssertEqual(state.remote, .dismissedForBrowsing)
        XCTAssertFalse(state.isCinemaRemoteVisible)

        // Explicit user selection or tapping remote button re-presents remote.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userRequestedCinemaRemote)
        XCTAssertEqual(state.remote, .presented(dimmed: false))
        XCTAssertTrue(state.isCinemaRemoteVisible)
    }

    func testZeroBrightnessDimSafetyOnBackgroundDismissAndDisconnect() {
        var state = ExternalPlaybackState()
        let studio = DisplayDescriptor(pixelResolution: "5120×2880", isMirrored: true, hardwareAudioPortName: "Studio Display")
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(studio))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .mediaChanged(.vod(bvid: "BV1d", cid: 5, isPlaying: true), userInitiatedSelection: true))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(true))

        let dimOn = ExternalPlaybackReducer.reduce(state: &state, event: .userToggledScreenDim(true))
        XCTAssertTrue(state.isZeroBrightnessDimActive)
        XCTAssertTrue(dimOn.contains(.setZeroBrightnessDim(true)))

        let bgEffects = ExternalPlaybackReducer.reduce(state: &state, event: .appWillResignActiveOrBackground)
        XCTAssertFalse(state.isZeroBrightnessDimActive)
        XCTAssertTrue(bgEffects.contains(.setZeroBrightnessDim(false)))

        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userToggledScreenDim(true))
        XCTAssertTrue(state.isZeroBrightnessDimActive)
        let localEffects = ExternalPlaybackReducer.reduce(state: &state, event: .userSwitchedToLocalScreen)
        XCTAssertFalse(state.isZeroBrightnessDimActive)
        XCTAssertTrue(localEffects.contains(.setZeroBrightnessDim(false)))

        // Re-enable dim, then unplug monitor directly -> must wake screen and clear remote.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userResumedExternalOutput)
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(true))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userToggledScreenDim(true))
        XCTAssertTrue(state.isZeroBrightnessDimActive)
        let unplugEffects = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(nil))
        XCTAssertFalse(state.isZeroBrightnessDimActive)
        XCTAssertEqual(state.remote, .hidden)
        XCTAssertTrue(unplugEffects.contains(.setZeroBrightnessDim(false)))

        // Dismissing remote from dimmed state must also clear dim.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(studio))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(true))
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userToggledScreenDim(true))
        let dismissEffects = ExternalPlaybackReducer.reduce(state: &state, event: .userDismissedCinemaRemote)
        XCTAssertFalse(state.isZeroBrightnessDimActive)
        XCTAssertEqual(state.remote, .dismissedForBrowsing)
        XCTAssertTrue(dismissEffects.contains(.setZeroBrightnessDim(false)))
    }

    func testHotPlugPreArmNeverBouncesUnlessUserExplicitlyResumes() {
        var state = ExternalPlaybackState()
        let studio = DisplayDescriptor(pixelResolution: "5120×2880", isMirrored: true, hardwareAudioPortName: "Studio Display")
        let connectEffects = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(studio))
        XCTAssertTrue(connectEffects.contains(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: false)))
        XCTAssertFalse(connectEffects.contains(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: true)))

        // User switches back to local screen, then taps resume external output -> forceReacquire allowed once.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userSwitchedToLocalScreen)
        let resumeEffects = ExternalPlaybackReducer.reduce(state: &state, event: .userResumedExternalOutput)
        XCTAssertTrue(resumeEffects.contains(.syncPlayerExternalConfig(allowSystemExternal: true, forceReacquire: true)))
    }

    func testAirPlayVolumeHandshakeEpochsAndFixedWiredFallback() {
        var state = VolumeRouteState()
        state.sliderOperable = false

        let homePod = AudioRouteSnapshot(
            signature: "airplay:客厅 HomePod",
            outputName: "客厅 HomePod",
            kind: .airPlay(name: "客厅 HomePod"),
            hardwareDisplayPortName: "Studio Display"
        )
        let effects1 = VolumeRouteReducer.reduce(state: &state, event: .routeSnapshotChanged(homePod))
        XCTAssertEqual(state.mode, .airPlayHandshaking(speakerName: "客厅 HomePod"))
        XCTAssertTrue(state.shouldForcePlayerUnityVolume)
        XCTAssertEqual(state.routeEpoch, 2)
        XCTAssertTrue(effects1.contains(.rebuildVolumeHost(epoch: 2)))
        XCTAssertTrue(effects1.contains(.scheduleAirPlaySettleProbes(epoch: 2)))

        // Stale epoch settle timer is ignored; current epoch settles once and stays in airPlayHandshaking if still not operable.
        let stale = VolumeRouteReducer.reduce(state: &state, event: .settleTimerFired(epoch: 1))
        XCTAssertTrue(stale.isEmpty)
        XCTAssertEqual(state.routeEpoch, 2)

        // When MPVolumeSlider becomes operable after handshake, transitions immediately to .hardwareControllable.
        _ = VolumeRouteReducer.reduce(state: &state, event: .sliderOperabilityChanged(true))
        XCTAssertEqual(state.mode, .hardwareControllable)
        XCTAssertTrue(state.shouldForcePlayerUnityVolume)

        // 4 more consecutive AirPlay hops increment routeEpoch monotonically cleanly.
        for i in 1...4 {
            let hp = AudioRouteSnapshot(
                signature: "airplay:HomePod-\(i)",
                outputName: "HomePod-\(i)",
                kind: .airPlay(name: "HomePod-\(i)"),
                hardwareDisplayPortName: ""
            )
            _ = VolumeRouteReducer.reduce(state: &state, event: .routeSnapshotChanged(hp))
            XCTAssertEqual(state.routeEpoch, UInt64(2 + i))
        }

        // Fixed HDMI display without AirPlay transitions to .fixedExternalDisplay after 600ms settle.
        state.sliderOperable = false
        let hdmi = AudioRouteSnapshot(
            signature: "wired:HDMI",
            outputName: "HDMI",
            kind: .wiredDisplay(name: "HDMI"),
            hardwareDisplayPortName: "HDMI"
        )
        let hdmiEffects = VolumeRouteReducer.reduce(state: &state, event: .routeSnapshotChanged(hdmi))
        XCTAssertEqual(state.mode, .hardwareControllable)
        let epoch = state.routeEpoch
        XCTAssertTrue(hdmiEffects.contains(.scheduleWiredSettleCheck(epoch: epoch, delaySeconds: 0.6)))
        _ = VolumeRouteReducer.reduce(state: &state, event: .settleTimerFired(epoch: epoch))
        XCTAssertEqual(state.mode, .fixedExternalDisplay(portName: "HDMI"))
        XCTAssertFalse(state.shouldForcePlayerUnityVolume)
    }

    func testTopPullArbitrationConeAndCancelFlick() {
        XCTAssertTrue(TopPullArbitration.shouldBeginDownwardPull(vx: 10, vy: 120))
        XCTAssertFalse(TopPullArbitration.shouldBeginDownwardPull(vx: 100, vy: 80))
        XCTAssertFalse(TopPullArbitration.shouldBeginDownwardPull(vx: 0, vy: -50))

        // Pulled down 120pt then flicked upward to cancel -> must NOT commit.
        XCTAssertFalse(TopPullArbitration.shouldCommit(dy: 120, vy: -260))
        XCTAssertTrue(TopPullArbitration.shouldCommit(dy: 92, vy: 40))
        XCTAssertTrue(TopPullArbitration.shouldCommit(dy: 36, vy: 680))
        XCTAssertFalse(TopPullArbitration.shouldCommit(dy: 40, vy: 100))
    }

    func testSingleScreenStudioDisplayActivatesDirectRemoteAndSurvivesHomePodSwitch() {
        var state = ExternalPlaybackState()
        _ = ExternalPlaybackReducer.reduce(
            state: &state,
            event: .mediaChanged(.vod(bvid: "BV1sd", cid: 77, isPlaying: true), userInitiatedSelection: true)
        )

        // Single-UIScreen hardware mirror (`hasDisplayScreen: false`) with recognized Studio Display port
        // enters .activeDirect and auto-presents Cinema Remote immediately even before AVPlayer flips.
        let singleScreenStudio = DisplayDescriptor(
            pixelResolution: "",
            isMirrored: true,
            hardwareAudioPortName: "Studio Display",
            hasDisplayScreen: false
        )
        let connectEffects = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(singleScreenStudio))
        XCTAssertTrue(state.isExternalDirectActive)
        XCTAssertTrue(state.isCinemaRemoteVisible)
        XCTAssertTrue(state.hasExternalDisplaySignal)
        XCTAssertEqual(state.remote, .presented(dimmed: false))
        XCTAssertTrue(connectEffects.contains(.evaluateDisplayAudioProfile(singleScreenStudio)))

        // Brief or ongoing `playerExternalActive == false` must not collapse single-screen Studio Display mode.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .playerExternalPlaybackChanged(false))
        XCTAssertTrue(state.isExternalDirectActive)
        XCTAssertTrue(state.isCinemaRemoteVisible)

        // User can dismiss to browse other videos and manually summon Cinema Remote back.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userDismissedCinemaRemote)
        XCTAssertEqual(state.remote, .dismissedForBrowsing)
        XCTAssertFalse(state.isCinemaRemoteVisible)
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userRequestedCinemaRemote)
        XCTAssertEqual(state.remote, .presented(dimmed: false))
        XCTAssertTrue(state.isCinemaRemoteVisible)

        // Switching to local screen closes remote cleanly; resuming restores activeDirect + remote.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userSwitchedToLocalScreen)
        XCTAssertEqual(state.route, .local(overrideByUser: true))
        XCTAssertFalse(state.isCinemaRemoteVisible)
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userResumedExternalOutput)
        XCTAssertTrue(state.isExternalDirectActive)
        XCTAssertTrue(state.isCinemaRemoteVisible)
    }

    func testManualCinemaRemoteSummonAndDimEvenWithoutConfirmedExternalPlayer() {
        var state = ExternalPlaybackState()
        _ = ExternalPlaybackReducer.reduce(
            state: &state,
            event: .mediaChanged(.vod(bvid: "BV1mn", cid: 9, isPlaying: true), userInitiatedSelection: true)
        )

        // Stage Manager unmirrored desktop keeps route local (no phantom blackout).
        let stageManagerMonitor = DisplayDescriptor(
            pixelResolution: "5120×2880",
            isMirrored: false,
            hardwareAudioPortName: "Studio Display",
            hasDisplayScreen: true
        )
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(stageManagerMonitor))
        XCTAssertEqual(state.route, .local(overrideByUser: false))
        XCTAssertFalse(state.shouldSuppressLocalFXAndDanmaku)
        XCTAssertFalse(state.isCinemaRemoteVisible)

        // Manual summon still presents Cinema Remote cleanly, and screen dim works safely.
        _ = ExternalPlaybackReducer.reduce(state: &state, event: .userRequestedCinemaRemote)
        XCTAssertTrue(state.isCinemaRemoteVisible)
        XCTAssertEqual(state.remote, .presented(dimmed: false))
        XCTAssertFalse(state.shouldSuppressLocalFXAndDanmaku)

        let dimOn = ExternalPlaybackReducer.reduce(state: &state, event: .userToggledScreenDim(true))
        XCTAssertTrue(state.isZeroBrightnessDimActive)
        XCTAssertTrue(dimOn.contains(.setZeroBrightnessDim(true)))

        // Unplugging display clears both remote presentation and zero-brightness dim.
        let unplug = ExternalPlaybackReducer.reduce(state: &state, event: .physicalScreenChanged(nil))
        XCTAssertFalse(state.isCinemaRemoteVisible)
        XCTAssertFalse(state.isZeroBrightnessDimActive)
        XCTAssertEqual(state.remote, .hidden)
        XCTAssertTrue(unplug.contains(.setZeroBrightnessDim(false)))
    }

    func testExternalDisplayPortClassifierFiltersPeripherals() {
        XCTAssertTrue(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Studio Display"))
        XCTAssertTrue(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Pro Display XDR"))
        XCTAssertTrue(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("LG UltraFine Display"))
        XCTAssertTrue(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("DELL U2723QE"))

        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort(""))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("   "))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("USB-C Headphones"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("EarPods"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("AirPods Max"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Blue Yeti Microphone"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Shure MV7"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("RODE NT-USB"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Focusrite Scarlett 2i2"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("FiiO KA13 DAC"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Apple USB-C to 3.5 mm Headphone Jack Adapter"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("Type-C 耳机"))
        XCTAssertFalse(ExternalDisplayPortClassifier.isLikelyDisplayUSBPort("外接麦克风"))
    }
}
