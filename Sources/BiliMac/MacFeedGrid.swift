#if os(macOS)
import AppKit
import Combine
import CoreText
import QuartzCore
import SwiftUI
#if canImport(BiliMacState)
import BiliMacState
#endif

// MARK: - SwiftUI Bridge

/// Native AppKit recycled video-feed scroll view for macOS (`NSScrollView` + pure-`CALayer`
/// recycled `NativeVideoCardSlot` pool + off-main-thread CoreText bitmap cache + Combine `PagedList` observation).
/// Eliminates SwiftUI `LazyVGrid` per-scroll layout/AttributeGraph rebuilding and AppKit child `NSView`/AutoLayout
/// overhead, keeping header layout isolated cleanly above the recycled card grid.
struct MacFeedScrollView<Header: View>: NSViewRepresentable {
    let list: PagedList
    var ranked: Bool = false
    var isHomeRecommend: Bool = false
    var emptyText: String = L("这里还没有内容")
    var removeAction: ((VideoCard) -> Void)? = nil
    var onOpen: ((VideoCard) -> Void)? = nil
    var pagePadH: CGFloat = 24
    var topPad: CGFloat = 0
    var bottomPad: CGFloat = 28
    var headerSpacing: CGFloat = 12
    var headerKey: AnyHashable = 0
    @ViewBuilder var header: () -> Header

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        PlatformImage.refreshDisplayColorSpace()

        let scrollView = FeedScrollView()
        let clip = FeedClipView()
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        scrollView.contentView = clip

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .automatic
        scrollView.horizontalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = true

        let doc = FlippedFeedDocumentView(headerKey: headerKey, headerRoot: wrappedHeader())
        scrollView.documentView = doc
        scrollView.pointerDelegate = doc.gridViewRef
        context.coordinator.attach(scrollView: scrollView, documentView: doc)
        syncConfig(context: context, doc: doc, scrollView: scrollView)
        return scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let doc = scrollView.documentView as? FlippedFeedDocumentView else { return }
        doc.updateHeaderIfNeeded(key: headerKey) { wrappedHeader() }
        syncConfig(context: context, doc: doc, scrollView: scrollView)
    }

    private func wrappedHeader() -> AnyView {
        AnyView(header().environmentObject(AppModel.shared).tint(Theme.pink))
    }

    private func syncConfig(context: Context, doc: FlippedFeedDocumentView, scrollView: NSScrollView) {
        doc.configure(
            pagePadH: pagePadH,
            topPad: topPad,
            bottomPad: bottomPad,
            headerSpacing: headerSpacing,
            ranked: ranked,
            isHomeRecommend: isHomeRecommend,
            emptyText: emptyText,
            removeAction: removeAction,
            onOpen: onOpen
        )
        context.coordinator.bind(list: list, in: scrollView, doc: doc)
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var scrollView: NSScrollView?
        private weak var doc: FlippedFeedDocumentView?
        private(set) weak var list: PagedList?
        private var cancellables: Set<AnyCancellable> = []
        private var boundsToken: NSObjectProtocol?
        private var frameToken: NSObjectProtocol?
        private var pendingUpdate = false

        deinit {
            if let boundsToken { NotificationCenter.default.removeObserver(boundsToken) }
            if let frameToken { NotificationCenter.default.removeObserver(frameToken) }
        }

        fileprivate func attach(scrollView: NSScrollView, documentView: FlippedFeedDocumentView) {
            self.scrollView = scrollView
            self.doc = documentView
            let nc = NotificationCenter.default
            boundsToken = nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                onMainThread {
                    self?.doc?.handleViewportScrolled()
                }
            }
            frameToken = nc.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                onMainThread {
                    self?.doc?.handleContainerResized()
                }
            }
        }

        fileprivate func bind(list newList: PagedList, in scrollView: NSScrollView, doc: FlippedFeedDocumentView) {
            let switched = (list !== newList)
            if switched {
                list = newList
                cancellables.removeAll()
                doc.attachList(newList, resetScroll: true)

                newList.$items.sink { [weak self] _ in
                    self?.scheduleDataRefresh()
                }.store(in: &cancellables)
                newList.$loading.sink { [weak self] _ in
                    self?.scheduleDataRefresh()
                }.store(in: &cancellables)
                newList.$error.sink { [weak self] _ in
                    self?.scheduleDataRefresh()
                }.store(in: &cancellables)
                newList.$exhausted.sink { [weak self] _ in
                    self?.scheduleDataRefresh()
                }.store(in: &cancellables)
            }
            if newList.isEmptyAndIdle {
                Task { @MainActor in
                    await newList.loadMore()
                }
            }
        }

        private func scheduleDataRefresh() {
            guard !pendingUpdate else { return }
            pendingUpdate = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingUpdate = false
                self.doc?.syncFromList()
            }
        }
    }
}

// MARK: - Appearance & Color Palette

private enum MacFeedPalette {
    static let pinkCG = CGColor(srgbRed: 0.984, green: 0.447, blue: 0.6, alpha: 1.0) // #FB7299
    static let badgeBGCG = pinkCG
    static let durationBGCG = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.62)
    static let whiteCG = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let placeholderDark = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
    static let placeholderLight = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08)

    static let avatarBorderDark = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
    static let avatarBorderLight = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10)
    static let textDarkCG = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let textLightCG = CGColor(srgbRed: 0x18 / 255.0, green: 0x19 / 255.0, blue: 0x1C / 255.0, alpha: 1)
    static let metaDarkCG = CGColor(srgbRed: 0xA7 / 255.0, green: 0xA7 / 255.0, blue: 0xA7 / 255.0, alpha: 1)
    static let metaLightCG = CGColor(srgbRed: 0x7D / 255.0, green: 0x82 / 255.0, blue: 0x8A / 255.0, alpha: 1)

    static let elevatedDarkCG = CGColor(srgbRed: 0x1F / 255.0, green: 0x1F / 255.0, blue: 0x1F / 255.0, alpha: 1)
    static let elevatedLightCG = CGColor(srgbRed: 0xFB / 255.0, green: 0xEE / 255.0, blue: 0xF2 / 255.0, alpha: 1)
    static let shadowDarkCG = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55)
    static let shadowLightCG = CGColor(srgbRed: 0x6B / 255.0, green: 0x2A / 255.0, blue: 0x40 / 255.0, alpha: 0.16)

    @MainActor
    static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func textCGColor(isDark: Bool) -> CGColor { isDark ? textDarkCG : textLightCG }
    static func metaCGColor(isDark: Bool) -> CGColor { isDark ? metaDarkCG : metaLightCG }
    static func elevatedCGColor(isDark: Bool) -> CGColor { isDark ? elevatedDarkCG : elevatedLightCG }
    static func shadowCGColor(isDark: Bool) -> CGColor { isDark ? shadowDarkCG : shadowLightCG }

    @MainActor
    static func text2Color(isDark: Bool) -> NSColor {
        isDark ? NSColor(hex: 0xB3B3B3) : NSColor(hex: 0x61666D)
    }

    @MainActor
    static func text3Color(isDark: Bool) -> NSColor {
        isDark ? NSColor(hex: 0x7A7A7A) : NSColor(hex: 0x9499A0)
    }

    @MainActor
    private static var playIconCache: [String: CGImage] = [:]

    @MainActor
    static func playIconCGImage(scale: CGFloat, isDark: Bool) -> CGImage? {
        let s = max(1, Int(scale.rounded()))
        let key = "\(s)-\(isDark ? 1 : 0)"
        if let hit = playIconCache[key] { return hit }
        let color: NSColor = isDark ? .black : .white
        let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        guard let sym = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        let sz = sym.size
        let fScale = CGFloat(s)
        let pxW = max(1, Int(ceil(sz.width * fScale)))
        let pxH = max(1, Int(ceil(sz.height * fScale)))
        let cs = PlatformImage.displayColorSpace
        guard let ctx = CGContext(
                  data: nil,
                  width: pxW,
                  height: pxH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        ctx.scaleBy(x: fScale, y: fScale)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let rect = NSRect(origin: .zero, size: sz)
        sym.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        color.setFill()
        rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        playIconCache[key] = cg
        return cg
    }
}

// MARK: - Precomputed Card Render Model (Sendable Value Type)

private struct CardRenderModel: Sendable {
    let card: VideoCard
    let rank: Int?
    let renderKey: String
    let thumbURL: URL?
    let avatarURL: URL?
    let ownerInitial: String
    let avatarColorIndex: Int
    let cleanTitle: String
    let highlights: [String]
    let badge: String?
    let durationText: String?
    let progressFraction: CGFloat?
    let rankLeadText: String?
    let rankLeadWidth: CGFloat
    let ownerText: String
    let ownerMid: Int?
    let ownerWidth: CGFloat
    let tailText: String?

    @MainActor
    static func build(card: VideoCard, rank: Int?) -> CardRenderModel {
        let progFrac: CGFloat?
        if let p = card.progress, let d = card.duration, d > 0, p != 0 {
            progFrac = p < 0 ? 1 : min(1, max(0, CGFloat(p) / CGFloat(d)))
        } else {
            progFrac = nil
        }

        let cleanTitle = card.title
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")

        let badge = (card.badge?.isEmpty == false) ? card.badge : nil
        let durText = (card.duration ?? 0) > 0 ? formatDuration(card.duration) : nil

        let rankLeadText = rank.map { "No.\($0) · " }
        let rankLeadWidth = rankLeadText.map { ceil(CardTextCache.measureWidth($0, font: CardTextFonts.meta)) } ?? 0

        let ownerText = card.owner
        let ownerWidth = ownerText.isEmpty ? 0 : ceil(CardTextCache.measureWidth(ownerText, font: CardTextFonts.meta))
        let ownerInitial = String(ownerText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
        var h = 0
        for u in ownerText.unicodeScalars { h = h &* 31 &+ Int(u.value) }
        let colorIdx = abs(h)

        var tailParts: [String] = []
        if rank == nil, let r = card.reason, !r.isEmpty {
            tailParts.append(r)
        }
        if let v = card.views {
            tailParts.append(Lf("%@ 播放", "\(formatCount(v))"))
        }
        if rank == nil {
            if let d = card.viewedAt {
                tailParts.append(formatRelativeDate(d))
            } else if let d = card.pubdate {
                tailParts.append(formatRelativeDate(d))
            }
        }
        let tailText: String? = tailParts.isEmpty ? nil : ((ownerText.isEmpty ? "" : " · ") + tailParts.joined(separator: " · "))

        let thumbURL = thumbnail(card.cover, width: 560)
        let avatarURL = avatarThumbnail(card.ownerFace, size: 48)
        let progTag = card.progress.map(String.init) ?? ""
        let key = "\(card.bvid)|\(rank ?? -1)|\(thumbURL?.absoluteString ?? "")|\(avatarURL?.absoluteString ?? "")|\(progTag)|\(card.highlights.count)"

        return CardRenderModel(
            card: card,
            rank: rank,
            renderKey: key,
            thumbURL: thumbURL,
            avatarURL: avatarURL,
            ownerInitial: ownerInitial,
            avatarColorIndex: colorIdx,
            cleanTitle: cleanTitle,
            highlights: card.highlights,
            badge: badge,
            durationText: durText,
            progressFraction: progFrac,
            rankLeadText: rankLeadText,
            rankLeadWidth: rankLeadWidth,
            ownerText: ownerText,
            ownerMid: card.ownerMid,
            ownerWidth: ownerWidth,
            tailText: tailText
        )
    }
}

// MARK: - CoreText & Pill Bitmap Caches (Off-Main-Thread Prefetch)

private enum CardTextFonts {
    nonisolated(unsafe) static let title: CTFont = NSFont.systemFont(ofSize: 14, weight: .bold) as CTFont
    nonisolated(unsafe) static let meta: CTFont = NSFont.systemFont(ofSize: 12.5, weight: .regular) as CTFont
    nonisolated(unsafe) static let badge: CTFont = NSFont.systemFont(ofSize: 10.5, weight: .bold) as CTFont
    nonisolated(unsafe) static let duration: CTFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium) as CTFont
    nonisolated(unsafe) static let avatarInitial: CTFont = NSFont.systemFont(ofSize: 9.5, weight: .bold) as CTFont
}

private final class AvatarFallbackCache: @unchecked Sendable {
    static let shared = AvatarFallbackCache()
    private static let size: CGFloat = 18
    private static let palette: [(CGFloat, CGFloat, CGFloat)] = [
        (0x5B / 255.0, 0x6E / 255.0, 0xE1 / 255.0),
        (0x3D / 255.0, 0x8B / 255.0, 0x8B / 255.0),
        (0x8F / 255.0, 0x56 / 255.0, 0xA3 / 255.0),
        (0xC8 / 255.0, 0x6D / 255.0, 0x51 / 255.0),
        (0x4E / 255.0, 0x80 / 255.0, 0x68 / 255.0),
        (0x9E / 255.0, 0x5A / 255.0, 0x78 / 255.0),
        (0x4B / 255.0, 0x77 / 255.0, 0xA8 / 255.0),
    ]
    private let cache = NSCache<NSString, CGImage>()

    init() { cache.countLimit = 180 }

    func image(initial: String, colorIndex: Int, scale: CGFloat) -> CGImage? {
        let s = max(1, Int(scale.rounded()))
        let idx = abs(colorIndex) % Self.palette.count
        let key = "\(initial)|\(idx)|\(s)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let fScale = CGFloat(s)
        let dim = max(1, Int(ceil(Self.size * fScale)))
        guard let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PlatformImage.displayColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.scaleBy(x: fScale, y: fScale)
        ctx.textMatrix = .identity
        let (r, g, b) = Self.palette[idx]
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: Self.size, height: Self.size))

        if !initial.isEmpty {
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: CardTextFonts.avatarInitial,
                kCTForegroundColorAttributeName: MacFeedPalette.whiteCG,
            ]
            if let attrStr = CFAttributedStringCreate(nil, initial as CFString, attrs as CFDictionary) {
                let line = CTLineCreateWithAttributedString(attrStr)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
                ctx.textPosition = CGPoint(x: (Self.size - w) * 0.5, y: (Self.size - (ascent - descent)) * 0.5)
                CTLineDraw(line, ctx)
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        cache.setObject(cg, forKey: key)
        return cg
    }
}

private struct PillEntry: @unchecked Sendable {
    let image: CGImage
    let size: CGSize
}

private final class PillImageCache: @unchecked Sendable {
    static let shared = PillImageCache()
    private let cache = NSCache<NSString, PillBox>()
    private final class PillBox: NSObject {
        let entry: PillEntry
        init(_ entry: PillEntry) { self.entry = entry }
    }

    init() {
        cache.countLimit = 200
    }

    func badge(text: String, scale: CGFloat) -> PillEntry? {
        let s = max(1, Int(scale.rounded()))
        let key = "b|\(s)|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.entry }
        guard let entry = renderPill(text: text, font: CardTextFonts.badge, bg: MacFeedPalette.badgeBGCG, padH: 6, height: 17, cornerRadius: 4, scale: s) else {
            return nil
        }
        cache.setObject(PillBox(entry), forKey: key)
        return entry
    }

    func duration(text: String, scale: CGFloat) -> PillEntry? {
        let s = max(1, Int(scale.rounded()))
        let key = "d|\(s)|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.entry }
        guard let entry = renderPill(text: text, font: CardTextFonts.duration, bg: MacFeedPalette.durationBGCG, padH: 5, height: 16, cornerRadius: 4, scale: s) else {
            return nil
        }
        cache.setObject(PillBox(entry), forKey: key)
        return entry
    }

    private func renderPill(text: String, font: CTFont, bg: CGColor, padH: CGFloat, height: CGFloat, cornerRadius: CGFloat, scale: Int) -> PillEntry? {
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: MacFeedPalette.whiteCG,
        ]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else { return nil }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let pillW = ceil(textW) + padH * 2
        let fScale = CGFloat(scale)
        let pxW = max(1, Int(ceil(pillW * fScale)))
        let pxH = max(1, Int(ceil(height * fScale)))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PlatformImage.displayColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.scaleBy(x: fScale, y: fScale)
        ctx.textMatrix = .identity

        let rect = CGRect(x: 0, y: 0, width: pillW, height: height)
        let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bg)
        ctx.fillPath()

        let textX = (pillW - textW) * 0.5
        let baselineY = (height - (ascent - descent)) * 0.5
        ctx.textPosition = CGPoint(x: textX, y: baselineY)
        CTLineDraw(line, ctx)

        guard let cg = ctx.makeImage() else { return nil }
        return PillEntry(image: cg, size: CGSize(width: pillW, height: height))
    }
}

private final class CardTextCache: @unchecked Sendable {
    static let shared = CardTextCache()
    static let stripHeight: CGFloat = 70 // 40pt title area + 8pt gap + 22pt meta row (with 18pt avatar)

    private let cache = NSCache<NSString, CGImage>()
    private let lock = NSLock()
    private var prefetchQueue: [(key: String, model: CardRenderModel, width: Int, scale: Int, isDark: Bool)] = []
    private var prefetchQueuedKeys: Set<String> = []
    private var prefetchTasks: [String: Task<Void, Never>] = [:]
    private static let maxConcurrentPrefetches = 6

    init() {
        cache.countLimit = 280
        cache.totalCostLimit = 64 << 20
    }

    static func measureWidth(_ text: String, font: CTFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        guard let attr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else { return 0 }
        let line = CTLineCreateWithAttributedString(attr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    static func cacheKey(renderKey: String, width: CGFloat, scale: CGFloat, isDark: Bool, ownerHovered: Bool) -> String {
        let iw = max(1, Int(width.rounded()))
        let sc = max(1, Int(scale.rounded()))
        return "\(renderKey)|w\(iw)|s\(sc)|d\(isDark ? 1 : 0)|o\(ownerHovered ? 1 : 0)"
    }

    func cachedImage(model: CardRenderModel, width: CGFloat, scale: CGFloat, isDark: Bool, ownerHovered: Bool = false) -> CGImage? {
        let key = Self.cacheKey(renderKey: model.renderKey, width: width, scale: scale, isDark: isDark, ownerHovered: ownerHovered)
        return cache.object(forKey: key as NSString)
    }

    func imageSync(model: CardRenderModel, width: CGFloat, scale: CGFloat, isDark: Bool, ownerHovered: Bool = false) -> CGImage? {
        let iw = max(1, Int(width.rounded()))
        let sc = max(1, Int(scale.rounded()))
        let key = "\(model.renderKey)|w\(iw)|s\(sc)|d\(isDark ? 1 : 0)|o\(ownerHovered ? 1 : 0)"
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        guard let cg = Self.renderStrip(model: model, width: CGFloat(iw), scale: CGFloat(sc), isDark: isDark, ownerHovered: ownerHovered) else {
            return nil
        }
        let cost = cg.bytesPerRow * cg.height
        cache.setObject(cg, forKey: key as NSString, cost: cost)
        return cg
    }

    func prefetch(models: [CardRenderModel], width: CGFloat, scale: CGFloat, isDark: Bool) {
        let iw = max(1, Int(width.rounded()))
        let sc = max(1, Int(scale.rounded()))
        guard iw > 20 else { return }

        lock.withLock {
            for model in models {
                let key = "\(model.renderKey)|w\(iw)|s\(sc)|d\(isDark ? 1 : 0)|o0"
                if cache.object(forKey: key as NSString) != nil { continue }
                if prefetchTasks[key] != nil || prefetchQueuedKeys.contains(key) { continue }
                prefetchQueue.append((key: key, model: model, width: iw, scale: sc, isDark: isDark))
                prefetchQueuedKeys.insert(key)
            }
            pumpLocked()
        }
    }

    func cancelPrefetch(keys: Set<String>) {
        guard !keys.isEmpty else { return }
        lock.withLock {
            if !prefetchQueue.isEmpty {
                prefetchQueue.removeAll { keys.contains($0.key) }
            }
            for k in keys {
                prefetchQueuedKeys.remove(k)
                prefetchTasks.removeValue(forKey: k)?.cancel()
            }
            pumpLocked()
        }
    }

    private func pumpLocked() {
        while prefetchTasks.count < Self.maxConcurrentPrefetches, !prefetchQueue.isEmpty {
            let item = prefetchQueue.removeFirst()
            prefetchQueuedKeys.remove(item.key)
            if cache.object(forKey: item.key as NSString) != nil { continue }
            let task = Task<Void, Never>(priority: .utility) { [self] in
                defer {
                    self.lock.withLock {
                        self.prefetchTasks[item.key] = nil
                        self.pumpLocked()
                    }
                }
                if Task.isCancelled { return }
                if let cg = Self.renderStrip(model: item.model, width: CGFloat(item.width), scale: CGFloat(item.scale), isDark: item.isDark, ownerHovered: false),
                   !Task.isCancelled {
                    self.cache.setObject(cg, forKey: item.key as NSString, cost: cg.bytesPerRow * cg.height)
                }
            }
            prefetchTasks[item.key] = task
        }
    }

    private static func renderStrip(model: CardRenderModel, width: CGFloat, scale: CGFloat, isDark: Bool, ownerHovered: Bool) -> CGImage? {
        let pxW = max(1, Int(ceil(width * scale)))
        let pxH = max(1, Int(ceil(stripHeight * scale)))
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PlatformImage.displayColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        ctx.textMatrix = .identity

        // 1. Title (top 40pt: y = 27...67 in unflipped CG coords, up to 2 lines with lineSpacing 2).
        let textCG = MacFeedPalette.textCGColor(isDark: isDark)
        let metaCG = MacFeedPalette.metaCGColor(isDark: isDark)
        let titleFont = CardTextFonts.title
        let titleAscent = CTFontGetAscent(titleFont)
        let titleDescent = CTFontGetDescent(titleFont)
        let titleLeading = CTFontGetLeading(titleFont)
        let titleLineAdvance = ceil(titleAscent + titleDescent + titleLeading) + 2.0

        let title = model.cleanTitle
        if !title.isEmpty {
            let baseAttrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): titleFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): textCG,
            ]
            let ms = NSMutableAttributedString(string: title, attributes: baseAttrs)
            if !model.highlights.isEmpty {
                let nsTitle = title as NSString
                let fgKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
                for w in Set(model.highlights) where !w.isEmpty {
                    var searchRange = NSRange(location: 0, length: nsTitle.length)
                    while searchRange.length > 0 {
                        let found = nsTitle.range(of: w, options: [.caseInsensitive], range: searchRange)
                        if found.location == NSNotFound { break }
                        ms.addAttribute(fgKey, value: MacFeedPalette.pinkCG, range: found)
                        let nextLoc = NSMaxRange(found)
                        searchRange = NSRange(location: nextLoc, length: nsTitle.length - nextLoc)
                    }
                }
            }

            let cfAttr = ms as CFAttributedString
            let ts = CTTypesetterCreateWithAttributedString(cfAttr)
            let utf16Len = (title as NSString).length
            let y1 = stripHeight - 2.0 - ceil(titleAscent)

            var len1 = CTTypesetterSuggestLineBreak(ts, 0, Double(width))
            if len1 <= 0 && utf16Len > 0 { len1 = min(1, utf16Len) }
            let line1 = CTTypesetterCreateLine(ts, CFRange(location: 0, length: len1))
            ctx.textPosition = CGPoint(x: 0, y: y1)
            CTLineDraw(line1, ctx)

            if len1 < utf16Len {
                let y2 = y1 - titleLineAdvance
                let len2 = CTTypesetterSuggestLineBreak(ts, len1, Double(width))
                let remLine = CTTypesetterCreateLine(ts, CFRange(location: len1, length: utf16Len - len1))
                let line2: CTLine
                if len1 + len2 >= utf16Len {
                    line2 = remLine
                } else {
                    let ellipsisAttr = CFAttributedStringCreate(nil, "…" as CFString, baseAttrs as CFDictionary)!
                    let ellipsisLine = CTLineCreateWithAttributedString(ellipsisAttr)
                    line2 = CTLineCreateTruncatedLine(remLine, Double(width), .end, ellipsisLine) ?? remLine
                }
                ctx.textPosition = CGPoint(x: 0, y: y2)
                CTLineDraw(line2, ctx)
            }
        }

        // 2. Meta row (bottom 22pt: y = 0...22 in unflipped CG coords, aligned to 18pt avatar centered at y = 11).
        let metaFont = CardTextFonts.meta
        let metaAscent = CTFontGetAscent(metaFont)
        let metaDescent = CTFontGetDescent(metaFont)
        let metaBaselineY = round((22.0 - (metaAscent - metaDescent)) * 0.5)
        var x: CGFloat = 0

        let metaBaseAttrs: [CFString: Any] = [
            kCTFontAttributeName: metaFont,
            kCTForegroundColorAttributeName: metaCG,
        ]
        let metaEllipsis = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, "…" as CFString, metaBaseAttrs as CFDictionary)!
        )

        func drawSegment(_ text: String, maxWidth: CGFloat, color: CGColor, underline: Bool = false) -> CGFloat {
            guard !text.isEmpty, maxWidth > 2 else { return 0 }
            var attrs: [CFString: Any] = [
                kCTFontAttributeName: metaFont,
                kCTForegroundColorAttributeName: color,
            ]
            if underline {
                attrs[kCTUnderlineStyleAttributeName] = CTUnderlineStyle.single.rawValue
            }
            guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else { return 0 }
            let raw = CTLineCreateWithAttributedString(attrStr)
            let rawW = CGFloat(CTLineGetTypographicBounds(raw, nil, nil, nil))
            let drawn: CTLine
            if rawW <= maxWidth + 0.5 {
                drawn = raw
            } else if let trunc = CTLineCreateTruncatedLine(raw, Double(maxWidth), .end, metaEllipsis) {
                drawn = trunc
            } else {
                drawn = raw
            }
            ctx.textPosition = CGPoint(x: x, y: metaBaselineY)
            CTLineDraw(drawn, ctx)
            return min(maxWidth, ceil(CGFloat(CTLineGetTypographicBounds(drawn, nil, nil, nil))))
        }

        if let rankLead = model.rankLeadText, model.rankLeadWidth > 0 {
            let adv = drawSegment(rankLead, maxWidth: min(model.rankLeadWidth, width), color: metaCG)
            x += adv
        }

        if !model.ownerText.isEmpty, width - x >= 24 {
            x += 24 // Reserve 18pt for NativeVideoCardSlot.avatarLayer + 6pt gap.
            let remAfterAvatar = max(0, width - x)
            if model.ownerWidth > 0, remAfterAvatar > 4 {
                let col = ownerHovered ? textCG : metaCG
                let adv = drawSegment(model.ownerText, maxWidth: min(model.ownerWidth, remAfterAvatar), color: col, underline: ownerHovered)
                x += adv
            }
        }

        let remAfterOwner = max(0, width - x)
        if let tail = model.tailText, remAfterOwner > 8 {
            _ = drawSegment(tail, maxWidth: remAfterOwner, color: metaCG)
        }

        return ctx.makeImage()
    }
}

// MARK: - Feed Clip View & Frozen Header Hosting View

@MainActor
private final class FeedScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }
    weak var pointerDelegate: NativeFeedGridView?
    private var staticTrackingArea: NSTrackingArea?
    private var lastTrackingSize: CGSize = .zero

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if staticTrackingArea != nil && size == lastTrackingSize {
            return
        }
        if let staticTrackingArea {
            removeTrackingArea(staticTrackingArea)
        }
        lastTrackingSize = size
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        staticTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        forwardPointer(event)
    }

    override func mouseMoved(with event: NSEvent) {
        forwardPointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        pointerDelegate?.handleExternalPointerExited()
    }

    private func forwardPointer(_ event: NSEvent) {
        guard let grid = pointerDelegate else { return }
        let ptInClip = contentView.convert(event.locationInWindow, from: nil)
        guard contentView.bounds.contains(ptInClip) else {
            grid.handleExternalPointerExited()
            return
        }
        let ptInGrid = grid.convert(event.locationInWindow, from: nil)
        if grid.bounds.contains(ptInGrid) {
            grid.handleExternalPointerMoved(ptInGrid)
        } else {
            grid.handleExternalPointerExited()
        }
    }
}

@MainActor
private final class FeedClipView: NSClipView {
    override var mouseDownCanMoveWindow: Bool { false }
    var suppressScrollMark = false

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        if !suppressScrollMark && newOrigin != bounds.origin {
            ScrollActivity.mark()
        }
        super.setBoundsOrigin(newOrigin)
    }

    override func scroll(to newOrigin: NSPoint) {
        if !suppressScrollMark && newOrigin != bounds.origin {
            ScrollActivity.mark()
        }
        super.scroll(to: newOrigin)
    }
}

@MainActor
private final class FrozenHeaderHostingView: NSHostingView<AnyView> {
    var onContentSizeChanged: (() -> Void)?
    var freezeLayout = false

    private var rawRoot: AnyView
    private var proposedWidth: CGFloat = 0
    private var lastMeasuredHeight: CGFloat = -1
    private var isProbing = false
    private var deferredLayout = false
    private var notifyQueued = false

    init(rawRoot: AnyView) {
        self.rawRoot = rawRoot
        super.init(rootView: rawRoot)
        sizingOptions = []
    }

    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        fatalError()
    }

    @MainActor @preconcurrency required init(rootView: AnyView) {
        self.rawRoot = rootView
        super.init(rootView: rootView)
        sizingOptions = []
    }

    override var needsLayout: Bool {
        get { super.needsLayout }
        set {
            if newValue && !isProbing && (freezeLayout || ScrollActivity.active) {
                deferredLayout = true
                return
            }
            super.needsLayout = newValue
        }
    }

    override func layout() {
        if !isProbing && (freezeLayout || ScrollActivity.active) {
            deferredLayout = true
            return
        }
        deferredLayout = false
        super.layout()
        if !isProbing && proposedWidth > 1 {
            probeHeightChangeIfNeeded()
        }
    }

    func setRawRoot(_ newRoot: AnyView) {
        rawRoot = newRoot
        lastMeasuredHeight = -1
        isProbing = true
        defer { isProbing = false }
        if proposedWidth > 1 {
            rootView = AnyView(rawRoot.frame(width: proposedWidth, alignment: .topLeading).fixedSize(horizontal: false, vertical: true))
        } else {
            rootView = rawRoot
        }
    }

    func measureHeight(forWidth width: CGFloat) -> CGFloat {
        guard width > 1 else { return 0 }
        isProbing = true
        defer { isProbing = false }
        if abs(width - proposedWidth) > 0.5 || lastMeasuredHeight < 0 {
            proposedWidth = width
            rootView = AnyView(rawRoot.frame(width: width, alignment: .topLeading).fixedSize(horizontal: false, vertical: true))
        }
        sizingOptions = [.intrinsicContentSize]
        let measured = ceil(max(0, intrinsicContentSize.height))
        sizingOptions = []
        lastMeasuredHeight = measured
        return measured
    }

    func flushDeferredLayoutIfNeeded() {
        guard deferredLayout, !freezeLayout, !ScrollActivity.active, !isHidden else { return }
        deferredLayout = false
        super.needsLayout = true
    }

    private func probeHeightChangeIfNeeded() {
        guard !isProbing, !notifyQueued, proposedWidth > 1 else { return }
        isProbing = true
        sizingOptions = [.intrinsicContentSize]
        let measured = ceil(max(0, intrinsicContentSize.height))
        sizingOptions = []
        isProbing = false
        if abs(measured - lastMeasuredHeight) > 0.5 {
            lastMeasuredHeight = measured
            notifyQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.notifyQueued = false
                self.onContentSizeChanged?()
            }
        }
    }
}

@MainActor
fileprivate final class FlippedFeedDocumentView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private let headerView: FrozenHeaderHostingView
    private var lastHeaderKey: AnyHashable
    private let gridView = NativeFeedGridView()
    fileprivate var gridViewRef: NativeFeedGridView { gridView }
    private let footerView = NativeFeedFooterView()

    private weak var list: PagedList?
    private var ranked = false
    private var emptyText = L("这里还没有内容")
    private var pagePadH: CGFloat = 24
    private var topPad: CGFloat = 0
    private var bottomPad: CGFloat = 28
    private var headerSpacing: CGFloat = 12

    private var cachedWidth: CGFloat = -1
    private var cachedHeaderHeight: CGFloat = 0
    private var headerDirty = true
    private var lastAppliedCount = 0
    private var isHeaderOffscreen = false
    private var headerSettleScheduled = false

    init(headerKey: AnyHashable, headerRoot: AnyView) {
        self.lastHeaderKey = headerKey
        headerView = FrozenHeaderHostingView(rawRoot: headerRoot)
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizesSubviews = false

        headerView.onContentSizeChanged = { [weak self] in
            self?.markHeaderDirtyAndRelayout()
        }

        addSubview(headerView)
        addSubview(gridView)
        addSubview(footerView)

        footerView.onRetry = { [weak self] in
            guard let list = self?.list else { return }
            Task { @MainActor in
                await list.loadMore()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        PlatformImage.refreshDisplayColorSpace()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = MacFeedPalette.isDarkAppearance(effectiveAppearance)
            gridView.applyAppearance(isDark: dark)
            footerView.applyAppearance(isDark: dark)
        }
    }

    func updateHeaderIfNeeded(key: AnyHashable, buildRoot: () -> AnyView) {
        guard key != lastHeaderKey else { return }
        lastHeaderKey = key
        headerView.setRawRoot(buildRoot())
        headerDirty = true
        relayout(gridHeightOnly: false)
    }

    func configure(
        pagePadH: CGFloat,
        topPad: CGFloat,
        bottomPad: CGFloat,
        headerSpacing: CGFloat,
        ranked: Bool,
        isHomeRecommend: Bool,
        emptyText: String,
        removeAction: ((VideoCard) -> Void)?,
        onOpen: ((VideoCard) -> Void)?
    ) {
        let geometryChanged = (self.pagePadH != pagePadH || self.topPad != topPad || self.bottomPad != bottomPad || self.headerSpacing != headerSpacing)
        let rankedChanged = (self.ranked != ranked)
        self.pagePadH = pagePadH
        self.topPad = topPad
        self.bottomPad = bottomPad
        self.headerSpacing = headerSpacing
        self.ranked = ranked
        self.emptyText = emptyText
        gridView.isHomeRecommend = isHomeRecommend
        gridView.removeAction = removeAction
        gridView.onOpen = onOpen
        if geometryChanged {
            headerDirty = true
        }
        if rankedChanged {
            gridView.setRanked(ranked)
        }
        if geometryChanged || rankedChanged {
            relayout(gridHeightOnly: false)
        }
    }

    private func resetScrollToTop(_ clip: NSClipView) {
        if let feedClip = clip as? FeedClipView {
            feedClip.suppressScrollMark = true
            feedClip.setBoundsOrigin(.zero)
            feedClip.suppressScrollMark = false
        } else {
            clip.setBoundsOrigin(.zero)
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
        isHeaderOffscreen = false
        headerView.freezeLayout = false
    }

    func attachList(_ newList: PagedList, resetScroll: Bool) {
        self.list = newList
        lastAppliedCount = newList.items.count
        gridView.bindList(newList, ranked: ranked)
        if resetScroll, let clip = enclosingScrollView?.contentView {
            resetScrollToTop(clip)
        }
        syncFromList()
    }

    func syncFromList() {
        guard let list else { return }
        let items = list.items
        if items.isEmpty && lastAppliedCount > 0, let clip = enclosingScrollView?.contentView {
            resetScrollToTop(clip)
        }
        lastAppliedCount = items.count
        let needsFullGridRefresh = gridView.setItems(items, ranked: ranked)
        footerView.update(loading: list.loading, error: list.error, exhausted: list.exhausted, isEmpty: items.isEmpty, emptyText: emptyText)
        relayout(gridHeightOnly: true, forceGridLayout: needsFullGridRefresh)
        updateFooterVisibility()
    }

    func handleViewportScrolled() {
        ScrollActivity.mark()
        updateHeaderScrollVisibility()
        scheduleHeaderSettleCheck()
        gridView.updateVisibleCellsIfNeeded()
        updateFooterVisibility()
    }

    func handleContainerResized() {
        relayout(gridHeightOnly: false)
        updateHeaderScrollVisibility()
        updateFooterVisibility()
    }

    private func updateHeaderScrollVisibility() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let visRect = convert(clip.documentVisibleRect, from: clip)
        if cachedHeaderHeight > 0 {
            let headerBottom = topPad + cachedHeaderHeight
            isHeaderOffscreen = visRect.minY > headerBottom + 40
            headerView.freezeLayout = isHeaderOffscreen
        } else {
            isHeaderOffscreen = false
            headerView.freezeLayout = false
        }
    }

    private func scheduleHeaderSettleCheck() {
        guard !headerSettleScheduled else { return }
        headerSettleScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self else { return }
            self.headerSettleScheduled = false
            if ScrollActivity.active {
                self.scheduleHeaderSettleCheck()
                return
            }
            if !self.isHeaderOffscreen {
                self.headerView.flushDeferredLayoutIfNeeded()
            }
        }
    }

    private func markHeaderDirtyAndRelayout() {
        headerDirty = true
        relayout(gridHeightOnly: false)
    }

    private func updateFooterVisibility() {
        guard let clip = enclosingScrollView?.contentView else {
            footerView.setOnScreen(false)
            return
        }
        let vis = convert(clip.documentVisibleRect, from: clip)
        footerView.setOnScreen(!footerView.isHidden && vis.intersects(footerView.frame))
    }

    func relayout(gridHeightOnly: Bool = false, forceGridLayout: Bool = false) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let viewportSize = clip.bounds.size
        guard viewportSize.width > 10 else { return }

        let w = viewportSize.width
        let contentW = max(1, w - pagePadH * 2)
        let headerNeedsMeasure = headerDirty || abs(w - cachedWidth) > 0.5

        if headerNeedsMeasure {
            cachedWidth = w
            headerDirty = false
            headerView.freezeLayout = false
            cachedHeaderHeight = headerView.measureHeight(forWidth: contentW)
        }

        let gridW = contentW + 20
        let gridH = gridView.computeHeight(forWidth: gridW)
        // Reserve stable 56pt footer band while list isn't exhausted so toggling `loading` never bounces `doc.frame`.
        let footerH: CGFloat = !footerView.isHidden ? footerView.preferredHeight : ((list?.exhausted ?? true) ? 0 : 56)

        let headerY = topPad
        let gridY = headerY + cachedHeaderHeight + (cachedHeaderHeight > 0 ? headerSpacing : 0)
        let footerY = gridY + gridH
        let docH = max(viewportSize.height, footerY + footerH + bottomPad)

        let skipHeaderProbe = gridHeightOnly && !headerNeedsMeasure
        if skipHeaderProbe {
            headerView.freezeLayout = true
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let targetFrame = CGRect(x: 0, y: 0, width: w, height: docH)
        if frame != targetFrame {
            frame = targetFrame
        }
        if !skipHeaderProbe {
            let targetHeaderFrame = CGRect(x: pagePadH, y: headerY, width: contentW, height: cachedHeaderHeight)
            if headerView.frame != targetHeaderFrame {
                headerView.frame = targetHeaderFrame
            }
        }
        let targetGridFrame = CGRect(x: pagePadH - 10, y: gridY, width: gridW, height: gridH)
        if gridView.frame != targetGridFrame {
            gridView.frame = targetGridFrame
        }
        let targetFooterFrame = CGRect(x: pagePadH, y: footerY, width: contentW, height: footerH)
        if footerView.frame != targetFooterFrame {
            footerView.frame = targetFooterFrame
        }

        gridView.updateVisibleCellsIfNeeded(forceLayout: forceGridLayout || headerNeedsMeasure)
        CATransaction.commit()

        if skipHeaderProbe {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.headerView.freezeLayout = self.isHeaderOffscreen
            }
        }
    }
}

// MARK: - Footer View

@MainActor
private final class NativeFeedFooterView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    var onRetry: (() -> Void)?

    private let spinner = NSProgressIndicator()
    private let messageLabel = NSTextField(labelWithString: "")
    private let retryButton = NSButton(title: L("重试"), target: nil, action: nil)
    private var stateKey = ""
    private var isDark = true
    private var isLoading = false
    private var isOnScreen = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        addSubview(spinner)

        messageLabel.font = NSFont.systemFont(ofSize: 13)
        messageLabel.alignment = .center
        messageLabel.isEditable = false
        messageLabel.isSelectable = false
        messageLabel.isHidden = true
        addSubview(messageLabel)

        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .large
        retryButton.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        retryButton.target = self
        retryButton.action = #selector(handleRetry)
        retryButton.isHidden = true
        addSubview(retryButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    var preferredHeight: CGFloat {
        if !retryButton.isHidden { return 96 }
        return 56
    }

    func applyAppearance(isDark: Bool) {
        self.isDark = isDark
        messageLabel.textColor = (!retryButton.isHidden) ? MacFeedPalette.text2Color(isDark: isDark) : MacFeedPalette.text3Color(isDark: isDark)
    }

    func setOnScreen(_ onScreen: Bool) {
        guard isOnScreen != onScreen else { return }
        isOnScreen = onScreen
        syncSpinnerAnimation()
    }

    private func syncSpinnerAnimation() {
        if isLoading && !isHidden && isOnScreen {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    func update(loading: Bool, error: String?, exhausted: Bool, isEmpty: Bool, emptyText: String) {
        let key = "\(loading)|\(error ?? "")|\(exhausted)|\(isEmpty)|\(emptyText)"
        guard key != stateKey else { return }
        stateKey = key
        isLoading = loading

        if loading {
            spinner.isHidden = false
            messageLabel.isHidden = true
            retryButton.isHidden = true
            isHidden = false
        } else if let error {
            spinner.isHidden = true
            messageLabel.stringValue = error
            messageLabel.textColor = MacFeedPalette.text2Color(isDark: isDark)
            messageLabel.isHidden = false
            retryButton.isHidden = false
            isHidden = false
        } else if exhausted {
            spinner.isHidden = true
            messageLabel.stringValue = isEmpty ? emptyText : L("没有更多了")
            messageLabel.textColor = MacFeedPalette.text3Color(isDark: isDark)
            messageLabel.isHidden = false
            retryButton.isHidden = true
            isHidden = false
        } else {
            spinner.isHidden = true
            messageLabel.isHidden = true
            retryButton.isHidden = true
            isHidden = true
        }
        syncSpinnerAnimation()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        if !spinner.isHidden {
            spinner.frame = CGRect(x: round((w - 16) / 2), y: round((h - 16) / 2), width: 16, height: 16)
        }
        if !messageLabel.isHidden {
            messageLabel.frame = CGRect(x: 12, y: retryButton.isHidden ? round((h - 18) / 2) : 16, width: max(1, w - 24), height: 20)
        }
        if !retryButton.isHidden {
            let bw: CGFloat = 96
            retryButton.frame = CGRect(x: round((w - bw) / 2), y: 46, width: bw, height: 34)
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}

// MARK: - Native Recycled Grid View (Zero Child NSViews, Pure CALayer Slots)

@MainActor
private final class NativeFeedGridView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var removeAction: ((VideoCard) -> Void)?
    var onOpen: ((VideoCard) -> Void)?
    var isHomeRecommend = false {
        didSet {
            guard oldValue != isHomeRecommend else { return }
            if isHomeRecommend { scheduleExposureDwellCheck() } else { cancelExposureDwellCheck() }
        }
    }

    private weak var list: PagedList?
    private var ranked = false
    private var models: [CardRenderModel] = []

    // Geometry cache (matching GridItem(.adaptive(minimum: 214, maximum: 330), spacing: 8))
    private let spacing: CGFloat = 8
    private var cachedGridWidth: CGFloat = 0
    private var colCount = 1
    private var cardW: CGFloat = 214
    private var coverH: CGFloat = 110
    private var rowH: CGFloat = 197

    // Recycled CALayer slot pool: zero child NSViews anywhere in the grid.
    private var activeSlots: [Int: NativeVideoCardSlot] = [:]
    private var reusePool: [NativeVideoCardSlot] = []
    private var poolWarmed = false
    private var visibleRange: ClosedRange<Int>? = nil
    private var lastLayoutedWidth: CGFloat = 0
    private var lastVisibleY: CGFloat = 0
    private var lastPrefetchedURLs: Set<URL> = []
    private var lastPrefetchedTextKeys: Set<String> = []

    private struct PrefetchBandKey: Equatable {
        let minVisRow: Int
        let maxVisRow: Int
        let totalRows: Int
        let count: Int
        let movingUp: Bool
    }
    private var lastPrefetchBandKey: PrefetchBandKey?

    // Hover & click tracking (forwarded from static FeedScrollView tracking area).
    private var hoveredIndex: Int? = nil
    private var hoveredOwnerLink = false
    private var pressedIndex: Int? = nil
    private var hoverSettleTask: Task<Void, Never>?
    private var exposureWorkItem: DispatchWorkItem?
    private var isDark = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        hoverSettleTask?.cancel()
        exposureWorkItem?.cancel()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            isDark = MacFeedPalette.isDarkAppearance(effectiveAppearance)
        }
    }

    func applyAppearance(isDark: Bool) {
        guard self.isDark != isDark else { return }
        self.isDark = isDark
        let scale = window?.backingScaleFactor ?? 2
        for slot in activeSlots.values {
            slot.applyAppearance(isDark: isDark, scale: scale)
        }
        for slot in reusePool {
            slot.applyAppearance(isDark: isDark, scale: scale)
        }
    }

    func setRanked(_ ranked: Bool) {
        guard self.ranked != ranked else { return }
        self.ranked = ranked
        models = list.map { buildModels($0.items, ranked: ranked, existing: []).models } ?? []
        visibleRange = nil
        updateVisibleCellsIfNeeded(forceLayout: true)
    }

    func bindList(_ newList: PagedList, ranked: Bool) {
        self.list = newList
        self.ranked = ranked
        clearHoverAndPress()
        lastVisibleY = 0
        lastPrefetchBandKey = nil
        _ = setItems(newList.items, ranked: ranked)
        visibleRange = nil
        updateVisibleCellsIfNeeded(forceLayout: true)
    }

    private func setItemsInternal(_ items: [VideoCard], ranked: Bool, widthReady: Bool) -> Bool {
        self.ranked = ranked
        let oldCount = models.count
        let res = buildModels(items, ranked: ranked, existing: models)
        models = res.models

        if res.appendedOnly {
            if oldCount == 0 && !models.isEmpty {
                visibleRange = nil
                if widthReady { prefetchInitialRows() }
                return true
            }
            if !models.isEmpty && oldCount < models.count {
                if let vis = visibleRange, vis.upperBound >= oldCount - colCount * 2 {
                    visibleRange = nil
                    return true
                }
                if widthReady {
                    prefetchRangeRows(startRow: max(0, (oldCount / max(1, colCount)) - 1), count: 8)
                }
            }
            return false
        } else {
            visibleRange = nil
            if !models.isEmpty && widthReady {
                prefetchInitialRows()
            }
            return true
        }
    }

    @discardableResult
    func setItems(_ items: [VideoCard], ranked: Bool) -> Bool {
        setItemsInternal(items, ranked: ranked, widthReady: cachedGridWidth > 10)
    }

    private func buildModels(_ items: [VideoCard], ranked: Bool, existing: [CardRenderModel]) -> (models: [CardRenderModel], appendedOnly: Bool) {
        if items.isEmpty {
            return ([], false)
        }
        if !existing.isEmpty, items.count >= existing.count {
            var prefixMatches = true
            for i in 0..<existing.count {
                if existing[i].card.bvid != items[i].bvid
                    || existing[i].card.progress != items[i].progress
                    || existing[i].rank != (ranked ? i + 1 : nil) {
                    prefixMatches = false
                    break
                }
            }
            if prefixMatches {
                if items.count == existing.count { return (existing, true) }
                var next = existing
                next.reserveCapacity(items.count)
                for i in existing.count..<items.count {
                    next.append(CardRenderModel.build(card: items[i], rank: ranked ? i + 1 : nil))
                }
                return (next, true)
            }
        }
        var built: [CardRenderModel] = []
        built.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            built.append(CardRenderModel.build(card: item, rank: ranked ? i + 1 : nil))
        }
        return (built, false)
    }

    func computeHeight(forWidth width: CGFloat) -> CGFloat {
        updateMetricsIfNeeded(forWidth: width)
        guard !models.isEmpty else { return 0 }
        let rows = (models.count + colCount - 1) / colCount
        return CGFloat(rows) * rowH + CGFloat(max(0, rows - 1)) * spacing
    }

    private func updateMetricsIfNeeded(forWidth width: CGFloat) {
        guard width > 0, abs(width - cachedGridWidth) > 0.5 else { return }
        let hadWidth = cachedGridWidth > 10
        cachedGridWidth = width
        let cols = max(1, Int(floor((width + spacing) / (214 + spacing))))
        colCount = cols
        let rawCardW = (width - CGFloat(cols - 1) * spacing) / CGFloat(cols)
        cardW = max(1, min(330, floor(rawCardW)))
        let innerW = max(1, cardW - 20)
        coverH = round(innerW * 9.0 / 16.0)
        // Top pad 10 + cover + gap 10 + 2-line title 40 + gap 8 + meta 22 + bottom pad 10.
        rowH = 10 + coverH + 10 + CardTextCache.stripHeight + 10
        if !hadWidth && !models.isEmpty {
            prefetchInitialRows()
        }
    }

    private func ensurePoolWarmed() {
        guard !poolWarmed, let rootLayer = layer else { return }
        poolWarmed = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reusePool.reserveCapacity(36)
        for _ in 0..<36 {
            let slot = NativeVideoCardSlot()
            slot.rootLayer.isHidden = true
            rootLayer.addSublayer(slot.rootLayer)
            reusePool.append(slot)
        }
        CATransaction.commit()
    }

    private func cardFrame(at index: Int) -> CGRect {
        let row = index / colCount
        let col = index % colCount
        let x = CGFloat(col) * (cardW + spacing)
        let y = CGFloat(row) * (rowH + spacing)
        return CGRect(x: x, y: y, width: cardW, height: rowH)
    }

    private func indexAt(point: NSPoint) -> Int? {
        guard point.x >= 0, point.y >= 0, colCount > 0, rowH > 0, !models.isEmpty else { return nil }
        let stepX = cardW + spacing
        let stepY = rowH + spacing
        let col = Int(point.x / stepX)
        let row = Int(point.y / stepY)
        guard col >= 0, col < colCount, row >= 0 else { return nil }
        let idx = row * colCount + col
        guard idx < models.count else { return nil }
        return cardFrame(at: idx).contains(point) ? idx : nil
    }

    func updateVisibleCellsIfNeeded(forceLayout: Bool = false) {
        let width = bounds.width
        updateMetricsIfNeeded(forWidth: width)
        ensurePoolWarmed()

        if models.isEmpty {
            if !activeSlots.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for slot in activeSlots.values { recycle(slot) }
                activeSlots.removeAll(keepingCapacity: true)
                CATransaction.commit()
            }
            visibleRange = nil
            cancelAllPrefetches()
            cancelExposureDwellCheck()
            return
        }

        guard let clip = enclosingScrollView?.contentView else { return }
        let visInClip = clip.documentVisibleRect
        let visRect = convert(visInClip, from: clip)
        let strideY = max(1, rowH + spacing)
        let totalRows = (models.count + colCount - 1) / colCount

        // Compute visible row band with 1-row overscan above and below.
        let minVisRow = max(0, Int(floor(visRect.minY / strideY)) - 1)
        let maxVisRow = min(totalRows - 1, Int(floor(max(0, visRect.maxY) / strideY)) + 1)
        let firstIdx = min(models.count - 1, max(0, minVisRow * colCount))
        let lastIdx = min(models.count - 1, max(firstIdx, (maxVisRow + 1) * colCount - 1))
        let targetRange = firstIdx...lastIdx

        let sizeChanged = abs(width - lastLayoutedWidth) > 0.5
        if !forceLayout, !sizeChanged, visibleRange == targetRange {
            schedulePrefetchAndPagination(minY: visRect.minY, minVisRow: minVisRow, maxVisRow: maxVisRow, totalRows: totalRows, lastVisibleIdx: lastIdx)
            scheduleExposureDwellCheck()
            return
        }

        lastLayoutedWidth = width
        visibleRange = targetRange

        let dark = self.isDark
        let scale = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        var toRecycle: [Int] = []
        for idx in activeSlots.keys where !targetRange.contains(idx) {
            toRecycle.append(idx)
        }
        for idx in toRecycle {
            if let slot = activeSlots.removeValue(forKey: idx) {
                if hoveredIndex == idx { hoveredIndex = nil; hoveredOwnerLink = false }
                if pressedIndex == idx { pressedIndex = nil }
                recycle(slot)
            }
        }

        for idx in targetRange {
            let model = models[idx]
            let frame = cardFrame(at: idx)
            if let slot = activeSlots[idx] {
                if sizeChanged || forceLayout || slot.frame != frame {
                    slot.layoutForSize(frame: frame, cardW: cardW, coverH: coverH, scale: scale)
                }
                slot.bind(model: model, isDark: dark, scale: scale)
            } else {
                let slot = dequeueSlot()
                slot.rootLayer.isHidden = false
                slot.layoutForSize(frame: frame, cardW: cardW, coverH: coverH, scale: scale)
                slot.bind(model: model, isDark: dark, scale: scale)
                slot.setHover(hoveredIndex == idx, ownerHovered: hoveredIndex == idx && hoveredOwnerLink, scale: scale, animated: false)
                slot.setPressed(pressedIndex == idx, animated: false)
                activeSlots[idx] = slot
            }
        }

        CATransaction.commit()
        schedulePrefetchAndPagination(minY: visRect.minY, minVisRow: minVisRow, maxVisRow: maxVisRow, totalRows: totalRows, lastVisibleIdx: lastIdx)
        scheduleExposureDwellCheck()
    }

    private func cancelExposureDwellCheck() {
        exposureWorkItem?.cancel()
        exposureWorkItem = nil
    }

    private func scheduleExposureDwellCheck() {
        exposureWorkItem?.cancel()
        guard isHomeRecommend, !models.isEmpty else {
            exposureWorkItem = nil
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.recordVisibleExposuresIfSettled()
        }
        exposureWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    private func recordVisibleExposuresIfSettled() {
        exposureWorkItem = nil
        guard isHomeRecommend, window != nil, !models.isEmpty,
              let clip = enclosingScrollView?.contentView, rowH > 0, colCount > 0 else { return }
        let visRect = convert(clip.documentVisibleRect, from: clip)
        guard visRect.height > 1 else { return }
        let strideY = max(1, rowH + spacing)
        let totalRows = (models.count + colCount - 1) / colCount
        let minVisRow = max(0, Int(floor((visRect.minY + 12) / strideY)))
        let maxVisRow = min(totalRows - 1, Int(floor(max(0, visRect.maxY - 12) / strideY)))
        guard minVisRow <= maxVisRow else { return }
        let start = max(0, minVisRow * colCount)
        let end = min(models.count - 1, (maxVisRow + 1) * colCount - 1)
        guard start <= end else { return }
        let bvids = (start...end).map { models[$0].card.bvid }
        FeedIntelligenceStore.shared.recordExposures(bvids: bvids)
    }

    private func prefetchInitialRows() {
        let totalRows = max(1, (models.count + max(1, colCount) - 1) / max(1, colCount))
        prefetchRangeRows(startRow: 0, count: min(totalRows, 8))
    }

    private func prefetchRangeRows(startRow: Int, count: Int) {
        guard !models.isEmpty, colCount > 0, count > 0 else { return }
        let totalRows = (models.count + colCount - 1) / colCount
        let endRow = min(totalRows - 1, startRow + count - 1)
        guard startRow <= endRow else { return }
        let startIdx = max(0, startRow * colCount)
        let endIdx = min(models.count - 1, (endRow + 1) * colCount - 1)
        guard startIdx <= endIdx else { return }

        var urls: [URL] = []
        var avatarURLs: [URL] = []
        var sliceModels: [CardRenderModel] = []
        urls.reserveCapacity(endIdx - startIdx + 1)
        avatarURLs.reserveCapacity(endIdx - startIdx + 1)
        sliceModels.reserveCapacity(endIdx - startIdx + 1)
        for idx in startIdx...endIdx {
            let m = models[idx]
            sliceModels.append(m)
            if let u = m.thumbURL { urls.append(u) }
            if let a = m.avatarURL { avatarURLs.append(a) }
        }
        if !avatarURLs.isEmpty {
            ImageCache.shared.prefetch(avatarURLs, maxPixelSize: 64)
        }
        if !urls.isEmpty {
            ImageCache.shared.prefetch(urls, maxPixelSize: 640)
        }
        let innerW = max(1, cardW - 20)
        if innerW > 20 {
            let scale = window?.backingScaleFactor ?? 2
            CardTextCache.shared.prefetch(models: sliceModels, width: innerW, scale: scale, isDark: isDark)
        }
    }

    private func schedulePrefetchAndPagination(minY: CGFloat, minVisRow: Int, maxVisRow: Int, totalRows: Int, lastVisibleIdx: Int) {
        let movingUp = minY < lastVisibleY - 1
        lastVisibleY = minY

        let bandKey = PrefetchBandKey(minVisRow: minVisRow, maxVisRow: maxVisRow, totalRows: totalRows, count: models.count, movingUp: movingUp)
        guard bandKey != lastPrefetchBandKey else { return }
        lastPrefetchBandKey = bandKey

        // Trigger infinite scroll early (~4 rows before bottom, or when page 1 is shorter than 6 rows).
        if let list,
           (lastVisibleIdx >= models.count - max(16, colCount * 4) || models.count < max(24, colCount * 6)),
           !list.loading, !list.exhausted, list.error == nil {
            Task { @MainActor in
                await list.loadMore()
            }
        }

        // Prefetch 6 rows ahead in scroll direction + 2 rows opposite (both cover images and card text bitmaps).
        let aheadRange: ClosedRange<Int>
        let behindRange: ClosedRange<Int>
        if movingUp {
            let aStart = max(0, minVisRow - 6)
            let aEnd = max(0, minVisRow - 1)
            aheadRange = aStart...aEnd
            let bStart = min(totalRows - 1, maxVisRow + 1)
            let bEnd = min(totalRows - 1, maxVisRow + 2)
            behindRange = bStart...bEnd
        } else {
            let aStart = min(totalRows - 1, maxVisRow + 1)
            let aEnd = min(totalRows - 1, maxVisRow + 6)
            aheadRange = aStart...aEnd
            let bStart = max(0, minVisRow - 2)
            let bEnd = max(0, minVisRow - 1)
            behindRange = bStart...bEnd
        }

        var wantedURLs: [URL] = []
        wantedURLs.reserveCapacity(colCount * 8)
        var wantedAvatarURLs: [URL] = []
        wantedAvatarURLs.reserveCapacity(colCount * 8)
        var wantedSet: Set<URL> = []
        var wantedModels: [CardRenderModel] = []
        wantedModels.reserveCapacity(colCount * 8)
        var wantedTextKeys: Set<String> = []

        let innerW = max(1, cardW - 20)
        let scale = window?.backingScaleFactor ?? 2
        let dark = isDark

        func collect(rows: ClosedRange<Int>) {
            guard rows.lowerBound <= rows.upperBound else { return }
            let startIdx = rows.lowerBound * colCount
            let endIdx = min(models.count - 1, (rows.upperBound + 1) * colCount - 1)
            guard startIdx <= endIdx else { return }
            for idx in startIdx...endIdx {
                let m = models[idx]
                if let u = m.thumbURL, wantedSet.insert(u).inserted {
                    wantedURLs.append(u)
                }
                if let a = m.avatarURL, wantedSet.insert(a).inserted {
                    wantedAvatarURLs.append(a)
                }
                let tk = CardTextCache.cacheKey(renderKey: m.renderKey, width: innerW, scale: scale, isDark: dark, ownerHovered: false)
                if wantedTextKeys.insert(tk).inserted {
                    wantedModels.append(m)
                }
            }
        }

        collect(rows: aheadRange)
        collect(rows: behindRange)

        let staleURLs = lastPrefetchedURLs.subtracting(wantedSet)
        if !staleURLs.isEmpty {
            ImageCache.shared.cancelPrefetch(staleURLs)
        }
        if !wantedAvatarURLs.isEmpty {
            ImageCache.shared.prefetch(wantedAvatarURLs, maxPixelSize: 64)
        }
        if !wantedURLs.isEmpty {
            ImageCache.shared.prefetch(wantedURLs, maxPixelSize: 640)
        }
        lastPrefetchedURLs = wantedSet

        let staleText = lastPrefetchedTextKeys.subtracting(wantedTextKeys)
        if !staleText.isEmpty {
            CardTextCache.shared.cancelPrefetch(keys: staleText)
        }
        if !wantedModels.isEmpty, innerW > 20 {
            CardTextCache.shared.prefetch(models: wantedModels, width: innerW, scale: scale, isDark: dark)
        }
        lastPrefetchedTextKeys = wantedTextKeys
    }

    private func cancelAllPrefetches() {
        lastPrefetchBandKey = nil
        if !lastPrefetchedURLs.isEmpty {
            ImageCache.shared.cancelPrefetch(lastPrefetchedURLs)
            lastPrefetchedURLs.removeAll()
        }
        if !lastPrefetchedTextKeys.isEmpty {
            CardTextCache.shared.cancelPrefetch(keys: lastPrefetchedTextKeys)
            lastPrefetchedTextKeys.removeAll()
        }
    }

    private func dequeueSlot() -> NativeVideoCardSlot {
        if let slot = reusePool.popLast() {
            return slot
        }
        let slot = NativeVideoCardSlot()
        layer?.addSublayer(slot.rootLayer)
        return slot
    }

    private func recycle(_ slot: NativeVideoCardSlot) {
        slot.prepareForReuse()
        reusePool.append(slot)
    }

    // MARK: Pointer Hover & Click Interaction (Driven by Static FeedScrollView Tracking Area)

    func handleExternalPointerMoved(_ pointInGrid: NSPoint) {
        if ScrollActivity.active {
            if hoveredIndex != nil {
                setHover(index: nil, ownerHovered: false, animated: true)
            }
            scheduleHoverSettle()
            return
        }
        applyHoverAt(point: pointInGrid, animated: true)
    }

    func handleExternalPointerExited() {
        hoverSettleTask?.cancel()
        setHover(index: nil, ownerHovered: false, animated: true)
    }

    private func scheduleHoverSettle() {
        guard hoverSettleTask == nil else { return }
        hoverSettleTask = Task { @MainActor [weak self] in
            while ScrollActivity.active {
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { return }
            }
            guard let self else { return }
            self.hoverSettleTask = nil
            if let win = self.window, win.isKeyWindow {
                let pt = self.convert(win.mouseLocationOutsideOfEventStream, from: nil)
                if let vis = self.enclosingScrollView?.contentView.documentVisibleRect,
                   self.convert(vis, from: self.enclosingScrollView?.contentView).contains(pt) {
                    self.applyHoverAt(point: pt, animated: true)
                }
            }
        }
    }

    private func applyHoverAt(point: NSPoint, animated: Bool) {
        guard let idx = indexAt(point: point), let slot = activeSlots[idx] else {
            setHover(index: nil, ownerHovered: false, animated: animated)
            return
        }
        let local = NSPoint(x: point.x - slot.frame.minX, y: point.y - slot.frame.minY)
        let ownerHover = slot.isPointOverOwnerLink(local)
        setHover(index: idx, ownerHovered: ownerHover, animated: animated)
    }

    private func setHover(index: Int?, ownerHovered: Bool, animated: Bool) {
        guard hoveredIndex != index || hoveredOwnerLink != ownerHovered else { return }
        let oldIdx = hoveredIndex
        let wasOwner = hoveredOwnerLink
        hoveredIndex = index
        hoveredOwnerLink = ownerHovered
        let scale = window?.backingScaleFactor ?? 2

        if let oldIdx, oldIdx != index, let oldSlot = activeSlots[oldIdx] {
            oldSlot.setHover(false, ownerHovered: false, scale: scale, animated: animated)
        }
        if let index, let slot = activeSlots[index] {
            slot.setHover(true, ownerHovered: ownerHovered, scale: scale, animated: animated)
        }
        if ownerHovered != wasOwner {
            if ownerHovered {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        if index != nil, ownerHovered {
            toolTip = L("查看 UP 主主页")
        } else if toolTip != nil {
            toolTip = nil
        }
    }

    private func clearHoverAndPress() {
        hoverSettleTask?.cancel()
        hoverSettleTask = nil
        setHover(index: nil, ownerHovered: false, animated: false)
        if let pressedIndex, let slot = activeSlots[pressedIndex] {
            slot.setPressed(false, animated: false)
        }
        pressedIndex = nil
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = indexAt(point: pt), let slot = activeSlots[idx] else { return }
        let local = NSPoint(x: pt.x - slot.frame.minX, y: pt.y - slot.frame.minY)
        if slot.isPointOverOwnerLink(local) {
            pressedIndex = idx
            return
        }
        pressedIndex = idx
        slot.setPressed(true, animated: true)
    }

    override func mouseUp(with event: NSEvent) {
        guard let idx = pressedIndex else { return }
        pressedIndex = nil
        let slot = activeSlots[idx]
        slot?.setPressed(false, animated: true)

        let pt = convert(event.locationInWindow, from: nil)
        guard indexAt(point: pt) == idx, idx < models.count else { return }
        let card = models[idx].card
        if let slot, slot.isPointOverOwnerLink(NSPoint(x: pt.x - slot.frame.minX, y: pt.y - slot.frame.minY)),
           let mid = card.ownerMid, mid > 0 {
            AppModel.shared.go(.space(mid))
        } else if let onOpen {
            onOpen(card)
        } else {
            AppModel.shared.open(card)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = indexAt(point: pt), idx < models.count else { return nil }
        let card = models[idx].card
        let menu = NSMenu()
        menu.addItem(makeMenuItem(L("打开")) { [weak self] in
            if let onOpen = self?.onOpen { onOpen(card) } else { AppModel.shared.open(card) }
        })
        menu.addItem(makeMenuItem(L("在底部播放")) {
            AppModel.shared.playInBackground(card, userInitiated: true)
        })
        if AppModel.shared.account.loggedIn {
            menu.addItem(makeMenuItem(L("添加到稍后再看")) {
                AppModel.shared.addToWatchLater(card)
            })
        }
        if let mid = card.ownerMid, mid > 0 {
            menu.addItem(makeMenuItem(L("查看 UP 主主页")) {
                AppModel.shared.go(.space(mid))
            })
        }
        if isHomeRecommend {
            let parent = NSMenuItem(title: L("不感兴趣"), action: nil, keyEquivalent: "")
            parent.submenu = buildDislikeSubmenu(for: card)
            menu.addItem(parent)
        }
        if let removeAction {
            menu.addItem(makeMenuItem(L("从列表中移除")) {
                removeAction(card)
            })
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(L("复制链接")) {
            AppModel.shared.copyLink(card)
        })
        menu.addItem(makeMenuItem(L("在浏览器中打开")) {
            Platform.openURL(card.url)
        })
        return menu
    }

    private func buildDislikeSubmenu(for card: VideoCard) -> NSMenu {
        let sub = NSMenu()
        if let meta = card.feedMeta, !meta.dislikeOptions.isEmpty {
            for option in meta.dislikeOptions {
                sub.addItem(makeMenuItem(option.name) {
                    AppModel.shared.dislike(card, option: option)
                })
            }
            if !meta.feedbackOptions.isEmpty {
                sub.addItem(.separator())
                for option in meta.feedbackOptions {
                    sub.addItem(makeMenuItem(option.name) {
                        AppModel.shared.dislike(card, option: option)
                    })
                }
            }
        } else {
            sub.addItem(makeMenuItem(L("不再推荐此视频")) {
                AppModel.shared.dislike(card, option: nil, blockOwner: false)
            })
            if let mid = card.ownerMid, mid > 0, !card.owner.isEmpty {
                sub.addItem(makeMenuItem(Lf("不再推荐 UP 主：%@", card.owner)) {
                    AppModel.shared.dislike(card, option: nil, blockOwner: true)
                })
            }
        }
        return sub
    }

    private func makeMenuItem(_ title: String, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let box = MenuActionBox(handler: handler)
        let item = NSMenuItem(title: title, action: #selector(MenuActionBox.invoke), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        return item
    }
}

@MainActor
private final class MenuActionBox: NSObject {
    let handler: @MainActor () -> Void
    init(handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

// MARK: - Pure CALayer Video Card Slot (Zero NSViews)

@MainActor
private final class NativeVideoCardSlot {
    let rootLayer = CALayer()
    private let bgLayer = CALayer()
    private let coverShadowLayer = CALayer()
    private let coverClipLayer = CALayer()
    private let coverImageLayer = CALayer()
    private let progressLayer = CALayer()
    private let badgeLayer = CALayer()
    private let durationLayer = CALayer()
    private let playButtonLayer = CALayer()
    private let playIconLayer = CALayer()
    private let textLayer = CALayer()
    private let avatarLayer = CALayer()

    private(set) var frame: CGRect = .zero
    private var model: CardRenderModel?
    private var boundRenderKey = ""
    private var boundThumbURL: URL?
    private var boundAvatarURL: URL?
    private var boundInnerW: CGFloat = 0
    private var boundScale: CGFloat = 0
    private var boundIsDark = true
    private var imageTask: Task<Void, Never>?
    private var avatarTask: Task<Void, Never>?

    private var cachedW: CGFloat = 0
    private var cachedCoverH: CGFloat = 0
    private var isDark = true
    private var isHovered = false
    private var isOwnerHovered = false
    private var isPressed = false
    private var ownerHitRect: CGRect = .zero

    init() {
        setupLayers()
    }

    private func setupLayers() {
        // Parent gridView.layer already has `isGeometryFlipped = true` (since NativeFeedGridView.isFlipped == true).
        // Leaving child layers with default `isGeometryFlipped = false` preserves top-down coordinates at every level.
        bgLayer.cornerRadius = 16
        bgLayer.cornerCurve = .continuous
        rootLayer.addSublayer(bgLayer)

        coverShadowLayer.shadowOpacity = 0
        coverShadowLayer.shadowRadius = 0
        coverShadowLayer.shadowOffset = CGSize(width: 0, height: 10)
        rootLayer.addSublayer(coverShadowLayer)

        coverClipLayer.cornerRadius = 6
        coverClipLayer.cornerCurve = .continuous
        coverClipLayer.masksToBounds = true
        coverClipLayer.backgroundColor = MacFeedPalette.placeholderDark
        coverShadowLayer.addSublayer(coverClipLayer)

        coverImageLayer.contentsGravity = .resizeAspectFill
        coverImageLayer.masksToBounds = true
        coverImageLayer.isOpaque = true
        coverClipLayer.addSublayer(coverImageLayer)

        progressLayer.backgroundColor = MacFeedPalette.pinkCG
        progressLayer.isHidden = true
        coverClipLayer.addSublayer(progressLayer)

        badgeLayer.contentsGravity = .resize
        badgeLayer.isHidden = true
        coverClipLayer.addSublayer(badgeLayer)

        durationLayer.contentsGravity = .resize
        durationLayer.isHidden = true
        coverClipLayer.addSublayer(durationLayer)

        playButtonLayer.backgroundColor = MacFeedPalette.pinkCG
        playButtonLayer.cornerRadius = 22
        playButtonLayer.shadowOpacity = 1
        playButtonLayer.shadowRadius = 8
        playButtonLayer.shadowOffset = CGSize(width: 0, height: 4)
        playButtonLayer.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 44, height: 44), transform: nil)
        playButtonLayer.isHidden = true
        playIconLayer.contentsGravity = .resizeAspect
        playButtonLayer.addSublayer(playIconLayer)
        rootLayer.addSublayer(playButtonLayer)

        textLayer.contentsGravity = .resize
        rootLayer.addSublayer(textLayer)

        avatarLayer.cornerRadius = 9
        avatarLayer.masksToBounds = true
        avatarLayer.contentsGravity = .resizeAspectFill
        avatarLayer.borderWidth = 0.5
        avatarLayer.borderColor = MacFeedPalette.avatarBorderDark
        avatarLayer.isOpaque = false
        avatarLayer.isHidden = true
        rootLayer.addSublayer(avatarLayer)
    }

    func applyAppearance(isDark: Bool, scale: CGFloat) {
        self.isDark = isDark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverClipLayer.backgroundColor = isDark ? MacFeedPalette.placeholderDark : MacFeedPalette.placeholderLight
        avatarLayer.borderColor = isDark ? MacFeedPalette.avatarBorderDark : MacFeedPalette.avatarBorderLight
        bgLayer.backgroundColor = isHovered ? MacFeedPalette.elevatedCGColor(isDark: isDark) : nil
        let shadowCG = MacFeedPalette.shadowCGColor(isDark: isDark)
        coverShadowLayer.shadowColor = shadowCG
        playButtonLayer.shadowColor = shadowCG
        playIconLayer.contents = MacFeedPalette.playIconCGImage(scale: scale, isDark: isDark)

        if let model {
            updateTextBitmap(model: model, scale: scale)
        }
        CATransaction.commit()
    }

    func layoutForSize(frame: CGRect, cardW: CGFloat, coverH: CGFloat, scale: CGFloat) {
        self.frame = frame
        let targetBounds = CGRect(origin: .zero, size: frame.size)
        let targetPosition = CGPoint(x: frame.midX, y: frame.midY)
        if rootLayer.bounds != targetBounds {
            rootLayer.bounds = targetBounds
        }
        if rootLayer.position != targetPosition {
            rootLayer.position = targetPosition
        }
        guard abs(cardW - cachedW) > 0.25 || abs(coverH - cachedCoverH) > 0.25 || abs(scale - boundScale) > 0.1 else {
            return
        }
        cachedW = cardW
        cachedCoverH = coverH
        boundScale = scale

        let innerW = max(1, cardW - 20)
        bgLayer.frame = CGRect(x: 0, y: 0, width: cardW, height: 10 + coverH + 10 + CardTextCache.stripHeight + 10)

        let liftY: CGFloat = isHovered ? 7 : 10
        coverShadowLayer.frame = CGRect(x: 10, y: liftY, width: innerW, height: coverH)
        let coverBounds = CGRect(x: 0, y: 0, width: innerW, height: coverH)
        coverClipLayer.frame = coverBounds
        coverImageLayer.frame = coverBounds
        if isHovered {
            coverShadowLayer.shadowPath = CGPath(roundedRect: coverBounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
        }

        // Play button: bottom-right of cover with trailing 8, bottom 26 (+ 10pt card top/side pad).
        playButtonLayer.frame = CGRect(x: 10 + innerW - 8 - 44, y: 10 + coverH - 26 - 44, width: 44, height: 44)
        playIconLayer.frame = CGRect(x: 13.5, y: 13, width: 17, height: 18)

        let textY = 10 + coverH + 10
        textLayer.frame = CGRect(x: 10, y: textY, width: innerW, height: CardTextCache.stripHeight)
        textLayer.contentsScale = scale
        badgeLayer.contentsScale = scale
        durationLayer.contentsScale = scale

        if let model {
            layoutOverlays(model: model, scale: scale)
            layoutMetaHitRect(model: model)
            updateTextBitmap(model: model, scale: scale)
            layoutAvatar(model: model, scale: scale)
        }
    }

    func bind(model: CardRenderModel, isDark: Bool, scale: CGFloat) {
        self.model = model
        self.isDark = isDark
        let innerW = max(1, cachedW - 20)
        let sizeOrThemeChanged = (abs(innerW - boundInnerW) > 0.5 || abs(scale - boundScale) > 0.1 || boundIsDark != isDark)
        let modelChanged = (boundRenderKey != model.renderKey)

        guard modelChanged || sizeOrThemeChanged else { return }

        boundRenderKey = model.renderKey
        boundInnerW = innerW
        boundScale = scale
        boundIsDark = isDark

        if sizeOrThemeChanged {
            coverClipLayer.backgroundColor = isDark ? MacFeedPalette.placeholderDark : MacFeedPalette.placeholderLight
            avatarLayer.borderColor = isDark ? MacFeedPalette.avatarBorderDark : MacFeedPalette.avatarBorderLight
        }

        layoutOverlays(model: model, scale: scale)
        layoutMetaHitRect(model: model)
        updateTextBitmap(model: model, scale: scale)
        layoutAvatar(model: model, scale: scale)

        guard modelChanged else { return }

        imageTask?.cancel()
        imageTask = nil
        boundThumbURL = model.thumbURL

        avatarTask?.cancel()
        avatarTask = nil
        boundAvatarURL = model.avatarURL

        if model.ownerText.isEmpty || innerW < 24 {
            avatarLayer.contents = nil
            avatarLayer.isHidden = true
        } else {
            avatarLayer.isHidden = false
            avatarLayer.contentsScale = scale
            if let avURL = model.avatarURL, let cg = ImageCache.shared.cachedCGImage(avURL) {
                avatarLayer.contents = cg
            } else {
                avatarLayer.contents = AvatarFallbackCache.shared.image(initial: model.ownerInitial, colorIndex: model.avatarColorIndex, scale: scale)
                if let avURL = model.avatarURL {
                    avatarTask = Task { @MainActor [weak self] in
                        let cg = await ImageCache.shared.loadCGImage(avURL, maxPixelSize: 64)
                        guard !Task.isCancelled,
                              let self,
                              !self.rootLayer.isHidden,
                              self.boundAvatarURL == avURL,
                              let cg else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.avatarLayer.contents = cg
                        CATransaction.commit()
                    }
                }
            }
        }

        if let url = model.thumbURL {
            if let cg = ImageCache.shared.cachedCGImage(url) {
                coverImageLayer.contents = cg
                coverImageLayer.opacity = 1
            } else {
                coverImageLayer.contents = nil
                coverImageLayer.opacity = 0
                imageTask = Task { @MainActor [weak self] in
                    let cg = await ImageCache.shared.loadCGImage(url, maxPixelSize: 640)
                    guard !Task.isCancelled,
                          let self,
                          !self.rootLayer.isHidden,
                          self.boundThumbURL == url,
                          let cg else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.coverImageLayer.contents = cg
                    self.coverImageLayer.opacity = 1
                    CATransaction.commit()
                    if !ScrollActivity.active {
                        let anim = CABasicAnimation(keyPath: "opacity")
                        anim.fromValue = 0.0
                        anim.toValue = 1.0
                        anim.duration = 0.18
                        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        self.coverImageLayer.add(anim, forKey: "fadeIn")
                    }
                }
            }
        } else {
            coverImageLayer.contents = nil
            coverImageLayer.opacity = 0
        }
    }

    private func updateTextBitmap(model: CardRenderModel, scale: CGFloat) {
        let innerW = max(1, cachedW - 20)
        textLayer.contentsScale = scale
        if let cg = CardTextCache.shared.imageSync(model: model, width: innerW, scale: scale, isDark: isDark, ownerHovered: isOwnerHovered) {
            textLayer.contents = cg
        }
    }

    private func layoutOverlays(model: CardRenderModel, scale: CGFloat) {
        let innerW = max(1, cachedW - 20)
        let coverH = cachedCoverH

        if let frac = model.progressFraction, innerW > 1 {
            progressLayer.isHidden = false
            progressLayer.frame = CGRect(x: 0, y: coverH - 3, width: max(1, innerW * frac), height: 3)
        } else {
            progressLayer.isHidden = true
        }

        if let badge = model.badge, let pill = PillImageCache.shared.badge(text: badge, scale: scale) {
            badgeLayer.isHidden = false
            badgeLayer.contents = pill.image
            badgeLayer.contentsScale = scale
            badgeLayer.frame = CGRect(x: innerW - pill.size.width - 6, y: 6, width: pill.size.width, height: pill.size.height)
        } else {
            badgeLayer.isHidden = true
        }

        if let dur = model.durationText, let pill = PillImageCache.shared.duration(text: dur, scale: scale) {
            durationLayer.isHidden = false
            durationLayer.contents = pill.image
            durationLayer.contentsScale = scale
            durationLayer.frame = CGRect(x: innerW - pill.size.width - 6, y: coverH - pill.size.height - 6, width: pill.size.width, height: pill.size.height)
        } else {
            durationLayer.isHidden = true
        }
    }

    private func layoutAvatar(model: CardRenderModel, scale: CGFloat) {
        let innerW = max(1, cachedW - 20)
        guard !model.ownerText.isEmpty, innerW >= 24 else {
            avatarLayer.isHidden = true
            return
        }
        let x = 10 + min(model.rankLeadWidth, innerW)
        guard x + 18 <= 10 + innerW else {
            avatarLayer.isHidden = true
            return
        }
        avatarLayer.isHidden = false
        avatarLayer.contentsScale = scale
        avatarLayer.frame = CGRect(x: x, y: 10 + cachedCoverH + 10 + 50, width: 18, height: 18)
    }

    private func layoutMetaHitRect(model: CardRenderModel) {
        let innerW = max(1, cachedW - 20)
        let metaY = 10 + cachedCoverH + 10 + 48
        let startX = 10 + min(model.rankLeadWidth, innerW)
        let remAfterRank = max(0, 10 + innerW - startX)
        if !model.ownerText.isEmpty, model.ownerWidth > 0, remAfterRank >= 24, (model.ownerMid ?? 0) > 0 {
            let w = min(24 + model.ownerWidth, remAfterRank)
            ownerHitRect = CGRect(x: startX, y: metaY - 2, width: w, height: 24)
        } else {
            ownerHitRect = .zero
        }
    }

    func isPointOverOwnerLink(_ pointInCard: NSPoint) -> Bool {
        !ownerHitRect.isEmpty && ownerHitRect.contains(pointInCard)
    }

    func setHover(_ hover: Bool, ownerHovered: Bool, scale: CGFloat, animated: Bool) {
        if isOwnerHovered != ownerHovered {
            isOwnerHovered = ownerHovered
            if let model, !model.ownerText.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                updateTextBitmap(model: model, scale: scale)
                CATransaction.commit()
            }
        }
        guard isHovered != hover else { return }
        isHovered = hover

        let shadowCG = MacFeedPalette.shadowCGColor(isDark: isDark)
        let coverBounds = CGRect(x: 0, y: 0, width: max(1, cachedW - 20), height: cachedCoverH)
        let targetCoverY: CGFloat = hover ? 7 : 10

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        bgLayer.backgroundColor = hover ? MacFeedPalette.elevatedCGColor(isDark: isDark) : nil
        coverShadowLayer.frame = CGRect(x: 10, y: targetCoverY, width: coverBounds.width, height: coverBounds.height)
        coverShadowLayer.shadowColor = shadowCG
        coverShadowLayer.shadowOpacity = hover ? 1 : 0
        coverShadowLayer.shadowRadius = hover ? 16 : 0
        coverShadowLayer.shadowPath = hover ? CGPath(roundedRect: coverBounds, cornerWidth: 6, cornerHeight: 6, transform: nil) : nil

        if hover {
            playIconLayer.contents = MacFeedPalette.playIconCGImage(scale: scale, isDark: isDark)
            playButtonLayer.shadowColor = shadowCG
            playButtonLayer.isHidden = false
            playButtonLayer.opacity = 1
        } else {
            playButtonLayer.isHidden = true
            playButtonLayer.opacity = 0
        }
        CATransaction.commit()
    }

    func setPressed(_ pressed: Bool, animated: Bool) {
        guard isPressed != pressed else { return }
        isPressed = pressed

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        rootLayer.opacity = pressed ? 0.85 : 1.0
        rootLayer.transform = pressed ? CATransform3DMakeScale(0.975, 0.975, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    func prepareForReuse() {
        imageTask?.cancel()
        imageTask = nil
        avatarTask?.cancel()
        avatarTask = nil
        boundRenderKey = ""
        boundThumbURL = nil
        boundAvatarURL = nil
        model = nil
        ownerHitRect = .zero
        let scale = boundScale > 0 ? boundScale : 2
        setHover(false, ownerHovered: false, scale: scale, animated: false)
        setPressed(false, animated: false)
        rootLayer.isHidden = true
        coverImageLayer.removeAllAnimations()
        coverImageLayer.contents = nil
        coverImageLayer.opacity = 0
        avatarLayer.isHidden = true
        avatarLayer.contents = nil
        textLayer.contents = nil
    }
}
#endif
