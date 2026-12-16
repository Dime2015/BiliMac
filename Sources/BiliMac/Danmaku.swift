import AVFoundation
import Combine
import Compression
import CoreText
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct Danmaku: Sendable {
    let time: Double
    let mode: Int        // 1–3 scrolling, 4 bottom, 5 top
    let size: Double
    let color: UInt32
    let text: String
    /// Sender's hashed mid (for blocking a user).
    var sender = ""
    /// bilibili's 0–10 quality weight (屏蔽等级 hides those below the level); 10 when the list doesn't say.
    var weight = 10
    /// Sent from this app just now: drawn with a frame, like the official player.
    var mine = false

    static func load(cid: Int) async throws -> [Danmaku] {
        var data = try await BiliAPI.shared.danmaku(cid: cid)
        if data.first != UInt8(ascii: "<"), let inflated = inflateRaw(data) { data = inflated }
        let p = DanmakuParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.items.sorted { $0.time < $1.time }
    }

    /// Danmaku density across the video, smoothed and scaled to 0…1. Stands in for bilibili's
    /// 高能进度条, whose endpoint (pbp/data) now returns 404 — it was danmaku density too.
    static func heat(_ list: [Danmaku], duration: Double) -> [Double] {
        guard duration > 30, list.count >= 40 else { return [] }
        let bins = min(max(Int(duration / 5), 60), 150)
        var counts = [Double](repeating: 0, count: bins)
        for d in list where d.time >= 0 && d.time < duration {
            counts[min(Int(d.time / duration * Double(bins)), bins - 1)] += 1
        }
        let kernel = [0.05, 0.12, 0.2, 0.26, 0.2, 0.12, 0.05]
        let smooth = counts.indices.map { i in
            kernel.indices.reduce(0.0) { acc, j in
                let x = i + j - kernel.count / 2
                return acc + (counts.indices.contains(x) ? counts[x] * kernel[j] : 0)
            }
        }
        // Scale between the quietest stretch and the 97th percentile so one spike doesn't flatten the rest.
        // The opening seconds (前排 / 打卡 danmaku) are left out of the scale; they just clamp to the top.
        let sorted = smooth.dropFirst(3).sorted()
        let low = sorted[sorted.count / 20], high = sorted[Int(Double(sorted.count - 1) * 0.97)]
        guard high - low > 0.01 else { return [] }
        return smooth.map { min(max(($0 - low) / (high - low), 0), 1) }
    }

    private static func inflateRaw(_ d: Data) -> Data? {
        let cap = max(d.count * 12, 1 << 20)
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          i.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? out.prefix(n) : nil
    }
}

private final class DanmakuParser: NSObject, XMLParserDelegate {
    var items: [Danmaku] = []
    private var attrs: [String]?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        if name == "d" { attrs = attributes["p"]?.components(separatedBy: ","); text = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if attrs != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "d", let a = attrs, a.count >= 4 else { attrs = nil; return }
        attrs = nil
        let mode = Int(a[1]) ?? 1
        guard [1, 2, 3, 4, 5].contains(mode), !text.isEmpty else { return }
        // p = time, mode, size, colour, ctime, pool, sender hash, dmid, weight
        items.append(Danmaku(time: Double(a[0]) ?? 0, mode: mode, size: Double(a[2]) ?? 25,
                             color: UInt32(a[3]) ?? 0xFFFFFF, text: text,
                             sender: a.count > 6 ? a[6] : "", weight: a.count > 8 ? Int(a[8]) ?? 10 : 10))
    }
}

/// 屏蔽设定: which danmaku to leave out.
struct DanmakuFilter: Equatable {
    var scroll = false, top = false, bottom = false, color = false
    var level = 0
    var rules: [String] = []

    init(_ s: AppSettings) {
        scroll = s.danmakuBlockScroll; top = s.danmakuBlockTop; bottom = s.danmakuBlockBottom; color = s.danmakuBlockColor
        level = s.danmakuLevel; rules = s.danmakuBlocklist
    }

    /// Rules split by kind, regexes compiled once per change.
    struct Compiled {
        let filter: DanmakuFilter
        let words: [String]
        let regexes: [NSRegularExpression]
        let senders: Set<String>

        init(_ f: DanmakuFilter) {
            filter = f
            var w: [String] = [], r: [NSRegularExpression] = [], u = Set<String>()
            for rule in f.rules {
                if let hash = DanmakuFilter.sender(rule) { u.insert(hash) }
                else if let pattern = DanmakuFilter.regex(rule) {
                    if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) { r.append(re) }
                } else if !rule.isEmpty { w.append(rule) }
            }
            words = w; regexes = r; senders = u
        }

        func allows(_ d: Danmaku) -> Bool {
            switch d.mode {
            case 4: if filter.bottom { return false }
            case 5: if filter.top { return false }
            default: if filter.scroll { return false }
            }
            if filter.color, d.color & 0xFFFFFF != 0xFFFFFF { return false }
            if filter.level > 0, d.weight < filter.level { return false }
            if !senders.isEmpty, senders.contains(d.sender) { return false }
            for w in words where d.text.range(of: w, options: .caseInsensitive) != nil { return false }
            let range = NSRange(d.text.startIndex..., in: d.text)
            for re in regexes where re.firstMatch(in: d.text, range: range) != nil { return false }
            return true
        }
    }

    static func regex(_ rule: String) -> String? {
        rule.count > 2 && rule.hasPrefix("/") && rule.hasSuffix("/") ? String(rule.dropFirst().dropLast()) : nil
    }
    static func sender(_ rule: String) -> String? { rule.hasPrefix("u:") ? String(rule.dropFirst(2)) : nil }
}

/// Lays danmaku out into lanes (time-based, so seeking just works) and says where each one is when.
final class DanmakuEngine {
    private struct Placed {
        let index: Int
        let start: Double
        let lane: Int
        let width: CGFloat
        let kind: Int          // 0 scroll, 1 top, 2 bottom
    }

    private struct Key: Equatable {
        let count: Int, first: Double, width: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat
        let scale: Double, speed: Double, area: Double, filter: DanmakuFilter
    }

    private var key: Key?
    private var placed: [Placed] = []
    private var laneHeight: CGFloat = 30
    private(set) var duration: Double = 8
    private var images: [Int: CGImage] = [:]
    private var imageOrder: [Int] = []
    private var pendingImages: Set<Int> = []
    private var imageEpoch = 0
    private var imageScale: Double = 0
    private var imagePixelScale: CGFloat = 2
    private struct FontBox: @unchecked Sendable {
        let small: CTFont
        let regular: CTFont
        let large: CTFont
    }
    private var cachedFonts: FontBox?
    private let renderQueue = DispatchQueue(label: "bilimac.danmaku-render", qos: .userInitiated)
    var onImageReady: (() -> Void)?
    let fixedDuration = 4.0
    /// Bumped by every new layout: on-screen danmaku made from an older one are placed again.
    private(set) var generation = 0

    /// Text size for this player: the 字号 setting, scaled proportionally with canvas height so danmaku stay
    /// the same relative size on iPad, laptop, and external 4K/5K displays; quantized into steps so live resize
    /// doesn't redraw everything.
    static func scale(height: CGFloat, setting: Double) -> Double {
        let raw: Double
        #if os(iOS)
        if Platform.isPhone {
            // Cap effective height at 440 pt on iPhone so tall vertical-feed canvases (Featured portrait ~750pt)
            // never scale up to giant desktop 22pt+ danmaku.
            let h = min(Double(height), 440)
            raw = min(max(h / 580, 0.54), 0.76)
        } else {
            raw = min(max(Double(height) / 720, 1), 4.5)
        }
        #else
        raw = min(max(Double(height) / 720, 1), 4.5)
        #endif
        return setting * (raw * 20).rounded() / 20
    }

    static func strokePadding(for fontSize: CGFloat) -> CGFloat {
        ceil(max(2, fontSize * 0.08))
    }

    static func renderPixelScale(for scale: Double) -> CGFloat {
        if scale > 2.5 { return 1 }
        #if os(iOS)
        return Platform.isPhone ? 3 : 2
        #else
        return 2
        #endif
    }

    /// Seconds a scrolling danmaku takes to cross. Scales down slightly on narrow iPhone portrait widths
    /// so danmaku stay brisk and don't starve lanes, and scales up on wide desktop/4K screens.
    static func crossing(width: CGFloat, speed: Double) -> Double {
        let factor: Double
        if width < 600 {
            factor = max(0.68, Double(width) / 600)
        } else {
            factor = min(pow(max(Double(width) / 1000, 1), 0.7), 1.6)
        }
        return 8 / max(speed, 0.25) * factor
    }

    private func font(_ d: Danmaku, _ scale: Double) -> PlatformFont {
        let base = 22 * scale * (d.size >= 30 ? 1.2 : d.size <= 20 ? 0.8 : 1)
        return PlatformFont.systemFont(ofSize: base, weight: .semibold)
    }

    private func layout(_ list: [Danmaku], size: CGSize, insets: (top: CGFloat, bottom: CGFloat), s: AppSettings) {
        let scale = Self.scale(height: size.height, setting: s.danmakuScale)
        let k = Key(count: list.count, first: list.first?.time ?? 0, width: size.width, height: size.height,
                    top: insets.top, bottom: insets.bottom, scale: scale, speed: s.danmakuSpeed, area: s.danmakuArea,
                    filter: DanmakuFilter(s))
        guard k != key else { return }
        if imageScale != scale || k.count != key?.count || k.first != key?.first {
            images.removeAll()
            imageOrder.removeAll()
            pendingImages.removeAll()
            imageEpoch += 1
            imageScale = scale
            imagePixelScale = Self.renderPixelScale(for: scale)
            cachedFonts = Self.makeFonts(scale: scale)
        }
        key = k
        generation += 1
        let filter = DanmakuFilter.Compiled(k.filter)
        duration = Self.crossing(width: size.width, speed: s.danmakuSpeed)
        laneHeight = ceil(22 * scale * 1.4)
        // Lanes fill the picture between the bars that cover it (full screen), not under them.
        let usable = max(laneHeight, size.height - insets.top - insets.bottom)
        let lanes = max(1, Int(usable * s.danmakuArea / laneHeight))
        let fixedLanes = max(1, Int(usable * 0.5 / laneHeight))
        let W = size.width
        var scrollLast = [(start: Double, w: CGFloat, v: CGFloat)?](repeating: nil, count: lanes)
        var topLast = [Double](repeating: -100, count: fixedLanes)
        var bottomLast = [Double](repeating: -100, count: fixedLanes)
        var out: [Placed] = []
        out.reserveCapacity(list.count)
        let gap: CGFloat = ceil(24 * scale)
        for (i, d) in list.enumerated() {
            guard filter.allows(d) else { continue }
            let f = font(d, scale)
            let pad = Self.strokePadding(for: f.pointSize)
            let w = (d.text as NSString).size(withAttributes: [.font: f]).width + pad * 2
            if d.mode == 4 || d.mode == 5 {
                if d.mode == 5, let l = topLast.firstIndex(where: { d.time >= $0 + fixedDuration }) {
                    topLast[l] = d.time
                    out.append(Placed(index: i, start: d.time, lane: l, width: w, kind: 1))
                } else if d.mode == 4, let l = bottomLast.firstIndex(where: { d.time >= $0 + fixedDuration }) {
                    bottomLast[l] = d.time
                    out.append(Placed(index: i, start: d.time, lane: l, width: w, kind: 2))
                }
                continue
            }
            let v = (W + w) / CGFloat(duration)
            let lane = scrollLast.firstIndex { prev in
                guard let p = prev else { return true }
                let entered = CGFloat(d.time - p.start) * p.v >= p.w + gap
                let noCatchUp = CGFloat(p.start + duration - d.time) * v <= W
                return entered && noCatchUp
            }
            if let lane {
                scrollLast[lane] = (d.time, w, v)
                out.append(Placed(index: i, start: d.time, lane: lane, width: w, kind: 0))
            }
        }
        placed = out
    }

    private static func makeFonts(scale: Double) -> FontBox {
        let s = PlatformFont.systemFont(ofSize: CGFloat(22 * scale * 0.8), weight: .semibold) as CTFont
        let r = PlatformFont.systemFont(ofSize: CGFloat(22 * scale), weight: .semibold) as CTFont
        let l = PlatformFont.systemFont(ofSize: CGFloat(22 * scale * 1.2), weight: .semibold) as CTFont
        return FontBox(small: s, regular: r, large: l)
    }

    private static func renderBitmap(_ d: Danmaku, ctFont: CTFont, scale: Double, px: CGFloat) -> CGImage? {
        let pad = Self.strokePadding(for: CTFontGetSize(ctFont))
        let r = CGFloat((d.color >> 16) & 0xFF) / 255
        let g = CGFloat((d.color >> 8) & 0xFF) / 255
        let b = CGFloat(d.color & 0xFF) / 255
        let isDark = (r * 0.3 + g * 0.59 + b * 0.11) < 0.25
        let mineWidth = max(1.5, 1.5 * scale * 0.65)

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let fillColor = CGColor(colorSpace: cs, components: [r, g, b, 1]),
              let strokeColor = CGColor(colorSpace: cs, components: isDark ? [1, 1, 1, 0.8] : [0, 0, 0, 0.75]) else {
            return nil
        }

        let strokeAttrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(rawValue: kCTStrokeColorAttributeName as String): strokeColor,
            NSAttributedString.Key(rawValue: kCTStrokeWidthAttributeName as String): NSNumber(value: 4.0),
        ]
        let fillAttrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): fillColor,
        ]
        let strokeLine = CTLineCreateWithAttributedString(NSAttributedString(string: d.text, attributes: strokeAttrs))
        let fillLine = CTLineCreateWithAttributedString(NSAttributedString(string: d.text, attributes: fillAttrs))

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawW = CGFloat(CTLineGetTypographicBounds(fillLine, &ascent, &descent, &leading))
        let textW = ceil(rawW)
        let textH = ceil(ascent + descent)
        let w = Int(ceil((textW + pad * 2) * px))
        let h = Int(ceil((textH + pad * 2) * px))
        guard w > 0, h > 0,
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        ctx.scaleBy(x: px, y: px)
        ctx.textMatrix = .identity
        ctx.setLineJoin(.round)
        ctx.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(strokeLine, ctx)
        ctx.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(fillLine, ctx)

        if d.mine {
            let box = CGPath(
                roundedRect: CGRect(x: pad * 0.35, y: pad * 0.35, width: textW + pad * 1.3, height: textH + pad * 1.3),
                cornerWidth: 3,
                cornerHeight: 3,
                transform: nil
            )
            ctx.setStrokeColor(CGColor(srgbRed: 0.98, green: 0.45, blue: 0.6, alpha: 1))
            ctx.setLineWidth(mineWidth)
            ctx.addPath(box)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    /// True if any danmaku is currently on screen at `t` or begins within `window` seconds.
    func hasUpcoming(at t: Double, within window: Double) -> Bool {
        guard !placed.isEmpty, t.isFinite else { return false }
        var lo = 0, hi = placed.count
        let earliest = t - max(duration, fixedDuration)
        while lo < hi {
            let m = (lo + hi) / 2
            if placed[m].start < earliest { lo = m + 1 } else { hi = m }
        }
        var i = lo
        while i < placed.count, placed[i].start <= t + window {
            let p = placed[i]
            i += 1
            let life = p.kind == 0 ? duration : fixedDuration
            if t - p.start <= life { return true }
        }
        return false
    }

    struct Sprite {
        let index: Int
        let image: CGImage
        let pixelScale: CGFloat
        let kind: Int          // 0 scroll, 1 top, 2 bottom
        /// Player time it appears at, and for how long.
        let start: Double
        let duration: Double
        /// Top edge, in points from the top of the overlay.
        let y: CGFloat
        /// Left edge: where a scrolling one enters and leaves (it moves at a steady speed in between); a fixed one
        /// stays at `fromX`.
        let fromX: CGFloat
        let toX: CGFloat
    }

    /// Danmaku on screen at `t`, and those starting within `lookahead` seconds after it: returns cached images
    /// immediately and pre-rasterizes upcoming items asynchronously off the main thread.
    func sprites(size: CGSize, insets: (top: CGFloat, bottom: CGFloat), time t: Double, lookahead: Double,
                 list: [Danmaku], settings s: AppSettings) -> [Sprite] {
        guard !list.isEmpty, size.width > 50, t.isFinite else { return [] }
        layout(list, size: size, insets: insets, s: s)
        // First item that could still be on screen.
        var lo = 0, hi = placed.count
        let earliest = t - max(duration, fixedDuration)
        while lo < hi {
            let m = (lo + hi) / 2
            if placed[m].start < earliest { lo = m + 1 } else { hi = m }
        }
        let prefetchLookahead = max(lookahead * 3.0, 5.0)
        var out: [Sprite] = []
        var urgentMissing: [(index: Int, danmaku: Danmaku)] = []
        var aheadMissing: [(index: Int, danmaku: Danmaku)] = []
        var i = lo
        while i < placed.count, placed[i].start <= t + prefetchLookahead {
            let p = placed[i]
            i += 1
            let age = t - p.start
            let life = p.kind == 0 ? duration : fixedDuration
            guard age <= life else { continue }
            let visibleWindow = p.start <= t + lookahead
            if let img = images[p.index] {
                guard visibleWindow else { continue }
                let y: CGFloat, from: CGFloat, to: CGFloat
                switch p.kind {
                case 0:
                    y = insets.top + CGFloat(p.lane) * laneHeight + 4
                    from = size.width; to = -p.width
                case 1:
                    y = insets.top + CGFloat(p.lane) * laneHeight + 4
                    from = (size.width - p.width) / 2; to = from
                default:
                    y = size.height - max(insets.bottom, 48) - CGFloat(p.lane + 1) * laneHeight - 8
                    from = (size.width - p.width) / 2; to = from
                }
                out.append(Sprite(index: p.index, image: img, pixelScale: imagePixelScale, kind: p.kind, start: p.start, duration: life, y: y, fromX: from, toX: to))
            } else if !pendingImages.contains(p.index) {
                if visibleWindow {
                    if urgentMissing.count < 24 { urgentMissing.append((p.index, list[p.index])) }
                } else if urgentMissing.count + aheadMissing.count < 24 {
                    aheadMissing.append((p.index, list[p.index]))
                }
            }
        }
        let batch = Array((urgentMissing + aheadMissing).prefix(24))
        if !batch.isEmpty {
            let hasUrgent = !urgentMissing.isEmpty
            let epoch = imageEpoch
            let scale = imageScale
            let px = imagePixelScale
            let fonts = cachedFonts ?? Self.makeFonts(scale: scale)
            for item in batch { pendingImages.insert(item.index) }
            renderQueue.async { [weak self] in
                var rendered: [(Int, CGImage?)] = []
                rendered.reserveCapacity(batch.count)
                for item in batch {
                    let f = item.danmaku.size >= 30 ? fonts.large : item.danmaku.size <= 20 ? fonts.small : fonts.regular
                    let cg = Self.renderBitmap(item.danmaku, ctFont: f, scale: scale, px: px)
                    rendered.append((item.index, cg))
                }
                DispatchQueue.main.async {
                    guard let self, self.imageEpoch == epoch else { return }
                    for (idx, cg) in rendered {
                        self.pendingImages.remove(idx)
                        if let cg, self.images[idx] == nil {
                            self.images[idx] = cg
                            self.imageOrder.append(idx)
                        }
                    }
                    let maxCached = scale > 2.0 ? 600 : 3000
                    if self.images.count > maxCached {
                        let evictCount = max(1, maxCached / 3)
                        let drop = min(evictCount, self.imageOrder.count)
                        for k in self.imageOrder.prefix(drop) { self.images.removeValue(forKey: k) }
                        self.imageOrder.removeFirst(drop)
                    }
                    if hasUrgent { self.onImageReady?() }
                }
            }
        }
        return out
    }
}

struct DanmakuOverlay: View {
    @ObservedObject var controller: PlayerController
    /// Room kept clear at the top and bottom: the bars laid over the picture (full screen).
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    @ObservedObject private var settings = AppSettings.shared
    #if os(iOS)
    @ObservedObject private var extDisplay = ExternalDisplayManager.shared
    #endif
    @State private var maskOwnerID = UUID()

    private var avoiding: Bool {
        #if os(iOS)
        let extBlocked = controller.isExternalPlaybackActive || extDisplay.shouldSuppressLocalFXAndDanmaku
        #else
        let extBlocked = false
        #endif
        return settings.danmakuOn && settings.danmakuAvoidPeople && !controller.danmaku.isEmpty && !extBlocked
    }

    var body: some View {
        Group {
            if settings.danmakuOn, !controller.danmaku.isEmpty {
                DanmakuLayerView(controller: controller, avoiding: avoiding, insets: (topInset, bottomInset), ownerID: maskOwnerID)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { controller.masker.setActive(avoiding, owner: maskOwnerID) }
        .onDisappear { controller.masker.setActive(false, owner: maskOwnerID) }
        .onChange(of: avoiding) { _, on in controller.masker.setActive(on, owner: maskOwnerID) }
    }
}

/// Each danmaku is a layer that Core Animation moves along its line, in a layer whose clock is kept on the player's
/// time. The positions are worked out by the window server for the moment each frame is shown, at the display's
/// refresh (120 Hz on ProMotion), so a busy main thread can't make them step. Setting them from a display link on
/// the main thread each frame missed 4% of the frames in full screen, and the skipped steps showed while the eye
/// followed the text. The main thread now only adds and removes layers, a little ahead of time.
#if os(macOS)
private struct DanmakuLayerView: NSViewRepresentable {
    @ObservedObject var controller: PlayerController
    @ObservedObject var settings = AppSettings.shared
    let avoiding: Bool
    let insets: (top: CGFloat, bottom: CGFloat)
    let ownerID: UUID

    func makeNSView(context: Context) -> DanmakuNSView { DanmakuNSView() }

    func updateNSView(_ v: DanmakuNSView, context: Context) {
        v.ownerID = ownerID
        v.bind(controller: controller)
        v.avoiding = avoiding
        v.insets = insets
        v.maskVersion = controller.masker.version
        v.playing = controller.clock.playing
        v.render()   // a paused frame still follows seeks, settings and the people mask
    }

    static func dismantleNSView(_ v: DanmakuNSView, coordinator: ()) { v.stop() }
}

final class DanmakuNSView: NSView {
    weak var controller: PlayerController?
    var ownerID = UUID()
    var avoiding = false
    var insets: (top: CGFloat, bottom: CGFloat) = (0, 0)
    var maskVersion = -1
    var playing = false { didSet { link?.isPaused = !playing } }

    private let engine = DanmakuEngine()
    private let content = CALayer()
    private let maskContainer = CALayer()
    private let maskTop = CALayer()
    private let maskBottom = CALayer()
    private let maskLeft = CALayer()
    private let maskRight = CALayer()
    private let maskImageLayer = CALayer()
    private var live: [Int: (layer: CALayer, generation: Int)] = [:]
    private var link: CADisplayLink?
    private var maskRectKey: (size: CGSize, rect: CGRect)?
    private var maskImageVersionApplied = -1
    private var clockRate: Float = -1
    private var playingSub: AnyCancellable?
    private var jumpToken: NSObjectProtocol?
    private var maskListenerID: UUID?
    private weak var maskListenerOwner: PersonMasker?
    private var lastDanmakuDemand: Bool?
    /// Layers are added this far ahead of their start (they wait off the edge, or hidden), so adding them
    /// late by a frame or two never shows.
    private let lookahead = 0.75

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(content)
        content.anchorPoint = .zero
        content.masksToBounds = true
        maskContainer.anchorPoint = .zero
        for bar in [maskTop, maskBottom, maskLeft, maskRight] {
            bar.anchorPoint = .zero
            bar.backgroundColor = CGColor(gray: 1, alpha: 1)
            maskContainer.addSublayer(bar)
        }
        maskImageLayer.anchorPoint = .zero
        maskImageLayer.contentsGravity = .resize
        maskContainer.addSublayer(maskImageLayer)
        engine.onImageReady = { [weak self] in self?.render() }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let jumpToken { NotificationCenter.default.removeObserver(jumpToken) }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func bind(controller newController: PlayerController?) {
        guard controller !== newController else { return }
        if let maskListenerOwner, let maskListenerID {
            maskListenerOwner.removeMaskListener(maskListenerID)
        }
        if let old = controller {
            old.masker.setDanmakuDemand(false, owner: ownerID)
        }
        maskListenerID = nil
        maskListenerOwner = nil
        playingSub = nil
        lastDanmakuDemand = nil
        controller = newController
        guard let c = newController else { return }
        playing = c.clock.playing
        c.masker.setPlaying(playing)
        playingSub = c.clock.$playing.removeDuplicates().sink { [weak self] p in
            Task { @MainActor in
                guard let self else { return }
                self.playing = p
                self.controller?.masker.setPlaying(p)
                self.render()
            }
        }
        if jumpToken == nil {
            jumpToken = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] n in
                Task { @MainActor in
                    guard let self, let c = self.controller, let jumped = n.object as? AVPlayerItem, jumped === c.player.currentItem else { return }
                    self.render()
                    if !self.playing, self.avoiding { c.masker.triggerSingleMask() }
                }
            }
        }
        maskListenerOwner = c.masker
        maskListenerID = c.masker.addMaskListener { [weak self] in
            self?.refreshMaskOnly()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { stop(); return }
        if link == nil {
            // Only adds and removes layers and checks the clock; the motion itself is Core Animation's.
            let l = displayLink(target: self, selector: #selector(step))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 8, preferred: 6)
            l.isPaused = !playing
            l.add(to: .main, forMode: .common)
            link = l
        }
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        content.contentsScale = scale
        live.values.forEach { $0.layer.contentsScale = scale }
    }

    func stop() {
        link?.invalidate()
        link = nil
        playingSub = nil
        if let jumpToken { NotificationCenter.default.removeObserver(jumpToken); self.jumpToken = nil }
        if let maskListenerOwner, let maskListenerID {
            maskListenerOwner.removeMaskListener(maskListenerID)
        }
        maskListenerID = nil
        maskListenerOwner = nil
        controller?.masker.setDanmakuDemand(false, owner: ownerID)
        lastDanmakuDemand = nil
    }

    @objc private func step(_ l: CADisplayLink) { render() }

    /// Keeps the content layer's own time equal to the player's: local time = (now - beginTime) × speed + timeOffset.
    /// Re-anchored on a seek, a pause, a speed change or a stall, and if the two clocks drift apart beyond tolerance.
    private func syncClock(_ player: AVPlayer) {
        let t = player.currentTime().seconds
        guard t.isFinite, let parent = content.superlayer else { return }
        let rate = player.currentItem?.timebase.map { Float(CMTimebaseGetRate($0)) } ?? 0
        let now = CACurrentMediaTime()
        let tol = 0.015 * Double(max(rate, 1))
        if rate == clockRate, abs(content.convertTime(now, from: nil) - t) < tol { return }
        content.beginTime = parent.convertTime(now, from: nil)
        content.timeOffset = t
        content.speed = rate
        clockRate = rate
    }

    func render() {
        guard let controller else { return }
        let s = AppSettings.shared
        let size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        content.frame = bounds
        content.opacity = Float(s.danmakuOpacity)
        syncClock(controller.player)
        let currentTime = controller.player.currentTime().seconds
        let effLookahead = lookahead * Double(max(clockRate, 1))
        let sprites = engine.sprites(size: size, insets: insets, time: currentTime,
                                     lookahead: effLookahead, list: controller.danmaku, settings: s)
        let activeDM = avoiding && (!sprites.isEmpty || engine.hasUpcoming(at: currentTime, within: 2.0))
        if activeDM != lastDanmakuDemand {
            lastDanmakuDemand = activeDM
            controller.masker.setDanmakuDemand(activeDM, owner: ownerID)
        }
        let generation = engine.generation
        var keep = Set<Int>()
        keep.reserveCapacity(sprites.count)
        let scale = window?.backingScaleFactor ?? 2
        for sp in sprites {
            keep.insert(sp.index)
            if let have = live[sp.index], have.generation == generation { continue }
            let l = live[sp.index]?.layer ?? {
                let l = CALayer()
                l.anchorPoint = .zero
                l.contentsScale = scale
                content.addSublayer(l)
                return l
            }()
            live[sp.index] = (l, generation)
            l.contents = sp.image
            l.bounds = CGRect(x: 0, y: 0, width: CGFloat(sp.image.width) / sp.pixelScale, height: CGFloat(sp.image.height) / sp.pixelScale)
            l.removeAllAnimations()
            // Outside its time the layer shows its own values: off the right edge, or hidden.
            // beginTime 0 would mean "now" to Core Animation, hence the floor.
            let begin = max(sp.start, 0.0001)
            if sp.kind == 0 {
                l.position = CGPoint(x: size.width + 1, y: sp.y)
                let a = CABasicAnimation(keyPath: "position.x")
                a.fromValue = sp.fromX
                a.toValue = sp.toX
                a.beginTime = begin
                a.duration = sp.duration
                a.isRemovedOnCompletion = false
                // At the display's full rate (120 Hz on ProMotion), not the 60 the system may otherwise pick.
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                l.add(a, forKey: "move")
            } else {
                l.position = CGPoint(x: sp.fromX, y: sp.y)
                l.opacity = 0
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 1
                a.toValue = 1
                a.beginTime = begin
                a.duration = sp.duration
                a.isRemovedOnCompletion = false
                l.add(a, forKey: "show")
            }
        }
        if live.count != keep.count {
            for (i, l) in live where !keep.contains(i) {
                l.layer.removeFromSuperlayer()
                live[i] = nil
            }
        }
        updateMask(size: size)
    }

    private func refreshMaskOnly() {
        guard let controller else { return }
        maskVersion = controller.masker.version
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMask(size: bounds.size)
        CATransaction.commit()
    }

    /// Cuts people out via GPU composite layers: 4 opaque white letterbox bars + inverted alpha CGImage mask layer.
    private func updateMask(size: CGSize) {
        guard avoiding, let controller, let m = controller.masker.mask, size.width > 0, size.height > 0 else {
            if content.mask != nil { content.mask = nil; maskRectKey = nil; maskImageVersionApplied = -1 }
            return
        }
        let rect = pictureRect(in: size, video: controller.video)
        if maskRectKey?.size != size || maskRectKey?.rect != rect {
            maskRectKey = (size, rect)
            maskContainer.frame = CGRect(origin: .zero, size: size)
            let topH = max(0, rect.minY)
            let bottomH = max(0, size.height - rect.maxY)
            let leftW = max(0, rect.minX)
            let rightW = max(0, size.width - rect.maxX)
            maskTop.frame = CGRect(x: 0, y: 0, width: size.width, height: topH)
            maskBottom.frame = CGRect(x: 0, y: rect.maxY, width: size.width, height: bottomH)
            maskLeft.frame = CGRect(x: 0, y: rect.minY, width: leftW, height: rect.height)
            maskRight.frame = CGRect(x: rect.maxX, y: rect.minY, width: rightW, height: rect.height)
            maskImageLayer.frame = rect
        }
        if maskImageVersionApplied != maskVersion || maskImageLayer.contents == nil {
            maskImageVersionApplied = maskVersion
            maskImageLayer.contents = m
        }
        if content.mask !== maskContainer { content.mask = maskContainer }
    }
}
#elseif os(iOS)
private struct DanmakuLayerView: UIViewRepresentable {
    @ObservedObject var controller: PlayerController
    @ObservedObject var settings = AppSettings.shared
    let avoiding: Bool
    let insets: (top: CGFloat, bottom: CGFloat)
    let ownerID: UUID

    func makeUIView(context: Context) -> DanmakuUIView { DanmakuUIView() }

    func updateUIView(_ v: DanmakuUIView, context: Context) {
        v.ownerID = ownerID
        v.bind(controller: controller)
        v.avoiding = avoiding
        v.insets = insets
        v.maskVersion = controller.masker.version
        v.playing = controller.clock.playing
        v.render()
    }

    static func dismantleUIView(_ v: DanmakuUIView, coordinator: ()) { v.stop() }
}

final class DanmakuUIView: UIView {
    weak var controller: PlayerController?
    var ownerID = UUID()
    var avoiding = false
    var insets: (top: CGFloat, bottom: CGFloat) = (0, 0)
    var maskVersion = -1
    var playing = false { didSet { link?.isPaused = !playing || isBackgrounded } }

    private let engine = DanmakuEngine()
    private let content = CALayer()
    private let maskContainer = CALayer()
    private let maskTop = CALayer()
    private let maskBottom = CALayer()
    private let maskLeft = CALayer()
    private let maskRight = CALayer()
    private let maskImageLayer = CALayer()
    private var live: [Int: (layer: CALayer, generation: Int)] = [:]
    private var link: CADisplayLink?
    private var maskRectKey: (size: CGSize, rect: CGRect)?
    private var maskImageVersionApplied = -1
    private var clockRate: Float = -1
    private let lookahead = 0.75
    private var playingSub: AnyCancellable?
    private var jumpToken: NSObjectProtocol?
    private var maskListenerID: UUID?
    private weak var maskListenerOwner: PersonMasker?
    private var lastDanmakuDemand: Bool?
    private var isBackgrounded = false
    private var lifecycleTokens: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        layer.addSublayer(content)
        content.anchorPoint = .zero
        content.masksToBounds = true
        maskContainer.anchorPoint = .zero
        for bar in [maskTop, maskBottom, maskLeft, maskRight] {
            bar.anchorPoint = .zero
            bar.backgroundColor = CGColor(gray: 1, alpha: 1)
            maskContainer.addSublayer(bar)
        }
        maskImageLayer.anchorPoint = .zero
        maskImageLayer.contentsGravity = .resize
        maskContainer.addSublayer(maskImageLayer)
        engine.onImageReady = { [weak self] in self?.render() }
        let nc = NotificationCenter.default
        let enterBg: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isBackgrounded = true
                self.link?.isPaused = true
            }
        }
        let wakeFg: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isBackgrounded = false
                self.link?.isPaused = !self.playing
                self.render()
            }
        }
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: enterBg))
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main, using: wakeFg))
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: wakeFg))
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        lifecycleTokens.forEach(NotificationCenter.default.removeObserver)
        if let jumpToken { NotificationCenter.default.removeObserver(jumpToken) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    func bind(controller newController: PlayerController?) {
        guard controller !== newController else { return }
        if let maskListenerOwner, let maskListenerID {
            maskListenerOwner.removeMaskListener(maskListenerID)
        }
        if let old = controller {
            old.masker.setDanmakuDemand(false, owner: ownerID)
        }
        maskListenerID = nil
        maskListenerOwner = nil
        playingSub = nil
        lastDanmakuDemand = nil
        controller = newController
        guard let c = newController else { return }
        playing = c.clock.playing
        c.masker.setPlaying(playing)
        playingSub = c.clock.$playing.removeDuplicates().sink { [weak self] p in
            Task { @MainActor in
                guard let self else { return }
                self.playing = p
                self.controller?.masker.setPlaying(p)
                self.render()
            }
        }
        if jumpToken == nil {
            jumpToken = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] n in
                Task { @MainActor in
                    guard let self, let c = self.controller, let jumped = n.object as? AVPlayerItem, jumped === c.player.currentItem else { return }
                    self.render()
                    if !self.playing, self.avoiding { c.masker.triggerSingleMask() }
                }
            }
        }
        maskListenerOwner = c.masker
        maskListenerID = c.masker.addMaskListener { [weak self] in
            self?.refreshMaskOnly()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { stop(); return }
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(step))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 8, preferred: 6)
            l.isPaused = !playing || isBackgrounded
            l.add(to: .main, forMode: .common)
            link = l
        }
        let s = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        content.contentsScale = s
        live.values.forEach { $0.layer.contentsScale = s }
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        render()
    }

    func stop() {
        link?.invalidate()
        link = nil
        playingSub = nil
        if let jumpToken { NotificationCenter.default.removeObserver(jumpToken); self.jumpToken = nil }
        if let maskListenerOwner, let maskListenerID {
            maskListenerOwner.removeMaskListener(maskListenerID)
        }
        maskListenerID = nil
        maskListenerOwner = nil
        controller?.masker.setDanmakuDemand(false, owner: ownerID)
        lastDanmakuDemand = nil
    }

    @objc private func step(_ l: CADisplayLink) { render() }

    private func syncClock(_ player: AVPlayer) {
        let t = player.currentTime().seconds
        guard t.isFinite, let parent = content.superlayer else { return }
        let rate = player.currentItem?.timebase.map { Float(CMTimebaseGetRate($0)) } ?? 0
        let now = CACurrentMediaTime()
        let tol = 0.015 * Double(max(rate, 1))
        if rate == clockRate, abs(content.convertTime(now, from: nil) - t) < tol { return }
        content.beginTime = parent.convertTime(now, from: nil)
        content.timeOffset = t
        content.speed = rate
        clockRate = rate
    }

    func render() {
        guard let controller else { return }
        let s = AppSettings.shared
        let size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        content.frame = bounds
        content.opacity = Float(s.danmakuOpacity)
        syncClock(controller.player)
        let currentTime = controller.player.currentTime().seconds
        let effLookahead = lookahead * Double(max(clockRate, 1))
        let sprites = engine.sprites(size: size, insets: insets, time: currentTime,
                                     lookahead: effLookahead, list: controller.danmaku, settings: s)
        let activeDM = avoiding && (!sprites.isEmpty || engine.hasUpcoming(at: currentTime, within: 2.0))
        if activeDM != lastDanmakuDemand {
            lastDanmakuDemand = activeDM
            controller.masker.setDanmakuDemand(activeDM, owner: ownerID)
        }
        let generation = engine.generation
        var keep = Set<Int>()
        keep.reserveCapacity(sprites.count)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        for sp in sprites {
            keep.insert(sp.index)
            if let have = live[sp.index], have.generation == generation { continue }
            let l = live[sp.index]?.layer ?? {
                let l = CALayer()
                l.anchorPoint = .zero
                l.contentsScale = scale
                content.addSublayer(l)
                return l
            }()
            live[sp.index] = (l, generation)
            l.contents = sp.image
            l.bounds = CGRect(x: 0, y: 0, width: CGFloat(sp.image.width) / sp.pixelScale, height: CGFloat(sp.image.height) / sp.pixelScale)
            l.removeAllAnimations()
            let begin = max(sp.start, 0.0001)
            if sp.kind == 0 {
                l.position = CGPoint(x: size.width + 1, y: sp.y)
                let a = CABasicAnimation(keyPath: "position.x")
                a.fromValue = sp.fromX
                a.toValue = sp.toX
                a.beginTime = begin
                a.duration = sp.duration
                a.isRemovedOnCompletion = false
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                l.add(a, forKey: "move")
            } else {
                l.position = CGPoint(x: sp.fromX, y: sp.y)
                l.opacity = 0
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 1
                a.toValue = 1
                a.beginTime = begin
                a.duration = sp.duration
                a.isRemovedOnCompletion = false
                l.add(a, forKey: "show")
            }
        }
        if live.count != keep.count {
            for (i, l) in live where !keep.contains(i) {
                l.layer.removeFromSuperlayer()
                live[i] = nil
            }
        }
        updateMask(size: size)
    }

    private func refreshMaskOnly() {
        guard let controller else { return }
        maskVersion = controller.masker.version
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMask(size: bounds.size)
        CATransaction.commit()
    }

    private func updateMask(size: CGSize) {
        guard avoiding, let controller, let m = controller.masker.mask, size.width > 0, size.height > 0 else {
            if content.mask != nil { content.mask = nil; maskRectKey = nil; maskImageVersionApplied = -1 }
            return
        }
        let rect = pictureRect(in: size, video: controller.video)
        if maskRectKey?.size != size || maskRectKey?.rect != rect {
            maskRectKey = (size, rect)
            maskContainer.frame = CGRect(origin: .zero, size: size)
            let topH = max(0, rect.minY)
            let bottomH = max(0, size.height - rect.maxY)
            let leftW = max(0, rect.minX)
            let rightW = max(0, size.width - rect.maxX)
            maskTop.frame = CGRect(x: 0, y: 0, width: size.width, height: topH)
            maskBottom.frame = CGRect(x: 0, y: rect.maxY, width: size.width, height: bottomH)
            maskLeft.frame = CGRect(x: 0, y: rect.minY, width: leftW, height: rect.height)
            maskRight.frame = CGRect(x: rect.maxX, y: rect.minY, width: rightW, height: rect.height)
            maskImageLayer.frame = rect
        }
        if maskImageVersionApplied != maskVersion || maskImageLayer.contents == nil {
            maskImageVersionApplied = maskVersion
            maskImageLayer.contents = m
        }
        if content.mask !== maskContainer { content.mask = maskContainer }
    }
}
#endif

/// Where the picture sits inside the overlay (the layer letterboxes with resizeAspect).
private func pictureRect(in size: CGSize, video v: DashTrack?) -> CGRect {
    let bounds = CGRect(origin: .zero, size: size)
    guard let v, v.width > 0, v.height > 0 else { return bounds }
    return AVMakeRect(aspectRatio: CGSize(width: v.width, height: v.height), insideRect: bounds)
}
