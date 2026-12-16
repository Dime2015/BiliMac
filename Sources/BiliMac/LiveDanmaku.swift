import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Scrolling danmaku for live rooms. Unlike a video's list, live danmaku only ever arrive: each one gets its
/// lane once, when it arrives, and keeps it, so nothing on screen jumps when more come in. Text is drawn to an
/// image once; every frame only moves images. Not observable: nothing here makes SwiftUI rebuild the page.
@MainActor
final class LiveDanmakuLayer {
    private struct Item {
        let image: CGImage
        let width: CGFloat
        let pixelScale: CGFloat
        let lane: Int
        let laneHeight: CGFloat
        let start: Double
        let speed: CGFloat
    }

    @MainActor
    final class Activity: ObservableObject {
        @Published fileprivate(set) var active = false
    }

    let activity = Activity()
    private var items: [Item] = []
    private var size: CGSize = .zero
    private var filter: DanmakuFilter.Compiled?
    private var lastScale: Double = 0

    private var settings: AppSettings { AppSettings.shared }
    private var effectiveScale: Double { DanmakuEngine.scale(height: size.height, setting: settings.danmakuScale) }
    private var duration: Double { DanmakuEngine.crossing(width: size.width, speed: settings.danmakuSpeed) }
    private var laneHeight: CGFloat { ceil(22 * effectiveScale * 1.4) }

    func add(_ text: String, color: UInt32, at now: Double) {
        guard size.width > 50 else { return }
        let scale = effectiveScale
        let lh = laneHeight
        let f = DanmakuFilter(settings)
        if filter?.filter != f { filter = DanmakuFilter.Compiled(f) }
        guard filter?.allows(Danmaku(time: 0, mode: 1, size: 25, color: color, text: text)) ?? true,
              let (image, width, pixelScale) = Self.render(text, color: color, scale: scale) else { return }
        let W = size.width
        let speed = (W + width) / CGFloat(duration)
        let topMargin: CGFloat = Platform.isPhone ? 24 : 4
        let usableH = max(lh, size.height - topMargin - 8)
        let lanes = max(1, Int(usableH * settings.danmakuArea / lh))
        // First lane whose last item has fully come in and that this one won't catch up with before it leaves.
        var lastInLane = [Item?](repeating: nil, count: lanes)
        for it in items where it.lane < lanes { lastInLane[it.lane] = it }
        let gap: CGFloat = ceil(24 * scale)
        guard let lane = lastInLane.indices.first(where: { l in
            guard let p = lastInLane[l] else { return true }
            let entered = CGFloat(now - p.start) * p.speed >= p.width + gap
            let noCatchUp = CGFloat(p.start + duration - now) * speed <= W
            return entered && noCatchUp
        }) else { return }   // a full screen: drop it rather than pile up
        items.append(Item(image: image, width: width, pixelScale: pixelScale, lane: lane, laneHeight: lh, start: now, speed: speed))
        if !activity.active { activity.active = true }
    }

    func draw(_ gc: inout GraphicsContext, size: CGSize, now: Double) {
        self.size = size
        let curScale = effectiveScale
        if lastScale > 0 && abs(curScale - lastScale) > 0.01 {
            items.removeAll()
        }
        lastScale = curScale
        gc.opacity = settings.danmakuOpacity
        items.removeAll { CGFloat(now - $0.start) * $0.speed > size.width + $0.width }
        if items.isEmpty && activity.active {
            Task { @MainActor [activity] in
                if activity.active { activity.active = false }
            }
        }
        let topMargin: CGFloat = Platform.isPhone ? 24 : 4
        for it in items {
            let x = size.width - CGFloat(now - it.start) * it.speed
            gc.draw(Image(decorative: it.image, scale: it.pixelScale), at: CGPoint(x: x, y: CGFloat(it.lane) * it.laneHeight + topMargin), anchor: .topLeading)
        }
    }

    func clear() {
        items.removeAll()
        if activity.active { activity.active = false }
    }

    private static func render(_ text: String, color: UInt32, scale: Double) -> (CGImage, CGFloat, CGFloat)? {
        let fontSize = CGFloat(22 * scale)
        let pad = DanmakuEngine.strokePadding(for: fontSize)
        let px = DanmakuEngine.renderPixelScale(for: scale)
        let font = PlatformFont.systemFont(ofSize: fontSize, weight: .semibold)
        let r = CGFloat((color >> 16) & 0xFF) / 255
        let g = CGFloat((color >> 8) & 0xFF) / 255
        let b = CGFloat(color & 0xFF) / 255
        let c = PlatformColor(red: r, green: g, blue: b, alpha: 1)
        let str = text as NSString
        let sz = str.size(withAttributes: [.font: font])
        let dark = (r * 0.3 + g * 0.59 + b * 0.11) < 0.25
        let stroke: PlatformColor = dark ? .white.withAlphaComponent(0.8) : .black.withAlphaComponent(0.75)
        #if os(macOS)
        let w = Int(ceil(sz.width + pad * 2) * px), h = Int(ceil(sz.height + pad * 2) * px)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: px, y: px)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        str.draw(at: CGPoint(x: pad, y: pad), withAttributes: [.font: font, .strokeColor: stroke, .strokeWidth: 4])
        str.draw(at: CGPoint(x: pad, y: pad), withAttributes: [.font: font, .foregroundColor: c])
        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage() else { return nil }
        #else
        let w = ceil(sz.width + pad * 2), h = ceil(sz.height + pad * 2)
        guard w > 0, h > 0 else { return nil }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = px
        fmt.opaque = false
        guard let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image(actions: { _ in
            str.draw(at: CGPoint(x: pad, y: pad), withAttributes: [.font: font, .strokeColor: stroke, .strokeWidth: 4])
            str.draw(at: CGPoint(x: pad, y: pad), withAttributes: [.font: font, .foregroundColor: c])
        }).cgImage else { return nil }
        #endif
        return (img, sz.width + pad * 2, px)
    }
}

/// Draws the layer only while live danmaku are on screen and app is active (0 fps when quiet/backgrounded).
struct LiveDanmakuCanvas: View {
    let layer: LiveDanmakuLayer
    @ObservedObject private var activity: LiveDanmakuLayer.Activity
    @State private var backgrounded = false

    init(layer: LiveDanmakuLayer) {
        self.layer = layer
        self.activity = layer.activity
    }

    var body: some View {
        TimelineView(.animation(paused: !activity.active || backgrounded)) { ctx in
            Canvas { gc, size in
                layer.draw(&gc, size: size, now: ctx.date.timeIntervalSinceReferenceDate)
            }
        }
        .allowsHitTesting(false)
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            backgrounded = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            backgrounded = false
        }
        #endif
    }
}
