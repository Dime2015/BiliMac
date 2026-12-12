import AVFoundation
import CoreImage
import Vision
import VideoToolbox
#if os(iOS)
import UIKit
#endif

/// 防挡弹幕: finds people in the playing video on-device (Vision person segmentation) so the danmaku layer
/// can be cut out around them. Works for any video; the official web player instead downloads masks that
/// bilibili precomputes for some popular videos.
///
/// Frames come from an AVPlayerItemVideoOutput (or shared directly from SuperResLayerUIView when upscaling
/// is active to avoid dual-output frame contention), scaled down to 512 px wide, only while playing and
/// danmaku are on screen.
final class PersonMasker: @unchecked Sendable {
    /// Bumped on the main thread whenever a new mask is ready (so a paused frame still gets cut out).
    private(set) var version = 0

    private let lock = NSLock()
    private var _mask: CGImage?
    private var _output: AVPlayerItemVideoOutput?
    private var _isWanted = false
    private var processingFrame = false
    private var lastProcessTime: CFTimeInterval = 0
    private var loggedFirstMask = false
    private var loggedFirstError = false
    /// Latest inverted mask: alpha = 0 where a person is (cut out), alpha = 1 elsewhere.
    var mask: CGImage? { lock.lock(); defer { lock.unlock() }; return _mask }

    private var output: AVPlayerItemVideoOutput?
    private var outputIsHDR: Bool?
    private lazy var transfer: VTPixelTransferSession? = {
        var t: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &t)
        return t
    }()
    private var small: CVPixelBuffer?
    private let queue = DispatchQueue(label: "bilimac.person-mask", qos: .userInitiated)
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    /// Created on first use (on `queue`): building a CIContext takes ~13 ms, and every player has a masker.
    private lazy var ci = CIContext(options: [.cacheIntermediates: false])
    private var timer: DispatchSourceTimer?
    private weak var item: AVPlayerItem?
    private var isHDR = false
    private var activeOwners: Set<UUID> = []
    private var danmakuDemandOwners: Set<UUID> = []
    private var isPlaying = false
    private var externalFeederActive = false
    private var appBackgrounded = false
    private var fastForwarding = false
    private var lifecycleTokens: [NSObjectProtocol] = []
    @MainActor private var maskListeners: [UUID: () -> Void] = [:]

    private var isWanted: Bool { !activeOwners.isEmpty && !appBackgrounded && !danmakuDemandOwners.isEmpty && !fastForwarding }

    init() {
        #if os(iOS)
        let nc = NotificationCenter.default
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appBackgrounded = true
                self.syncPipeline()
            }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appBackgrounded = true
                self.syncPipeline()
            }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appBackgrounded = false
                self.syncPipeline()
            }
        })
        #endif
    }

    deinit {
        timer?.cancel()
        for t in lifecycleTokens {
            NotificationCenter.default.removeObserver(t)
        }
    }

    private func makeOutput(isHDR: Bool) -> AVPlayerItemVideoOutput {
        #if os(macOS)
        // Native-size 10-bit YUV. Asking AVFoundation for scaled 8-bit BGRA here made it reconfigure the
        // shared decode path, and HLG / Dolby Vision video then showed blown-out in the player itself;
        // so the output stays close to the decoder's format and we scale on our side.
        let fmt = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        #else
        // On iOS, SDR streams must request 8-bit YUV so AVPlayerItemVideoOutput reliably delivers buffers.
        let fmt = isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        #endif
        let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: fmt,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        o.suppressesPlayerRendering = false
        return o
    }

    /// Call with each new player item (quality switch, next video) and with nil on unload.
    @MainActor func attach(_ newItem: AVPlayerItem?, isHDR: Bool = false) {
        if let old = item, let output, old.outputs.contains(output) { old.remove(output) }
        item = newItem
        self.isHDR = isHDR
        lock.lock()
        loggedFirstMask = false
        loggedFirstError = false
        lock.unlock()
        setMask(nil)
        syncPipeline()
    }

    @MainActor func setActive(_ on: Bool, owner: UUID) {
        if on {
            activeOwners.insert(owner)
        } else {
            activeOwners.remove(owner)
            danmakuDemandOwners.remove(owner)
        }
        syncPipeline()
    }

    @MainActor func setDanmakuDemand(_ active: Bool, owner: UUID) {
        let had = danmakuDemandOwners.contains(owner)
        guard active != had else { return }
        if active {
            danmakuDemandOwners.insert(owner)
        } else {
            danmakuDemandOwners.remove(owner)
        }
        syncPipeline()
    }

    @MainActor func setPlaying(_ playing: Bool) {
        guard isPlaying != playing else { return }
        isPlaying = playing
        syncPipeline()
    }

    @MainActor func setFastForward(_ on: Bool) {
        guard fastForwarding != on else { return }
        fastForwarding = on
        syncPipeline()
    }

    @MainActor func addMaskListener(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        maskListeners[id] = handler
        return id
    }

    @MainActor func removeMaskListener(_ id: UUID) {
        maskListeners[id] = nil
    }

    /// Computes a single mask when paused & seeked without running a background timer.
    func triggerSingleMask() {
        queue.async { [weak self] in
            self?.tick(forceEvenIfPaused: true)
        }
    }

    @MainActor func setExternalFeederActive(_ on: Bool) {
        guard on != externalFeederActive else { return }
        externalFeederActive = on
        syncPipeline()
    }

    /// Receives already-acquired frames from `SuperResLayerUIView` so both features don't fight over
    /// two separate `AVPlayerItemVideoOutput` instances on the same `AVPlayerItem`.
    func ingestExternalFrame(_ frame: CVPixelBuffer, minInterval: CFTimeInterval = 0.080) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard _isWanted, !processingFrame, now - lastProcessTime >= minInterval else {
            lock.unlock()
            return
        }
        processingFrame = true
        lastProcessTime = now
        lock.unlock()

        queue.async { [weak self] in
            defer {
                self?.lock.lock()
                self?.processingFrame = false
                self?.lock.unlock()
            }
            self?.processFrame(frame)
        }
    }

    @MainActor private func syncPipeline() {
        // Pause segmentation during transient 2× fast-forward without removing the attached output
        // from AVPlayerItem so entering/exiting fast-forward never forces a video pipeline rebuild.
        if fastForwarding {
            timer?.cancel()
            timer = nil
            lock.lock()
            _isWanted = false
            lock.unlock()
            setMask(nil)
            return
        }
        let wanted = isWanted
        let needOwnOutput = wanted && item != nil && !externalFeederActive

        if needOwnOutput {
            if output == nil || outputIsHDR != isHDR {
                if let oldItem = item, let oldOut = output, oldItem.outputs.contains(oldOut) {
                    oldItem.remove(oldOut)
                }
                output = makeOutput(isHDR: isHDR)
                outputIsHDR = isHDR
            }
            if let item, let output, !item.outputs.contains(output) {
                item.add(output)
            }
            let needTimer = isPlaying || mask == nil
            if needTimer {
                if timer == nil {
                    let t = DispatchSource.makeTimerSource(queue: queue)
                    t.schedule(deadline: .now(), repeating: .milliseconds(80), leeway: .milliseconds(15))
                    t.setEventHandler { [weak self] in self?.tick() }
                    t.resume()
                    timer = t
                }
            } else {
                timer?.cancel()
                timer = nil
            }
        } else {
            timer?.cancel()
            timer = nil
            if let item, let output, item.outputs.contains(output) {
                item.remove(output)
            }
        }

        lock.lock()
        _isWanted = wanted
        _output = needOwnOutput ? output : nil
        lock.unlock()

        if !wanted {
            setMask(nil)
        }
    }

    private func tick(forceEvenIfPaused: Bool = false) {
        lock.lock()
        let wanted = _isWanted
        let out = _output
        let hasMask = (_mask != nil)
        lock.unlock()
        guard wanted, let out else { return }

        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard t.isValid, forceEvenIfPaused || out.hasNewPixelBuffer(forItemTime: t) || !hasMask,
              let full = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return }
        processFrame(full)
        if !hasMask {
            Task { @MainActor [weak self] in
                self?.syncPipeline()
            }
        }
    }

    private func processFrame(_ full: CVPixelBuffer) {
        // Scale down to 512 px wide BGRA for Vision (GPU, keeps the aspect ratio).
        let srcW = CVPixelBufferGetWidth(full), srcH = CVPixelBufferGetHeight(full)
        guard srcW > 0, srcH > 0 else { return }
        let w = 512, h = max(2, Int(512 * Double(srcH) / Double(srcW)) & ~1)
        if small == nil || CVPixelBufferGetWidth(small!) != w || CVPixelBufferGetHeight(small!) != h {
            small = nil
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &small)
        }
        guard let transfer, let frame = small else { return }
        let xferStatus = VTPixelTransferSessionTransferImage(transfer, from: full, to: frame)
        guard xferStatus == noErr else {
            reportOnceError("person mask: transfer failed (\(xferStatus))")
            return
        }
        do {
            try VNImageRequestHandler(cvPixelBuffer: frame).perform([request])
        } catch {
            reportOnceError("person mask: vision error: \(error)")
            return
        }
        guard let m = request.results?.first?.pixelBuffer else { return }
        let base = CIImage(cvPixelBuffer: m)
        let extent = base.extent
        // Keep only confident pixels (dark, busy scenes give faint grey guesses that would half-hide
        // danmaku all over the place): v' = 3v − 1.2, so below 0.4 is nothing and above ~0.73 is solid.
        // Then grow the silhouette a little, feather it, invert on background thread so white = visible background
        // and black = person silhouette, and turn luminance into alpha.
        let soft = base
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 3, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 3, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 3, w: 0), "inputBiasVector": CIVector(x: -1.2, y: -1.2, z: -1.2, w: 0),
            ])
            .applyingFilter("CIColorClamp")
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 4])
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 4])
            .cropped(to: extent)
            .applyingFilter("CIColorInvert")
            .applyingFilter("CIMaskToAlpha")
        guard let cg = ci.createCGImage(soft, from: extent) else { return }
        lock.lock()
        let first = !loggedFirstMask
        if first { loggedFirstMask = true }
        lock.unlock()
        if first {
            log("person mask: active (\(Int(extent.width))×\(Int(extent.height)))")
        }
        setMask(cg)
    }

    private func reportOnceError(_ message: String) {
        lock.lock()
        let first = !loggedFirstError
        if first { loggedFirstError = true }
        lock.unlock()
        if first { log(message) }
    }

    private func setMask(_ m: CGImage?) {
        lock.lock()
        _mask = m
        lock.unlock()
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.version &+= 1
            for notify in self.maskListeners.values { notify() }
        }
    }
}
